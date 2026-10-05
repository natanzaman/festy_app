// Tests for the pure parts of the placement UI (8b): meta helpers, the mesh plan and the streets module.
// The Leaflet code itself (studio.js, mesh-layer.js) needs a browser and is checked by hand; see the Progress log.

import { test } from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { slugify, zonedToMs, msToZoned, isValidTimeZone, parseLatLng } from './meta.js';
import { meshPlan, inflate, canvasTransform } from './mesh-plan.js';
import { fit, coordinate, project, apply } from './georef.js';
import {
  parseWays, buildIntersections, nearestIntersection, intersectionLabel, overpassQuery, expandBounds,
  boundsContain, boundsTooLarge, StreetsService, OVERPASS_URL,
} from './streets.js';

const load = (path) => JSON.parse(readFileSync(new URL(path, import.meta.url), 'utf8'));

// MARK: meta.js

test('slugify makes bundle-safe ids', () => {
  assert.equal(slugify('Demo Fest 2027!'), 'demo-fest-2027');
  assert.equal(slugify('  Coachella – Weekend 1  '), 'coachella-weekend-1');
  assert.equal(slugify('Électro Fête'), 'electro-fete');
  assert.equal(slugify('***'), '');
  const long = slugify('a'.repeat(60) + ' b');
  assert.ok(long.length <= 40 && /^[A-Za-z0-9_-]{1,40}$/.test(long));
});

test('zonedToMs matches the bundled demo festival times', () => {
  for (const id of ['demo-fest', 'demo-fest-bent']) {
    const f = load(`../../Festivals/${id}/festival.json`);
    for (const ms of [f.startsAt, f.endsAt]) {
      const local = msToZoned(ms, f.timeZone);
      assert.match(local, /^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}$/);
      assert.equal(zonedToMs(local, f.timeZone), ms, `${id} ${local}`);
    }
  }
});

test('zonedToMs handles zones and daylight saving', () => {
  assert.equal(zonedToMs('2027-08-06T11:00', 'America/Los_Angeles'), Date.UTC(2027, 7, 6, 18, 0));   // PDT, UTC-7
  assert.equal(zonedToMs('2027-01-15T11:00', 'America/Los_Angeles'), Date.UTC(2027, 0, 15, 19, 0));  // PST, UTC-8
  assert.equal(zonedToMs('2027-08-06T11:00', 'UTC'), Date.UTC(2027, 7, 6, 11, 0));
  assert.equal(zonedToMs('2027-08-06T11:00', 'Asia/Kolkata'), Date.UTC(2027, 7, 6, 5, 30));
  // Just after the spring-forward change (2027-03-14 02:00 -> 03:00 in Los Angeles).
  assert.equal(zonedToMs('2027-03-14T03:30', 'America/Los_Angeles'), Date.UTC(2027, 2, 14, 10, 30));
  assert.equal(msToZoned(Date.UTC(2027, 2, 14, 10, 30), 'America/Los_Angeles'), '2027-03-14T03:30');
});

test('zonedToMs rejects bad input', () => {
  assert.equal(zonedToMs('', 'UTC'), null);
  assert.equal(zonedToMs('2027-08-06', 'UTC'), null);
  assert.equal(zonedToMs('2027-08-06T11:00', 'Not/AZone'), null);
  assert.equal(isValidTimeZone('Europe/London'), true);
  assert.equal(isValidTimeZone('Nope'), false);
});

test('parseLatLng reads coordinates and nothing else', () => {
  assert.deepEqual(parseLatLng('37.7694, -122.4862'), { lat: 37.7694, lng: -122.4862 });
  assert.deepEqual(parseLatLng('33.68 -116.24'), { lat: 33.68, lng: -116.24 });
  assert.equal(parseLatLng('Indio, CA'), null);
  assert.equal(parseLatLng('95, 10'), null);
  assert.equal(parseLatLng('10, 200'), null);
  assert.equal(parseLatLng(''), null);
});

// MARK: mesh-plan.js

const demoFit = (id) => {
  const f = load(`../../Festivals/${id}/festival.json`);
  const o = f.overlay;
  return { g: fit(o.controlPoints, o.model, { width: o.pixelWidth, height: o.pixelHeight }), w: o.pixelWidth, h: o.pixelHeight };
};

test('meshPlan draws affine as one piece and piecewise as one piece per triangle', () => {
  const a = demoFit('demo-fest');
  assert.equal(meshPlan(a.g, a.w, a.h).length, 1);
  const p = demoFit('demo-fest-bent');
  assert.equal(meshPlan(p.g, p.w, p.h).length, p.g.triangles.length);
  assert.ok(p.g.triangles.length >= 8);
});

test('every mesh piece maps pixels to the same ground point as georef', () => {
  for (const id of ['demo-fest', 'demo-fest-bent']) {
    const { g, w, h } = demoFit(id);
    for (const item of meshPlan(g, w, h)) {
      // Fake a "container" that is the Mercator plane scaled to something the canvas could use: compare ground positions.
      const dst = item.dst.map((ll) => project(ll.lat, ll.lng));
      const t = canvasTransform(item.src, dst);
      assert.ok(t, 'piece has a transform');
      const cx = item.clip.reduce((s, p) => s + p.x, 0) / item.clip.length;
      const cy = item.clip.reduce((s, p) => s + p.y, 0) / item.clip.length;
      const got = { x: t[0] * cx + t[2] * cy + t[4], y: t[1] * cx + t[3] * cy + t[5] };
      const want = project(coordinate(g, cx, cy).lat, coordinate(g, cx, cy).lng);
      assert.ok(Math.hypot(got.x - want.x, got.y - want.y) < 1e-3, `${id}: piece centre lands on the fit`);
    }
  }
});

test('the pieces of a piecewise plan cover the whole image', () => {
  const { g, w, h } = demoFit('demo-fest-bent');
  const area = (c) => Math.abs(c.reduce((s, p, i) => { const q = c[(i + 1) % c.length]; return s + p.x * q.y - q.x * p.y; }, 0)) / 2;
  const total = meshPlan(g, w, h).reduce((s, item) => s + area(item.clip), 0);
  assert.ok(Math.abs(total - w * h) < 1, `${total} vs ${w * h}`);
});

test('inflate grows a triangle outward', () => {
  const tri = [{ x: 0, y: 0 }, { x: 10, y: 0 }, { x: 0, y: 10 }];
  const big = inflate(tri, 1);
  const area = (c) => Math.abs((c[1].x - c[0].x) * (c[2].y - c[0].y) - (c[2].x - c[0].x) * (c[1].y - c[0].y)) / 2;
  assert.ok(area(big) > area(tri));
});

// MARK: streets.js

const way = (id, name, highway, pts) => ({ type: 'way', id, tags: { highway, ...(name ? { name } : {}) }, geometry: pts.map(([lat, lon]) => ({ lat, lon })) });

const sample = {
  elements: [
    way(1, 'Main St', 'residential', [[10, 10], [10, 11], [10, 12]]),
    way(2, '1st Ave', 'residential', [[9, 11], [10, 11], [11, 11]]),         // crosses Main St at (10, 11)
    way(3, 'Main St', 'residential', [[10, 12], [10, 13]]),                  // Main St continuing: not a junction
    way(4, null, 'service', [[10, 13], [11, 13]]),                           // unnamed service road leaving Main St at (10, 13)
    way(5, null, 'footway', [[10, 11], [10.5, 11.5]]),                       // unnamed footway: ignored for snapping
    { type: 'node', id: 99 },
    { type: 'way', id: 6, tags: { highway: 'residential' } },                // no geometry
  ],
};

test('parseWays keeps ways with geometry', () => {
  const ways = parseWays(sample);
  assert.equal(ways.length, 5);
  assert.equal(ways[0].name, 'Main St');
  assert.deepEqual(ways[0].pts[1], { lat: 10, lng: 11 });
  assert.equal(parseWays(null).length, 0);
});

test('buildIntersections finds crossings of named or service ways only', () => {
  const found = buildIntersections(parseWays(sample));
  const at = (lat, lng) => found.find((i) => i.lat === lat && i.lng === lng);
  assert.deepEqual(at(10, 11).names, ['1st Ave', 'Main St']);
  assert.equal(intersectionLabel(at(10, 11)), '1st Ave × Main St');
  assert.ok(at(10, 13), 'a service road meeting a named street counts');
  assert.equal(at(10, 12), undefined, 'a street split into two ways is not a junction');
  assert.equal(found.length, 2);
});

test('nearestIntersection snaps within the radius and picks the closest', () => {
  const ints = [{ lat: 0, lng: 0, names: ['A'] }, { lat: 0, lng: 10, names: ['B'] }, { lat: 0, lng: 20, names: ['C'] }];
  const toPoint = (lat, lng) => ({ x: lng, y: lat });
  assert.equal(nearestIntersection(ints, { x: 12, y: 0 }, toPoint, 15).names[0], 'B');
  assert.equal(nearestIntersection(ints, { x: 12, y: 0 }, toPoint, 1), null);
  assert.equal(nearestIntersection(ints, { x: 100, y: 100 }, toPoint, 15), null);
  assert.equal(nearestIntersection([], { x: 0, y: 0 }, toPoint), null);
});

test('overpassQuery is the spec query', () => {
  assert.equal(overpassQuery({ south: 1, west: 2, north: 3, east: 4 }),
    '[out:json][timeout:25];way["highway"](1.000000,2.000000,3.000000,4.000000);out geom;');
});

test('bounds helpers', () => {
  const b = { south: 37.77, west: -122.49, north: 37.78, east: -122.48 };
  const e = expandBounds(b, 300);
  assert.ok(boundsContain(e, b) && !boundsContain(b, e));
  assert.ok(Math.abs((e.north - b.north) * 111_320 - 300) < 1);
  assert.equal(boundsTooLarge(b), false);
  assert.equal(boundsTooLarge({ south: 0, west: 0, north: 1, east: 1 }), true);
});

const settle = (ms) => new Promise((r) => setTimeout(r, ms));
const okFetch = (log) => async (url, init) => {
  log.push({ url, body: String(init.body), headers: init.headers });
  return { ok: true, json: async () => sample };
};

test('StreetsService makes one request per bbox change and reuses the cache', async () => {
  const log = [];
  const s = new StreetsService({ fetchImpl: okFetch(log), debounceMs: 10 });
  const view = { south: 10, west: 10, north: 10.01, east: 10.01 };
  // A burst of changes inside the debounce window is one request.
  for (let i = 0; i < 5; i++) s.want('view', { ...view, east: 10.01 + i * 1e-6 });
  await settle(60);
  assert.equal(log.length, 1);
  assert.equal(log[0].url, OVERPASS_URL);
  assert.match(decodeURIComponent(log[0].body), /way\["highway"\]/);
  assert.equal(log[0].headers, undefined, 'no custom headers: the browser sends its own User-Agent');
  assert.equal(s.status.state, 'ok');
  assert.equal(s.ways.size, 5);
  assert.equal(s.intersections.length, 2);
  // Panning inside the fetched area (view plus the 300 m margin) asks for nothing.
  s.want('view', { south: 10.001, west: 10.001, north: 10.005, east: 10.005 });
  await settle(40);
  assert.equal(log.length, 1);
  // Going somewhere new fetches again.
  s.want('view', { south: 20, west: 20, north: 20.01, east: 20.01 });
  await settle(40);
  assert.equal(log.length, 2);
});

test('StreetsService refuses huge areas and reports failures without retrying at once', async () => {
  const log = [];
  const s = new StreetsService({ fetchImpl: okFetch(log), debounceMs: 5 });
  s.want('view', { south: 0, west: 0, north: 5, east: 5 });
  await settle(40);
  assert.equal(log.length, 0);
  assert.equal(s.status.state, 'tooLarge');

  let calls = 0;
  const failing = new StreetsService({ fetchImpl: async () => { calls++; return { ok: false, status: 429 }; }, debounceMs: 5, retryAfterMs: 10_000 });
  failing.want('view', { south: 1, west: 1, north: 1.01, east: 1.01 });
  await settle(40);
  assert.equal(failing.status.state, 'error');
  assert.match(failing.status.message, /429/);
  failing.want('view', { south: 1.5, west: 1.5, north: 1.51, east: 1.51 });
  await settle(40);
  assert.equal(calls, 1, 'backs off after a failure');
  failing.clearWanted();
});

test('StreetsService gives up on a hung request instead of loading forever', async () => {
  // A fetch that never answers but honours the abort signal, like the real one.
  const hung = (url, init) => new Promise((_, reject) => init.signal.addEventListener('abort', () => reject(new Error('timed out'))));
  const s = new StreetsService({ fetchImpl: hung, debounceMs: 5, timeoutMs: 30 });
  s.want('view', { south: 1, west: 1, north: 1.01, east: 1.01 });
  await settle(150);
  assert.equal(s.status.state, 'error');
  assert.match(s.status.message, /timed out/);
  assert.equal(s.running, false, 'a later retry is allowed');
});

test('mesh preview of the bent demo stays within 2 m of the truth file at every POI', () => {
  // The same check the acceptance test makes by hand, here against the bundled control points.
  const f = load('../../Festivals/demo-fest-bent/festival.json');
  const truth = load('../../Tests/Fixtures/demo-fest-bent-truth.json').pois;
  const o = f.overlay;
  const g = fit(o.controlPoints, 'piecewise', { width: o.pixelWidth, height: o.pixelHeight });
  let worst = 0;
  for (const poi of f.pois) {
    if (poi.px == null) continue;
    const got = coordinate(g, poi.px, poi.py), want = truth[poi.id];
    const a = project(got.lat, got.lng), b = project(want.lat, want.lng);
    worst = Math.max(worst, Math.hypot(a.x - b.x, a.y - b.y) * 2 * Math.PI * 6378137 / 268435456 * Math.cos(want.lat * Math.PI / 180));
  }
  assert.ok(worst < 2, `worst POI error ${worst} m`);
});
