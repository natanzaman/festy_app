import { test } from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import {
  fit, project, unproject, metersPerPoint, mapPoint, coordinate, pixel, corners, apply, invert, mapping, GeoreferenceError,
} from './georef.js';

const fixture = JSON.parse(readFileSync(new URL('../../Tests/Fixtures/georef-cases.json', import.meta.url), 'utf8'));

const close = (got, expected, what, { abs } = {}) => {
  const allowed = abs ?? 1e-6 * Math.max(1, Math.abs(expected));
  assert.ok(Math.abs(got - expected) <= allowed, `${what}: ${got} vs ${expected} (allowed ${allowed})`);
};

/** Same recipe as the Swift test's `solve`: vertex names are control points by index, then corners TL, TR, BR, BL. */
function solve(c) {
  const imageSize = { width: c.imageSize.width, height: c.imageSize.height };
  let g;
  try { g = fit(c.points, c.model, imageSize); } catch (e) {
    if (e instanceof GeoreferenceError) return { error: e.kind };
    throw e;
  }
  const rms = Math.sqrt(Object.values(g.residualsMeters).reduce((s, v) => s + v * v, 0) / c.points.length);
  const out = {
    a: g.pixelToMap.a, b: g.pixelToMap.b, c: g.pixelToMap.c, d: g.pixelToMap.d, tx: g.pixelToMap.tx, ty: g.pixelToMap.ty,
    rms, leaveOneOutRms: g.leaveOneOutRmsMeters,
  };
  const { width: w, height: h } = imageSize;
  const samples = [[0, 0], [w, h], [w / 2, h / 2], [w * 0.1, h * 0.9], [w * 0.9, h * 0.1], [w * 0.33, h * 0.4],
                   [w * 0.6, h * 0.7], [w * 0.75, h * 0.2], [w * 0.2, h * 0.55], [w * 0.5, h * 0.05]];
  out.samples = samples.map(([px, py]) => { const m = mapPoint(g, px, py); return { px, py, x: m.x, y: m.y }; });
  if (c.model === 'piecewise') {
    const verts = [...c.points.map((p) => [p.px, p.py]), [0, 0], [w, 0], [w, h], [0, h]];
    out.triangles = g.triangles
      .map((t) => t.pixel.map((v) => verts.findIndex(([x, y]) => x === v.x && y === v.y)).sort((p, q) => p - q))
      .sort((p, q) => p[0] - q[0] || p[1] - q[1] || p[2] - q[2]);
  }
  return out;
}

test('the shared fixture has every kind of case', () => {
  assert.ok(fixture.cases.length >= 6);
  const errors = new Set(fixture.cases.map((c) => c.error).filter(Boolean));
  assert.deepEqual([...errors].sort(), ['degenerate', 'folded']);
});

for (const c of fixture.cases) {
  test(`fixture case: ${c.name}`, () => {
    const got = solve(c);
    assert.equal(got.error, c.error, 'error kind');
    const e = c.expected;
    if (!e) return;
    for (const k of ['a', 'b', 'c', 'd']) close(got[k], e[k], k);
    close(got.tx, e.tx, 'tx', { abs: 1e-4 });
    close(got.ty, e.ty, 'ty', { abs: 1e-4 });
    close(got.rms, e.rms, 'rms');
    assert.equal(got.leaveOneOutRms == null, e.leaveOneOutRms == null, 'leave-one-out presence');
    if (e.leaveOneOutRms != null) close(got.leaveOneOutRms, e.leaveOneOutRms, 'leave-one-out RMS');
    assert.deepEqual(got.triangles, e.triangles, 'triangles');
    e.samples.forEach((s, i) => {
      close(got.samples[i].x, s.x, `sample ${i} x`, { abs: 1e-4 });
      close(got.samples[i].y, s.y, `sample ${i} y`, { abs: 1e-4 });
    });
  });
}

test('mercator round trip', () => {
  for (const lat of [-70, -33.9, 0, 37.7694, 51.5, 69]) {
    const back = unproject(project(lat, lat * 2.5));
    assert.ok(Math.abs(back.lat - lat) < 1e-9);
    assert.ok(Math.abs(back.lng - lat * 2.5) < 1e-9);
  }
});

test('metersPerPoint matches ground distance within 0.3%', () => {
  // Distance along a parallel using the same sphere formula the Swift test checks against CoreLocation.
  for (const lat of [0, 20, 37.7694, 50, 60]) {
    const perDegree = 2 * Math.PI * 6_378_137 / 360 * Math.cos(lat * Math.PI / 180);
    const ground = perDegree / (268_435_456 / 360);
    close(metersPerPoint(lat), ground, `lat ${lat}`, { abs: ground * 0.003 });
  }
});

test('affine mapping and inverse', () => {
  const t = mapping([{ x: 0, y: 0 }, { x: 1, y: 0 }, { x: 0, y: 1 }], [{ x: 10, y: 20 }, { x: 12, y: 20 }, { x: 10, y: 23 }]);
  const p = apply(t, 1, 1);
  close(p.x, 12, 'x', { abs: 1e-12 }); close(p.y, 23, 'y', { abs: 1e-12 });
  const back = apply(invert(t), 12, 23);
  close(back.x, 1, 'inverse x', { abs: 1e-12 });
  assert.equal(mapping([{ x: 0, y: 0 }, { x: 1, y: 1 }, { x: 2, y: 2 }], [{ x: 0, y: 0 }, { x: 1, y: 0 }, { x: 0, y: 1 }]), null);
});

// A known map: 12° rotated, 0.25 m/px, like the Swift SyntheticMap.
function synthetic(bendMeters = 0) {
  const origin = project(37.7694, -122.4862);
  const mpp = metersPerPoint(37.7694), s = 0.25 / mpp, t = 12 * Math.PI / 180;
  const size = { width: 2400, height: 1600 };
  const at = (u, v) => ({
    x: origin.x + s * (Math.cos(t) * u - Math.sin(t) * v) + bendMeters / mpp * Math.sin(Math.PI * v / size.height),
    y: origin.y + s * (Math.sin(t) * u + Math.cos(t) * v),
  });
  const point = (id, u, v) => { const c = unproject(at(u, v)); return { id, px: u, py: v, lat: c.lat, lng: c.lng }; };
  const eight = [[120, 95], [1190, 60], [2310, 140], [2280, 820], [2330, 1490], [1150, 1530], [95, 1440], [260, 780], [1330, 690]]
    .map(([u, v], i) => point(`p${i}`, u, v));
  return { size, point, eight, at };
}

test('recovers a synthetic map with every model, and pixel(coordinate) round-trips', () => {
  const { size, eight, at } = synthetic();
  for (const model of ['affine', 'similarity', 'piecewise']) {
    const g = fit(eight, model, size);
    const rms = Math.sqrt(Object.values(g.residualsMeters).reduce((s, v) => s + v * v, 0) / eight.length);
    assert.ok(rms < 0.05, `${model} rms ${rms}`);
    const probe = mapPoint(g, 700, 1100), truth = at(700, 1100);
    assert.ok(Math.hypot(probe.x - truth.x, probe.y - truth.y) * 0.118 < 0.05, `${model} probe`);
    for (const [u, v] of [[10, 10], [700, 1100], [1200, 800], [2390, 1590], [1900, 300]]) {
      const c = coordinate(g, u, v), back = pixel(g, c.lat, c.lng);
      close(back.x, u, `${model} px`, { abs: 1e-6 }); close(back.y, v, `${model} py`, { abs: 1e-6 });
    }
  }
});

test('error kinds: not enough points, collinear, mirrored, swapped (folded)', () => {
  const { size, point, eight } = synthetic();
  assert.throws(() => fit([point('a', 0, 0), point('b', 5, 5)], 'affine', size), (e) => e.kind === 'notEnoughPoints' && e.needed === 3 && e.got === 2);
  assert.throws(() => fit(eight.slice(0, 5), 'piecewise', size), (e) => e.kind === 'notEnoughPoints' && e.needed === 6);
  assert.throws(() => fit([point('a', 0, 0), point('b', 500, 500), point('c', 1000, 1000)], 'affine', size), (e) => e.kind === 'degenerate');
  const flipped = [point('a', 0, 0), point('b', 1000, 0), point('c', 0, 800)].map((p) => ({ ...p, lng: -122.4862 - (p.lng + 122.4862) }));
  assert.throws(() => fit(flipped, 'affine', size), (e) => e.kind === 'mirrored');
  const swapped = eight.map((p) => ({ ...p }));
  [swapped[1].lat, swapped[1].lng, swapped[7].lat, swapped[7].lng] = [eight[7].lat, eight[7].lng, eight[1].lat, eight[1].lng];
  assert.throws(() => fit(swapped, 'piecewise', size), (e) => e.kind === 'folded' && e.ids.length > 0);
});

test('piecewise hits every control point and beats affine on a bent map', () => {
  const { size, eight, at } = synthetic(30);
  const piece = fit(eight, 'piecewise', size), affine = fit(eight, 'affine', size);
  for (const p of eight) assert.ok(piece.residualsMeters[p.id] < 1e-6);
  assert.ok(piece.leaveOneOutRmsMeters < affine.leaveOneOutRmsMeters);
  const err = (g, u, v) => { const m = mapPoint(g, u, v), t = at(u, v); return Math.hypot(m.x - t.x, m.y - t.y) * 0.118; };
  const probes = [[700, 800], [1700, 400], [1700, 1100], [500, 1200]];
  assert.ok(probes.reduce((s, [u, v]) => s + err(piece, u, v), 0) < probes.reduce((s, [u, v]) => s + err(affine, u, v), 0));
});

test('mesh covers the image', () => {
  const { size, eight } = synthetic();
  const g = fit(eight, 'piecewise', size);
  let seed = 7;
  const rand = () => (seed = (seed * 1664525 + 1013904223) % 4294967296) / 4294967296;
  const inside = (t, qx, qy) => {
    const [a, b, c] = t.pixel;
    const den = (b.y - c.y) * (a.x - c.x) + (c.x - b.x) * (a.y - c.y);
    const l0 = ((b.y - c.y) * (qx - c.x) + (c.x - b.x) * (qy - c.y)) / den;
    const l1 = ((c.y - a.y) * (qx - c.x) + (a.x - c.x) * (qy - c.y)) / den;
    return l0 >= -1e-9 && l1 >= -1e-9 && 1 - l0 - l1 >= -1e-9;
  };
  for (let i = 0; i < 2000; i++) {
    const u = rand() * size.width, v = rand() * size.height;
    assert.ok(g.triangles.some((t) => inside(t, u, v)), `pixel (${u}, ${v}) outside the mesh`);
  }
});

test('leave-one-out: none with 3 points, near zero on exact data, finds a bad click', () => {
  const { size, eight } = synthetic();
  const three = fit(eight.slice(0, 3), 'affine', size);
  assert.equal(three.leaveOneOutRmsMeters, null);
  assert.deepEqual(three.leaveOneOutMeters, {});
  const exact = fit(eight, 'affine', size);
  assert.ok(exact.leaveOneOutRmsMeters < 0.01);
  assert.equal(Object.keys(exact.leaveOneOutMeters).length, 9);
  const bad = eight.map((p) => ({ ...p }));
  bad[3].lat += 0.0001;     // about 11 m north
  const g = fit(bad, 'affine', size);
  const worst = Object.entries(g.leaveOneOutMeters).sort((x, y) => y[1] - x[1])[0];
  assert.equal(worst[0], 'p3');
  assert.ok(worst[1] > 8);
});

test('corners follow the fit', () => {
  const { size, eight } = synthetic();
  const g = fit(eight, 'affine', size);
  const c = corners(g, size.width, size.height);
  assert.equal(c.length, 4);
  assert.ok(c[0].lat !== c[2].lat);
});
