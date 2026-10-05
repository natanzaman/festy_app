// Real streets from OpenStreetMap (Overpass): street lines for the ground pane and the street check, and
// intersections for snapping control points. The parsing and snapping are pure; StreetsService does the fetching.
//
// Overpass etiquette (plan.md section 7): one request per bbox change (debounced 1 s), cached, and the credit
// "Streets © OpenStreetMap contributors" shown wherever streets are.

export const OVERPASS_URL = 'https://overpass-api.de/api/interpreter';
export const STREETS_CREDIT = 'Streets © OpenStreetMap contributors';
export const SNAP_RADIUS_PX = 15;
export const MARGIN_METERS = 300;
export const DEBOUNCE_MS = 1000;
export const FETCH_TIMEOUT_MS = 40_000;
/** A request bigger than this (degrees on either side) is not made: it would be slow and rude to Overpass. */
export const MAX_SPAN_DEGREES = 0.08;

// MARK: Bounding boxes ({ south, west, north, east })

export function expandBounds(b, meters) {
  const dLat = meters / 111_320;
  const dLng = meters / (111_320 * Math.max(0.05, Math.cos(((b.south + b.north) / 2) * Math.PI / 180)));
  return { south: b.south - dLat, west: b.west - dLng, north: b.north + dLat, east: b.east + dLng };
}

export const boundsContain = (outer, inner) =>
  outer.south <= inner.south && outer.west <= inner.west && outer.north >= inner.north && outer.east >= inner.east;

export const boundsTooLarge = (b) => b.north - b.south > MAX_SPAN_DEGREES || b.east - b.west > MAX_SPAN_DEGREES;

export const boundsOf = (points) => ({
  south: Math.min(...points.map((p) => p.lat)), north: Math.max(...points.map((p) => p.lat)),
  west: Math.min(...points.map((p) => p.lng)), east: Math.max(...points.map((p) => p.lng)),
});

export function overpassQuery(b) {
  const r = (v) => v.toFixed(6);
  return `[out:json][timeout:25];way["highway"](${r(b.south)},${r(b.west)},${r(b.north)},${r(b.east)});out geom;`;
}

// MARK: Parsing

/** Overpass JSON -> [{ id, name, highway, pts: [{lat, lng}] }]. Ways without geometry are dropped. */
export function parseWays(json) {
  const ways = [];
  for (const el of json?.elements ?? []) {
    if (el.type !== 'way' || !Array.isArray(el.geometry) || el.geometry.length < 2) continue;
    ways.push({
      id: el.id,
      name: el.tags?.name ?? null,
      highway: el.tags?.highway ?? null,
      pts: el.geometry.map((g) => ({ lat: g.lat, lng: g.lon })),
    });
  }
  return ways;
}

const nodeKey = (p) => `${p.lat.toFixed(7)},${p.lng.toFixed(7)}`;

/**
 * Nodes where 2 or more named or service ways meet: [{ lat, lng, names }].
 * Two ways with the same name don't count on their own: a street split into several ways isn't a junction.
 * Nodes are matched by coordinate, because `out geom` doesn't have to carry node ids.
 */
export function buildIntersections(ways) {
  const nodes = new Map();   // key -> { lat, lng, groups: Map(groupKey -> name|null) }
  for (const w of ways) {
    if (!w.name && w.highway !== 'service') continue;
    const group = w.name ? `n:${w.name}` : `w:${w.id}`;
    for (const p of w.pts) {
      const key = nodeKey(p);
      let n = nodes.get(key);
      if (!n) nodes.set(key, n = { lat: p.lat, lng: p.lng, groups: new Map() });
      n.groups.set(group, w.name);
    }
  }
  const out = [];
  for (const n of nodes.values()) {
    if (n.groups.size < 2) continue;
    const names = [...new Set([...n.groups.values()].filter(Boolean))].sort();
    out.push({ lat: n.lat, lng: n.lng, names });
  }
  return out;
}

/** "Kennedy Dr × Chain of Lakes Dr", for pre-filling a control point's note. */
export const intersectionLabel = (i) => i.names.join(' × ');

// MARK: Snapping

/**
 * The closest intersection within `radiusPx` screen pixels of `click`, else null.
 * `toPoint(lat, lng)` projects to screen pixels, so this stays independent of Leaflet.
 */
export function nearestIntersection(intersections, click, toPoint, radiusPx = SNAP_RADIUS_PX) {
  let best = null, bestDist = radiusPx;
  for (const i of intersections) {
    const p = toPoint(i.lat, i.lng);
    const d = Math.hypot(p.x - click.x, p.y - click.y);
    if (d <= bestDist) { best = i; bestDist = d; }
  }
  return best;
}

// MARK: Service

/**
 * Keeps every way fetched so far and fetches more when asked to cover a new area.
 * `want(key, bounds)` records what a caller needs (callers: 'view' for the ground pane, 'footprint' for the street check);
 * after `debounceMs` of quiet it fetches whatever isn't already covered, one request at a time.
 * status: { state: 'idle'|'loading'|'ok'|'error'|'tooLarge', message, ways, intersections }.
 */
export class StreetsService {
  constructor({ fetchImpl = (...a) => fetch(...a), debounceMs = DEBOUNCE_MS, retryAfterMs = 10_000, timeoutMs = FETCH_TIMEOUT_MS, onChange = () => {} } = {}) {
    this.fetchImpl = fetchImpl;
    this.debounceMs = debounceMs;
    this.timeoutMs = timeoutMs;
    this.retryAfterMs = retryAfterMs;
    this.onChange = onChange;
    this.ways = new Map();          // way id -> way
    this.cachedBounds = [];         // every bbox fetched successfully
    this.wanted = new Map();        // key -> bounds
    this.timer = null;
    this.running = false;
    this.failedAt = -Infinity;
    this.requests = 0;              // network requests made (for tests and the status line)
    this.intersections = [];
    this.status = { state: 'idle', message: '' };
  }

  allWays() { return [...this.ways.values()]; }

  want(key, bounds) {
    if (!bounds) { this.wanted.delete(key); return; }
    this.wanted.set(key, bounds);
    clearTimeout(this.timer);
    this.timer = setTimeout(() => this.flush(), this.debounceMs);
  }

  /** Tries again now (the "Retry" button), skipping the back-off after a failure. */
  retry() { this.failedAt = -Infinity; clearTimeout(this.timer); return this.flush(); }

  /** Cancels everything pending (used when the street layers are turned off). */
  clearWanted() { this.wanted.clear(); clearTimeout(this.timer); }

  covered(b) { return this.cachedBounds.some((c) => boundsContain(c, b)); }

  async flush() {
    if (this.running) { this.timer = setTimeout(() => this.flush(), this.debounceMs); return; }
    const todo = [...this.wanted.values()].filter((b) => !this.covered(b));
    if (todo.length === 0) { if (this.wanted.size > 0 && this.status.state !== 'ok') this.setStatus('ok'); return; }
    if (Date.now() - this.failedAt < this.retryAfterMs) {
      this.timer = setTimeout(() => this.flush(), this.retryAfterMs - (Date.now() - this.failedAt));
      return;
    }
    this.running = true;
    try {
      for (const want of todo) {
        if (this.covered(want)) continue;
        if (boundsTooLarge(want)) { this.setStatus('tooLarge', 'Zoom in to load streets.'); continue; }
        const box = expandBounds(want, MARGIN_METERS);
        this.setStatus('loading', 'Loading streets…');
        const json = await this.fetchJson(box);
        for (const w of parseWays(json)) this.ways.set(w.id, w);
        this.cachedBounds.push(box);
        this.intersections = buildIntersections(this.allWays());
        this.setStatus('ok');
      }
    } catch (e) {
      this.failedAt = Date.now();
      this.setStatus('error', `Streets unavailable (${e.message}). Snapping is off; click freely or hold Alt.`);
    } finally {
      this.running = false;
    }
  }

  async fetchJson(box) {
    this.requests += 1;
    // No custom headers: Overpass answers 406 to a client without a User-Agent, and browsers send their own.
    // The abort stops a hung connection from leaving "Loading streets…" up forever (the server's own limit is 25 s).
    const signal = typeof AbortSignal !== 'undefined' && AbortSignal.timeout ? AbortSignal.timeout(this.timeoutMs) : undefined;
    const res = await this.fetchImpl(OVERPASS_URL, { method: 'POST', body: new URLSearchParams({ data: overpassQuery(box) }), signal });
    if (!res.ok) throw new Error(`Overpass HTTP ${res.status}`);
    return res.json();
  }

  setStatus(state, message = '') {
    this.status = { state, message };
    this.onChange(this.status);
  }
}
