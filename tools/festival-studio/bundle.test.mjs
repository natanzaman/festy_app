// Tests for bundle.js: the Studio state <-> festival.json mapping, rescaling, and validating a state as it would be exported.

import { test } from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import {
  buildManifest, stateFromManifest, validateState, preflight, manifestJSON, exportScale, exportSize, sortPois, issueTarget,
  kindIconPath, poiIconPath,
} from './bundle.js';
import { chooseImageFormat } from './export.js';

const load = (id) => JSON.parse(readFileSync(new URL(`../../Festivals/${id}/festival.json`, import.meta.url), 'utf8'));
const demos = ['demo-fest', 'demo-fest-bent'];

/** The icon sets a bundle folder would have: every kind and POI the manifest gives an icon. */
const iconsOf = (m) => ({
  kinds: new Set(m.kinds.filter((k) => k.icon).map((k) => k.id)),
  pois: new Set(m.pois.filter((p) => p.icon).map((p) => p.id)),
});

test('a demo manifest survives open -> state -> export unchanged (apart from the version bump)', () => {
  for (const id of demos) {
    const m = load(id);
    const state = stateFromManifest(m, { fileName: m.overlay.image });
    const out = buildManifest(state, { imageName: m.overlay.image, icons: iconsOf(m) });
    assert.equal(out.version, m.version + 1, id);
    assert.deepEqual({ ...out, version: m.version }, m, id);
    // The key order matches too, so git diffs of re-exports stay quiet.
    assert.deepEqual(Object.keys(out), Object.keys(m), id);
    assert.deepEqual(Object.keys(out.overlay), Object.keys(m.overlay), id);
    assert.deepEqual(Object.keys(out.kinds[0]), Object.keys(m.kinds[0]), id);
    assert.deepEqual(Object.keys(out.pois[0]), Object.keys(m.pois[0]), id);
  }
});

test('an opened demo validates clean as a state', () => {
  for (const id of demos) {
    const m = load(id);
    const state = stateFromManifest(m, { fileName: m.overlay.image });
    const r = validateState(state, { imageLoaded: true, imageName: m.overlay.image, icons: iconsOf(m) });
    assert.deepEqual(r.issues.filter((i) => i.severity === 'error'), [], id);
    assert.ok(r.georef, id);
  }
});

test('POIs are written sorted by kind, then id', () => {
  const sorted = sortPois([{ kind: 'water', id: 'water-2' }, { kind: 'food', id: 'food-9' }, { kind: 'water', id: 'water-1' }, { kind: 'food', id: 'food-10' }]);
  assert.deepEqual(sorted.map((p) => p.id), ['food-10', 'food-9', 'water-1', 'water-2']);
});

test('the manifest text has 2-space indents and a trailing newline', () => {
  const text = manifestJSON({ a: { b: 1 } });
  assert.equal(text, '{\n  "a": {\n    "b": 1\n  }\n}\n');
});

test('big images are scaled to a 4096 px long edge and every pixel value moves with them', () => {
  assert.equal(exportScale(2400, 1600), 1);
  assert.equal(exportScale(4096, 100), 1);
  assert.equal(exportScale(8192, 4096), 0.5);
  assert.deepEqual(exportSize(8192, 4096, 0.5), { width: 4096, height: 2048 });
  const m = load('demo-fest');
  const state = stateFromManifest(m, { fileName: 'map.png' });
  // Pretend the working image is double size: scale every pixel value up, then export, and expect the original back.
  state.image = { name: 'big.png', width: 9600, height: 6400 };
  for (const p of [...state.points, ...state.pois]) { p.px *= 4; p.py *= 4; }
  const scale = exportScale(9600, 6400);
  assert.equal(scale, 4096 / 9600);
  const out = buildManifest(state, { imageName: 'map.jpg', scale, icons: iconsOf(m) });
  assert.equal(out.overlay.pixelWidth, 4096);
  assert.equal(out.overlay.pixelHeight, 2731);
  for (const p of out.pois) {
    const orig = m.pois.find((q) => q.id === p.id);
    assert.ok(Math.abs(p.px - orig.px * 4096 / 2400) < 0.1, p.id);
    assert.ok(p.px >= 0 && p.px <= 4096 && p.py >= 0 && p.py <= 2731, p.id);
  }
  const r = validateState(state, { imageLoaded: true, imageName: 'map.jpg', icons: iconsOf(m) });
  assert.deepEqual(r.issues.filter((i) => i.severity === 'error'), []);
  assert.equal(r.plan.imageSize.width, 4096);
});

test('preflight names what Studio itself still needs', () => {
  const state = stateFromManifest(load('demo-fest'), { fileName: 'map.png' });
  assert.deepEqual(preflight(state, { imageLoaded: true }), []);
  assert.equal(preflight(state, { imageLoaded: false })[0].path, 'image');
  state.meta.name = '  '; state.meta.start = '';
  assert.deepEqual(preflight(state, { imageLoaded: true }).map((i) => i.path), ['name', 'startsAt']);
  state.image = null;
  assert.equal(preflight(state, { imageLoaded: false })[0].message, 'Load the map image first.');
});

test('validateState reports validator errors with the manifest paths', () => {
  const m = load('demo-fest');
  const state = stateFromManifest(m, { fileName: 'map.png' });
  state.pois[0].kind = 'nope';
  state.points = state.points.slice(0, 2);
  const r = validateState(state, { imageLoaded: true, imageName: 'map.png', icons: iconsOf(m) });
  const paths = r.issues.filter((i) => i.severity === 'error').map((i) => i.path);
  assert.ok(paths.some((p) => /^pois\[\d+\]\.kind$/.test(p)), paths.join());
  assert.ok(paths.includes('overlay.controlPoints'), paths.join());
  const missingIcon = validateState(state, { imageLoaded: true, imageName: 'map.png', icons: { kinds: new Set(), pois: new Set() } });
  assert.ok(missingIcon.issues.every((i) => i.severity !== 'error' || !/icon/.test(i.path)), 'no icon is promised, so none can be missing');
});

test('issue paths map to things Studio can show', () => {
  const m = load('demo-fest');
  assert.deepEqual(issueTarget('pois[1].px', m), { type: 'poi', id: m.pois[1].id });
  assert.deepEqual(issueTarget('overlay.controlPoints[2]', m), { type: 'point', id: m.overlay.controlPoints[2].id });
  assert.deepEqual(issueTarget('kinds[0].icon', m), { type: 'kind', id: m.kinds[0].id });
  assert.deepEqual(issueTarget('startsAt', m), { type: 'meta' });
  assert.equal(issueTarget('overlay.model', m), null);
  assert.equal(kindIconPath('water'), 'icons/water.png');
  assert.equal(poiIconPath('main-stage'), 'icons/poi-main-stage.png');
});

test('the image is written as PNG only for a PNG source under 8 MB', () => {
  assert.equal(chooseImageFormat({ type: 'image/png', size: 1_000_000 }).ext, 'png');
  assert.equal(chooseImageFormat({ type: 'image/png', size: 9_000_000 }).ext, 'jpg');
  assert.equal(chooseImageFormat({ type: 'image/jpeg', size: 1_000 }).ext, 'jpg');
  assert.equal(chooseImageFormat(null).ext, 'jpg');
});

test('sets survive open -> export, and artist photos are warned about rather than blocking', () => {
  const m = load('demo-fest');
  assert.ok(m.sets.length > 0);
  const state = stateFromManifest(m, { fileName: m.overlay.image });
  assert.deepEqual(buildManifest(state, { imageName: m.overlay.image, icons: iconsOf(m) }).sets, m.sets);

  const withPhoto = structuredClone(state);
  withPhoto.sets = state.sets.map((s, i) => (i === 0 ? { ...s, image: 'artists/one.jpg' } : s));
  const r = validateState(withPhoto, { imageLoaded: true, imageName: m.overlay.image, icons: iconsOf(m) });
  assert.deepEqual(r.issues.filter((i) => i.severity === 'error'), []);
  assert.ok(r.issues.some((i) => i.severity === 'warning' && i.path === 'sets' && /artist photo/.test(i.message)));
});
