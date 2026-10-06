// Festival bundle validation for Studio: the same rules, paths and messages as Sources/FestyCore/FestivalValidator.swift
// (plan.md section 4). Pure: it never touches the file system; the caller says what the bundle folder contains.
import { fit, MIN_POINTS, coordinate, corners, GeoreferenceError } from './georef.js';

export const SUPPORTED_SCHEMA_VERSION = 1;
const ID = /^[A-Za-z0-9_-]{1,40}$/;

const issue = (severity, path, message) => ({ severity, path, message });

/** Ground distance in metres between two lat/lng pairs (haversine; only used for 25 m and 5 km warnings). */
function distanceMeters(a, b) {
  const R = 6_371_000, rad = (d) => d * Math.PI / 180;
  const dLat = rad(b.lat - a.lat), dLng = rad(b.lng - a.lng);
  const h = Math.sin(dLat / 2) ** 2 + Math.cos(rad(a.lat)) * Math.cos(rad(b.lat)) * Math.sin(dLng / 2) ** 2;
  return 2 * R * Math.asin(Math.sqrt(h));
}

function validTimeZone(name) {
  try { new Intl.DateTimeFormat('en-US', { timeZone: name }); return true; } catch { return false; }
}

/**
 * Every issue found in a manifest.
 * `files` describes the bundle folder: { exists(relativePath) -> bool, imageSize(relativePath) -> {width,height} | null }.
 * Returns { issues, georef } where georef is the fitted overlay (null when it can't be fitted).
 */
export function validate(m, files) {
  const issues = [];
  const error = (path, message) => issues.push(issue('error', path, message));
  const warn = (path, message) => issues.push(issue('warning', path, message));

  if (m.schemaVersion !== SUPPORTED_SCHEMA_VERSION) {
    error('schemaVersion', `unsupported schemaVersion ${m.schemaVersion} (this app reads ${SUPPORTED_SCHEMA_VERSION})`);
  }

  // IDs
  const checkId = (id, path) => {
    if (!ID.test(id)) error(path, `"${id}" is not a valid id (1-40 letters, digits, _ or -)`);
  };
  checkId(m.id, 'id');
  (m.kinds ?? []).forEach((k, i) => {
    checkId(k.id, `kinds[${i}].id`);
    // A crew pin can wear the kind's icon as "fest:<id>", and pin icons are capped at 40 characters.
    if (k.id.length > 35) error(`kinds[${i}].id`, 'kind ids can be at most 35 characters (pins store "fest:<id>")');
  });
  (m.pois ?? []).forEach((p, i) => checkId(p.id, `pois[${i}].id`));
  m.overlay.controlPoints.forEach((p, i) => checkId(p.id, `overlay.controlPoints[${i}].id`));
  (m.sets ?? []).forEach((s, i) => checkId(s.id, `sets[${i}].id`));

  // Duplicates
  const duplicates = (ids, what, path) => {
    const seen = new Set();
    ids.forEach((id, i) => {
      if (seen.has(id)) error(`${path}[${i}].id`, `duplicate ${what} id "${id}"`);
      seen.add(id);
    });
  };
  duplicates((m.kinds ?? []).map((k) => k.id), 'kind', 'kinds');
  duplicates((m.pois ?? []).map((p) => p.id), 'POI', 'pois');
  duplicates(m.overlay.controlPoints.map((p) => p.id), 'control point', 'overlay.controlPoints');

  // Times
  if (m.startsAt >= m.endsAt) error('startsAt', 'startsAt must be before endsAt');
  if (!validTimeZone(m.timeZone)) error('timeZone', `"${m.timeZone}" is not an IANA time zone`);

  // Image
  const o = m.overlay;
  const w = o.pixelWidth, h = o.pixelHeight;
  if (!(o.pixelWidth > 0) || !(o.pixelHeight > 0)) error('overlay.pixelWidth', 'pixelWidth and pixelHeight must be positive');
  checkFile(o.image, 'overlay.image', files, error);
  const size = files.imageSize(o.image);
  if (size) {
    if (size.width !== o.pixelWidth || size.height !== o.pixelHeight) {
      error('overlay.image', `image is ${size.width}×${size.height} px but pixelWidth/pixelHeight say ${o.pixelWidth}×${o.pixelHeight}`);
    }
    if (Math.max(size.width, size.height) > 4096) {
      warn('overlay.image', `long edge is ${Math.max(size.width, size.height)} px; maps over 4096 px use a lot of memory`);
    }
  } else if (files.exists(o.image)) {
    error('overlay.image', `can't read ${o.image} as an image`);
  }

  // Kinds
  const kindIds = new Set((m.kinds ?? []).map((k) => k.id));
  (m.kinds ?? []).forEach((k, i) => {
    if (k.icon != null) checkFile(k.icon, `kinds[${i}].icon`, files, error);
    if (k.arrivalRadius != null && k.arrivalRadius <= 0) error(`kinds[${i}].arrivalRadius`, 'arrivalRadius must be positive');
  });

  // POIs
  (m.pois ?? []).forEach((p, i) => {
    const path = `pois[${i}]`;
    if (!kindIds.has(p.kind)) error(`${path}.kind`, `unknown kind "${p.kind}"`);
    if (p.icon != null) checkFile(p.icon, `${path}.icon`, files, error);
    const hasPixel = p.px != null && p.py != null, hasGeo = p.lat != null && p.lng != null;
    if (!hasPixel && !hasGeo) error(path, `"${p.id}" has no position (needs px+py or lat+lng)`);
    if (hasPixel && !(p.px >= 0 && p.px <= w && p.py >= 0 && p.py <= h)) {
      error(`${path}.px`, `"${p.id}" is at pixel (${p.px}, ${p.py}), outside the ${o.pixelWidth}×${o.pixelHeight} image`);
    }
    if (hasGeo && !(p.lat >= -90 && p.lat <= 90 && p.lng >= -180 && p.lng <= 180)) {
      error(`${path}.lat`, `"${p.id}" has lat/lng out of range`);
    }
  });

  // Sets
  const poiKinds = new Map();
  (m.pois ?? []).forEach((p) => { if (!poiKinds.has(p.id)) poiKinds.set(p.id, p.kind); });
  (m.sets ?? []).forEach((s, i) => {
    const path = `sets[${i}]`;
    if (poiKinds.has(s.poiId)) {
      if (poiKinds.get(s.poiId) !== 'stage') warn(`${path}.poiId`, `set "${s.id}" is at "${s.poiId}", which is not a stage`);
    } else {
      error(`${path}.poiId`, `set "${s.id}" points at missing POI "${s.poiId}"`);
    }
    const artist = String(s.artist ?? '').trim();
    if (artist === '') error(`${path}.artist`, `set "${s.id}" has no artist name`);
    // The artist becomes the title of a schedule entry, and plan titles are capped at 80 characters.
    if ([...artist].length > 80) error(`${path}.artist`, 'artist names can be at most 80 characters (they become the plan title)');
    if (s.endAt <= s.startAt) error(`${path}.endAt`, `set "${s.id}" must end after it starts`);
    else if (s.startAt < m.startsAt || s.endAt > m.endsAt) warn(`${path}.startAt`, `set "${s.id}" is outside the festival dates`);
    if (s.genre != null && [...s.genre].length > 40) error(`${path}.genre`, 'genre can be at most 40 characters');
    if (s.blurb != null && [...s.blurb].length > 280) error(`${path}.blurb`, 'blurb can be at most 280 characters');
    if (s.image != null) checkFile(s.image, `${path}.image`, files, error);
  });
  duplicates((m.sets ?? []).map((s) => s.id), 'set', 'sets');

  // Georeference
  const georef = fitOverlay(m, error);
  if (georef) {
    const rms = georef.leaveOneOutRmsMeters;
    if (rms != null) {
      if (rms > 10) warn('overlay.controlPoints', `leave-one-out RMS is ${rms.toFixed(1)} m (over 10 m): check for a misplaced point`);
      if (o.model !== 'piecewise' && rms > 8 && o.controlPoints.length >= 6) {
        warn('overlay.model', `leave-one-out RMS is ${rms.toFixed(1)} m with ${o.controlPoints.length} points: try "piecewise"`);
      }
    }
    o.controlPoints.forEach((p, i) => {
      const e = georef.leaveOneOutMeters[p.id];
      if (e != null && e > 20) {
        warn(`overlay.controlPoints[${i}]`, `"${p.id}" is ${e.toFixed(0)} m off when left out (over 20 m): bad click or distorted map`);
      }
    });
    (m.pois ?? []).forEach((p, i) => {
      if (p.px == null || p.py == null || p.lat == null || p.lng == null) return;
      const drawn = coordinate(georef, p.px, p.py);
      const d = distanceMeters({ lat: p.lat, lng: p.lng }, drawn);
      if (d > 25) warn(`pois[${i}]`, `surveyed position of "${p.id}" is ${d.toFixed(0)} m from where the map draws it: add control points nearby`);
    });
    const c = corners(georef, w, h);
    const diagonal = distanceMeters(c[0], c[2]);
    if (diagonal > 5000) warn('overlay', `the overlay is ${(diagonal / 1000).toFixed(1)} km across: probably the wrong scale`);
  }
  return { issues, georef };
}

function fitOverlay(m, error) {
  const o = m.overlay;
  if (!(o.pixelWidth > 0 && o.pixelHeight > 0)) return null;
  const needed = MIN_POINTS[o.model] ?? 3;
  if (o.controlPoints.length < needed) {
    error('overlay.controlPoints', `model "${o.model}" needs at least ${needed} control points, found ${o.controlPoints.length}`);
    return null;
  }
  for (let i = 0; i < o.controlPoints.length; i++) {
    const p = o.controlPoints[i];
    if (!(p.lat >= -90 && p.lat <= 90 && p.lng >= -180 && p.lng <= 180)) {
      error(`overlay.controlPoints[${i}]`, `"${p.id}" has lat/lng out of range`);
      return null;
    }
  }
  try {
    return fit(o.controlPoints, o.model, { width: o.pixelWidth, height: o.pixelHeight });
  } catch (e) {
    if (!(e instanceof GeoreferenceError)) throw e;
    if (e.kind === 'degenerate') error('overlay.controlPoints', 'the control points lie on one line (or share a pixel): spread them around the map');
    else if (e.kind === 'mirrored') error('overlay.controlPoints', 'the fit is mirrored: two points are probably swapped, or east and west are reversed');
    else if (e.kind === 'folded') error('overlay.controlPoints', `the map folds over itself near ${e.ids.join(', ')}: two points are probably swapped or badly placed`);
    else error('overlay.controlPoints', `can't fit the overlay: ${e.kind}`);
    return null;
  }
}

/** Paths must stay inside the bundle folder and point at a real file. */
function checkFile(relative, path, files, error) {
  if (relative.startsWith('/') || relative.split('/').includes('..')) {
    error(path, `"${relative}" must be a path inside the bundle folder`);
  } else if (!files.exists(relative)) {
    error(path, `file "${relative}" is missing`);
  }
}

/** Pixel size from the first bytes of a PNG or JPEG file (null for anything else). */
export function imageSizeFromBytes(bytes) {
  const b = bytes instanceof Uint8Array ? bytes : new Uint8Array(bytes);
  if (b.length > 24 && b[0] === 0x89 && b[1] === 0x50 && b[2] === 0x4e && b[3] === 0x47) {
    const dv = new DataView(b.buffer, b.byteOffset, b.byteLength);
    return { width: dv.getUint32(16), height: dv.getUint32(20) };
  }
  if (b.length > 4 && b[0] === 0xff && b[1] === 0xd8) {
    const dv = new DataView(b.buffer, b.byteOffset, b.byteLength);
    let i = 2;
    while (i + 9 < b.length) {
      if (b[i] !== 0xff) { i++; continue; }
      const marker = b[i + 1];
      if (marker === 0xd8 || marker === 0x01 || (marker >= 0xd0 && marker <= 0xd7)) { i += 2; continue; }
      const length = dv.getUint16(i + 2);
      const isFrame = marker >= 0xc0 && marker <= 0xcf && marker !== 0xc4 && marker !== 0xc8 && marker !== 0xcc;
      if (isFrame) return { height: dv.getUint16(i + 5), width: dv.getUint16(i + 7) };
      i += 2 + length;
    }
  }
  return null;
}
