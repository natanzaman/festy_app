import { test } from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync, existsSync } from 'node:fs';
import { join } from 'node:path';
import { validate, imageSizeFromBytes } from './validate.js';

const festivals = new URL('../../Festivals/', import.meta.url).pathname;

/** The bundle folder as the validator sees it, read from disk. */
function diskFiles(dir) {
  return {
    exists: (rel) => existsSync(join(dir, rel)),
    imageSize: (rel) => (existsSync(join(dir, rel)) ? imageSizeFromBytes(readFileSync(join(dir, rel))) : null),
  };
}

function load(name) {
  const dir = join(festivals, name);
  return { manifest: JSON.parse(readFileSync(join(dir, 'festival.json'), 'utf8')), files: diskFiles(dir) };
}

const errors = (r) => r.issues.filter((i) => i.severity === 'error');
const warnings = (r) => r.issues.filter((i) => i.severity === 'warning');

/** Copies the demo bundle, lets the test edit its manifest, validates it. */
function check(edit, name = 'demo-fest', files) {
  const { manifest, files: disk } = load(name);
  const m = structuredClone(manifest);
  edit(m);
  return validate(m, files ?? disk);
}
const assertError = (r, path) => assert.ok(errors(r).some((i) => i.path.startsWith(path)), `expected an error at ${path}, got ${errors(r).map((i) => i.path)}`);

test('the bundled demos have no errors', () => {
  for (const name of ['demo-fest', 'demo-fest-bent']) {
    const { manifest, files } = load(name);
    assert.deepEqual(errors(validate(manifest, files)), [], name);
  }
});

test('the bent demo only warns about its deliberate distortion', () => {
  const { manifest, files } = load('demo-fest-bent');
  const w = warnings(validate(manifest, files));
  assert.ok(w.length > 0 && w.every((i) => i.path.startsWith('overlay.controlPoints')));
});

test('identity and time rules', () => {
  assertError(check((m) => { m.schemaVersion = 2; }), 'schemaVersion');
  assertError(check((m) => { m.id = 'bad id!'; }), 'id');
  assertError(check((m) => { m.kinds[0].id = 'k'.repeat(41); }), 'kinds[0].id');
  assertError(check((m) => { m.startsAt = m.endsAt; }), 'startsAt');
  assertError(check((m) => { m.timeZone = 'Mars/Olympus'; }), 'timeZone');
});

test('kind ids must fit in a festival pin icon (35 characters)', () => {
  assertError(check((m) => { m.kinds[0].id = 'k'.repeat(36); }), 'kinds[0].id');
  const ok = check((m) => {
    const old = m.kinds[0].id;
    m.kinds[0].id = 'k'.repeat(35);
    m.pois.forEach((p) => { if (p.kind === old) p.kind = 'k'.repeat(35); });
  });
  assert.ok(!errors(ok).some((i) => i.path === 'kinds[0].id'));
});

test('duplicates and references', () => {
  assertError(check((m) => { m.kinds.push(m.kinds[0]); }), 'kinds[6]');
  assertError(check((m) => { m.pois.push(m.pois[0]); }), 'pois[22]');
  assertError(check((m) => { m.overlay.controlPoints.push(m.overlay.controlPoints[0]); }), 'overlay.controlPoints[5]');
  assertError(check((m) => { m.pois[0].kind = 'nope'; }), 'pois[0].kind');
  assertError(check((m) => { m.sets = [{ id: 's1', artist: 'A', poiId: 'ghost', startAt: 1, endAt: 2 }]; }), 'sets[0].poiId');
  assert.deepEqual(errors(check((m) => { m.sets = [{ id: 's1', artist: 'A', poiId: 'main-stage', startAt: 1, endAt: 2 }]; })), []);
});

test('files and image', () => {
  assertError(check((m) => { m.overlay.image = 'gone.png'; }), 'overlay.image');
  assertError(check((m) => { m.kinds[0].icon = 'icons/missing.png'; }), 'kinds[0].icon');
  assertError(check((m) => { m.pois[0].icon = 'icons/missing.png'; }), 'pois[0].icon');
  assertError(check((m) => { m.overlay.image = '../outside.png'; }), 'overlay.image');
  assertError(check((m) => { m.overlay.pixelWidth = 2000; }), 'overlay.image');
  assertError(check((m) => { m.overlay.pixelHeight = 0; }), 'overlay.pixelWidth');
  // An image that exists but isn't one.
  const { files } = load('demo-fest');
  assertError(check(() => {}, 'demo-fest', { exists: files.exists, imageSize: () => null }), 'overlay.image');
});

test('POI positions', () => {
  assertError(check((m) => { Object.assign(m.pois[0], { px: null, py: null, lat: null, lng: null }); }), 'pois[0]');
  assertError(check((m) => { m.pois[0].px = 2500; }), 'pois[0].px');
  assertError(check((m) => { m.pois[0].py = -1; }), 'pois[0].px');
  assertError(check((m) => { Object.assign(m.pois[0], { lat: 95, lng: 0 }); }), 'pois[0].lat');
  assert.deepEqual(errors(check((m) => { Object.assign(m.pois[0], { px: null, py: null, lat: 37.77, lng: -122.48 }); })), []);
});

test('fit errors', () => {
  assertError(check((m) => { m.overlay.controlPoints = m.overlay.controlPoints.slice(0, 2); }), 'overlay.controlPoints');
  assertError(check((m) => { m.overlay.model = 'piecewise'; }), 'overlay.controlPoints');   // demo has 5, piecewise needs 6
  assertError(check((m) => {
    m.overlay.controlPoints = m.overlay.controlPoints.slice(0, 3).map((p, i) => ({ ...p, px: i * 500, py: i * 500 }));
  }), 'overlay.controlPoints');
  assertError(check((m) => {
    m.overlay.controlPoints = m.overlay.controlPoints.map((p) => ({ ...p, lng: -122.4862 - (p.lng + 122.4862) }));
  }), 'overlay.controlPoints');
  const folded = check((m) => {
    const cp = m.overlay.controlPoints, a = { ...cp[1] }, b = { ...cp[5] };
    [cp[1].lat, cp[1].lng, cp[5].lat, cp[5].lng] = [b.lat, b.lng, a.lat, a.lng];
  }, 'demo-fest-bent');
  assertError(folded, 'overlay.controlPoints');
  assert.ok(errors(folded)[0].message.includes('folds'));
});

test('warnings do not fail the bundle', () => {
  const far = check((m) => {
    const p = m.pois.find((q) => q.id === 'water-1');
    p.lat = 37.7694 + 0.0009; p.lng = -122.4862;      // a surveyed spot about 100 m from where the map draws it
  });
  assert.ok(warnings(far).some((i) => i.path.startsWith('pois[')));
  assert.deepEqual(errors(far), []);
  const badClick = check((m) => { m.overlay.controlPoints[4].lat += 0.0004; });
  assert.ok(warnings(badClick).some((i) => i.path.startsWith('overlay.controlPoints')));
});

test('image size from PNG and JPEG headers', () => {
  const png = readFileSync(join(festivals, 'demo-fest/map.png'));
  assert.deepEqual(imageSizeFromBytes(png), { width: 2400, height: 1600 });
  // The private reference map is a JPEG when present on this machine.
  const jpg = new URL('./local/coachella-full.jpg', import.meta.url).pathname;
  if (existsSync(jpg)) assert.deepEqual(imageSizeFromBytes(readFileSync(jpg)), { width: 1080, height: 1350 });
  assert.equal(imageSizeFromBytes(new Uint8Array([1, 2, 3])), null);
});

// Sets: the same rules, paths and severities as SetValidationTests in Swift.
const goodSet = (id = 's1') => ({ id, artist: 'Artist', poiId: 'main-stage', startAt: 1_817_600_000_000, endAt: 1_817_603_600_000 });
const has = (r, severity, path) => r.issues.some((i) => i.severity === severity && i.path === path);

test('a good set is clean', () => {
  const r = check((m) => { m.sets = [goodSet()]; });
  assert.deepEqual(errors(r), []);
  assert.deepEqual(r.issues.filter((i) => i.path.startsWith('sets')), []);
});

test('set errors', () => {
  assert.ok(has(check((m) => { m.sets = [goodSet('s1'), goodSet('s1')]; }), 'error', 'sets[1].id'));
  assert.ok(has(check((m) => { const s = goodSet(); s.endAt = s.startAt; m.sets = [s]; }), 'error', 'sets[0].endAt'));
  assert.ok(has(check((m) => { const s = goodSet(); s.endAt = s.startAt - 1; m.sets = [s]; }), 'error', 'sets[0].endAt'));
  assert.ok(has(check((m) => { const s = goodSet(); s.artist = '   '; m.sets = [s]; }), 'error', 'sets[0].artist'));
  assert.ok(has(check((m) => { const s = goodSet(); s.artist = 'a'.repeat(81); m.sets = [s]; }), 'error', 'sets[0].artist'));
  assert.ok(has(check((m) => { const s = goodSet(); s.genre = 'g'.repeat(41); m.sets = [s]; }), 'error', 'sets[0].genre'));
  assert.ok(has(check((m) => { const s = goodSet(); s.blurb = 'b'.repeat(281); m.sets = [s]; }), 'error', 'sets[0].blurb'));
  assert.ok(has(check((m) => { const s = goodSet(); s.image = 'artists/missing.jpg'; m.sets = [s]; }), 'error', 'sets[0].image'));
  assert.ok(has(check((m) => { const s = goodSet(); s.image = '../escape.jpg'; m.sets = [s]; }), 'error', 'sets[0].image'));
  assert.ok(has(check((m) => { const s = goodSet(); s.poiId = 'ghost'; m.sets = [s]; }), 'error', 'sets[0].poiId'));
});

test('set warnings do not fail the bundle', () => {
  const outside = check((m) => { const s = goodSet(); s.startAt = m.startsAt - 10_000; m.sets = [s]; });
  assert.ok(has(outside, 'warning', 'sets[0].startAt'));
  assert.deepEqual(errors(outside), []);
  const notAStage = check((m) => { const s = goodSet(); s.poiId = 'water-4'; m.sets = [s]; });
  assert.ok(has(notAStage, 'warning', 'sets[0].poiId'));
  assert.deepEqual(errors(notAStage), []);
});
