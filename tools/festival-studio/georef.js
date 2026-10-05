// Geo maths for Festival Studio: a line-for-line port of Sources/FestyCore/Georeference.swift.
// Studio and the app must place a map identically, so keep the two in step; georef.test.mjs checks both against
// Tests/Fixtures/georef-cases.json.
//
// Points are { id, px, py, lat, lng }. Map points are Web Mercator in MKMapPoint units (2^28 across, x east, y south).

export const WORLD_SIZE = 268_435_456;

export const MIN_POINTS = { similarity: 2, affine: 3, piecewise: 6 };

export class GeoreferenceError extends Error {
  /** kind: 'notEnoughPoints' | 'degenerate' | 'mirrored' | 'folded' */
  constructor(kind, details = {}) {
    super(kind);
    this.kind = kind;
    Object.assign(this, details);   // needed/got for notEnoughPoints, ids for folded
  }
}

// MARK: Web Mercator

export function project(lat, lng) {
  const x = (lng + 180) / 360 * WORLD_SIZE;
  const s = Math.sin(lat * Math.PI / 180);
  const y = (0.5 - Math.log((1 + s) / (1 - s)) / (4 * Math.PI)) * WORLD_SIZE;
  return { x, y };
}

export function unproject({ x, y }) {
  const lng = x / WORLD_SIZE * 360 - 180;
  const lat = Math.atan(Math.sinh(Math.PI * (1 - 2 * y / WORLD_SIZE))) * 180 / Math.PI;
  return { lat, lng };
}

/** Same as MKMetersPerMapPointAtLatitude would be on a sphere; the app uses the same formula. */
export function metersPerPoint(lat) {
  return 2 * Math.PI * 6_378_137 / WORLD_SIZE * Math.cos(lat * Math.PI / 180);
}

// MARK: Affine2D  x' = a·x + c·y + tx ; y' = b·x + d·y + ty

export const apply = (t, x, y) => ({ x: t.a * x + t.c * y + t.tx, y: t.b * x + t.d * y + t.ty });

export const determinant = (t) => t.a * t.d - t.b * t.c;

/** The inverse, or null when |det| < 1e-12. */
export function invert(t) {
  const det = determinant(t);
  if (!(Math.abs(det) >= 1e-12)) return null;
  const ia = t.d / det, ib = -t.b / det, ic = -t.c / det, id = t.a / det;
  return { a: ia, b: ib, c: ic, d: id, tx: -(ia * t.tx + ic * t.ty), ty: -(ib * t.tx + id * t.ty) };
}

/** The exact affine taking three source points to three destination points (null if the source is degenerate). */
export function mapping(s, d) {
  if (s.length !== 3 || d.length !== 3) return null;
  // Offsets from the first vertex: map points are ~1e8 and the differences are what matter.
  const du1 = s[1].x - s[0].x, dv1 = s[1].y - s[0].y;
  const du2 = s[2].x - s[0].x, dv2 = s[2].y - s[0].y;
  const det = du1 * dv2 - du2 * dv1;
  if (!(Math.abs(det) > 1e-12)) return null;
  const dx1 = d[1].x - d[0].x, dy1 = d[1].y - d[0].y;
  const dx2 = d[2].x - d[0].x, dy2 = d[2].y - d[0].y;
  const a = (dx1 * dv2 - dx2 * dv1) / det;
  const c = (du1 * dx2 - du2 * dx1) / det;
  const b = (dy1 * dv2 - dy2 * dv1) / det;
  const dd = (du1 * dy2 - du2 * dy1) / det;
  return { a, b, c, d: dd, tx: d[0].x - a * s[0].x - c * s[0].y, ty: d[0].y - b * s[0].x - dd * s[0].y };
}

// MARK: Fitting

const sum = (xs) => xs.reduce((acc, v) => acc + v, 0);

function errorMeters(predicted, p) {
  const actual = project(p.lat, p.lng);
  return Math.hypot(predicted.x - actual.x, predicted.y - actual.y) * metersPerPoint(p.lat);
}

/**
 * Fits a map and measures it.
 * Returns { model, pixelToMap, mapToPixel, triangles, residualsMeters, leaveOneOutMeters, leaveOneOutRmsMeters }.
 * Throws GeoreferenceError.
 */
export function fit(points, model, imageSize) {
  const core = fitCore(points, model, imageSize);

  const residualsMeters = {};
  for (const p of points) residualsMeters[p.id] = errorMeters(coreMapPoint(core, p.px, p.py), p);

  // Leave-one-out: the honest accuracy. For each point, fit without it and measure how far off it lands.
  const leaveOneOutMeters = {};
  points.forEach((p, i) => {
    const rest = points.filter((_, j) => j !== i);
    // A rubber sheet needs 6 points; with fewer left, fall back to a plain affine for this prediction.
    const m = (model === 'piecewise' && rest.length < 6) ? 'affine' : model;
    if (rest.length < MIN_POINTS[m]) return;
    let sub;
    try { sub = fitCore(rest, m, imageSize); } catch { return; }
    leaveOneOutMeters[p.id] = errorMeters(coreMapPoint(sub, p.px, p.py), p);
  });
  const values = Object.values(leaveOneOutMeters);
  const leaveOneOutRmsMeters = values.length === 0 ? null : Math.sqrt(sum(values.map((v) => v * v)) / values.length);

  return {
    model,
    pixelToMap: core.pixelToMap,
    mapToPixel: core.mapToPixel,
    triangles: core.triangles,
    residualsMeters,
    leaveOneOutMeters,
    leaveOneOutRmsMeters,
  };
}

function fitCore(points, model, imageSize) {
  const needed = MIN_POINTS[model];
  if (points.length < needed) throw new GeoreferenceError('notEnoughPoints', { needed, got: points.length });

  const global = fitGlobal(points, model === 'similarity');
  const mapToPixel = invert(global);
  if (!mapToPixel) throw new GeoreferenceError('degenerate');
  if (model !== 'piecewise') return { pixelToMap: global, mapToPixel, triangles: [] };
  return { pixelToMap: global, mapToPixel, triangles: rubberSheet(points, global, imageSize) };
}

/** Least-squares affine (or similarity) from pixels to map points, on mean-centred sums. */
function fitGlobal(points, similarity) {
  const n = points.length;
  const us = points.map((p) => p.px), vs = points.map((p) => p.py);
  const maps = points.map((p) => project(p.lat, p.lng));
  const ub = sum(us) / n, vb = sum(vs) / n;
  const xb = sum(maps.map((m) => m.x)) / n, yb = sum(maps.map((m) => m.y)) / n;

  let suu = 0, suv = 0, svv = 0, sux = 0, svx = 0, suy = 0, svy = 0;
  for (let i = 0; i < n; i++) {
    const u = us[i] - ub, v = vs[i] - vb, x = maps[i].x - xb, y = maps[i].y - yb;
    suu += u * u; suv += u * v; svv += v * v;
    sux += u * x; svx += v * x; suy += u * y; svy += v * y;
  }

  let a, b, c, d;
  if (similarity) {
    const s2 = suu + svv;
    if (!(s2 > 1e-12)) throw new GeoreferenceError('degenerate');
    a = (sux + svy) / s2;
    b = (suy - svx) / s2;
    c = -b;
    d = a;
  } else {
    const det = suu * svv - suv * suv;
    if (!(det > 1e-9 * (suu + svv) * (suu + svv))) throw new GeoreferenceError('degenerate');
    a = (svv * sux - suv * svx) / det;
    c = (suu * svx - suv * sux) / det;
    b = (svv * suy - suv * svy) / det;
    d = (suu * svy - suv * suy) / det;
  }
  const t = { a, b, c, d, tx: xb - a * ub - c * vb, ty: yb - b * ub - d * vb };
  // Pixel y and Mercator y both point down, so a real map never mirrors.
  if (!(determinant(t) >= 0)) throw new GeoreferenceError('mirrored');
  return t;
}

// MARK: Rubber sheet

function rubberSheet(points, global, imageSize) {
  const verts = points.map((p) => ({ pixel: { x: p.px, y: p.py }, map: project(p.lat, p.lng), id: p.id }));
  // Two points on the same pixel would make the mesh meaningless.
  for (let i = 0; i < verts.length; i++) {
    for (let j = i + 1; j < verts.length; j++) {
      if (Math.hypot(verts[i].pixel.x - verts[j].pixel.x, verts[i].pixel.y - verts[j].pixel.y) < 1e-6) {
        throw new GeoreferenceError('degenerate');
      }
    }
  }
  const { width: w, height: h } = imageSize;
  for (const [cx, cy] of [[0, 0], [w, 0], [w, h], [0, h]]) {
    if (verts.some((v) => Math.hypot(v.pixel.x - cx, v.pixel.y - cy) < 1)) continue;
    verts.push({ pixel: { x: cx, y: cy }, map: apply(global, cx, cy), id: null });
  }

  const result = [];
  for (const tri of delaunay(verts.map((v) => v.pixel))) {
    const vs = tri.map((i) => verts[i]);
    const pixel = vs.map((v) => v.pixel);
    const map = vs.map((v) => v.map);
    const pixelArea = area(pixel);
    if (Math.abs(pixelArea) < 1e-9) continue;     // a sliver of three points on one pixel line covers nothing
    // Both spaces are y-down, so a faithful triangle keeps its orientation. A flip means the image folds over itself.
    if (pixelArea * area(map) <= 0) throw new GeoreferenceError('folded', { ids: vs.filter((v) => v.id !== null).map((v) => v.id) });
    const pixelToMap = mapping(pixel, map);
    const mapToPixel = mapping(map, pixel);
    if (!pixelToMap || !mapToPixel) throw new GeoreferenceError('degenerate');
    result.push({ pixel, map, pixelToMap, mapToPixel });
  }
  return result;
}

/** Twice the signed area. */
const area = (t) => (t[1].x - t[0].x) * (t[2].y - t[0].y) - (t[2].x - t[0].x) * (t[1].y - t[0].y);

/** Barycentric containment (epsilon 1e-9), relative to the last vertex so large map coordinates keep their precision. */
function contains(t, qx, qy) {
  const den = (t[1].y - t[2].y) * (t[0].x - t[2].x) + (t[2].x - t[1].x) * (t[0].y - t[2].y);
  if (den === 0) return false;
  const l0 = ((t[1].y - t[2].y) * (qx - t[2].x) + (t[2].x - t[1].x) * (qy - t[2].y)) / den;
  const l1 = ((t[2].y - t[0].y) * (qx - t[2].x) + (t[0].x - t[2].x) * (qy - t[2].y)) / den;
  const l2 = 1 - l0 - l1;
  const eps = 1e-9;
  return l0 >= -eps && l1 >= -eps && l2 >= -eps;
}

/** Bowyer-Watson Delaunay triangulation, O(n²). Returns vertex-index triples, in the same order as the Swift version. */
function delaunay(pts) {
  const n = pts.length;
  const xs = pts.map((p) => p.x), ys = pts.map((p) => p.y);
  const minX = Math.min(...xs), maxX = Math.max(...xs), minY = Math.min(...ys), maxY = Math.max(...ys);
  const span = Math.max(maxX - minX, maxY - minY, 1) * 100;
  const cx = (minX + maxX) / 2, cy = (minY + maxY) / 2;
  const all = [...pts, { x: cx - span, y: cy - span }, { x: cx + span, y: cy - span }, { x: cx, y: cy + span }];

  const inCircle = (t, p) => {
    const a = all[t[0]], b = all[t[1]], c = all[t[2]];
    const ax = a.x - p.x, ay = a.y - p.y, bx = b.x - p.x, by = b.y - p.y, qx = c.x - p.x, qy = c.y - p.y;
    const det = (ax * ax + ay * ay) * (bx * qy - qx * by)
              - (bx * bx + by * by) * (ax * qy - qx * ay)
              + (qx * qx + qy * qy) * (ax * by - bx * ay);
    const orient = (b.x - a.x) * (c.y - a.y) - (c.x - a.x) * (b.y - a.y);
    return det * (orient > 0 ? 1 : -1) > 0;
  };

  let tris = [[n, n + 1, n + 2]];
  for (let i = 0; i < n; i++) {
    const bad = tris.filter((t) => inCircle(t, all[i]));
    const edgeCount = new Map();
    for (const t of bad) {
      for (const e of [[t[0], t[1]], [t[1], t[2]], [t[2], t[0]]]) {
        const key = e[0] < e[1] ? `${e[0]},${e[1]}` : `${e[1]},${e[0]}`;
        edgeCount.set(key, (edgeCount.get(key) ?? 0) + 1);
      }
    }
    tris = tris.filter((t) => !bad.includes(t));
    const edges = [...edgeCount.keys()].map((k) => k.split(',').map(Number))
      .sort((p, q) => p[0] - q[0] || p[1] - q[1]);
    for (const edge of edges) {
      if (edgeCount.get(`${edge[0]},${edge[1]}`) === 1) tris.push([edge[0], edge[1], i]);
    }
  }
  return tris.filter((t) => t.every((v) => v < n));
}

// MARK: Lookup

/** The triangle containing the pixel, else the global affine. */
export function mapPoint(g, px, py) {
  for (const t of g.triangles) {
    if (contains(t.pixel, px, py)) return apply(t.pixelToMap, px, py);
  }
  return apply(g.pixelToMap, px, py);
}

function coreMapPoint(core, px, py) { return mapPoint(core, px, py); }

export function coordinate(g, px, py) { return unproject(mapPoint(g, px, py)); }

/** The triangle containing the map point, else the global inverse. */
export function pixel(g, lat, lng) {
  const p = project(lat, lng);
  for (const t of g.triangles) {
    if (contains(t.map, p.x, p.y)) return apply(t.mapToPixel, p.x, p.y);
  }
  return apply(g.mapToPixel, p.x, p.y);
}

/** Image corners on the ground: top-left, top-right, bottom-right, bottom-left. */
export function corners(g, width, height) {
  return [[0, 0], [width, 0], [width, height], [0, height]].map(([x, y]) => coordinate(g, x, y));
}
