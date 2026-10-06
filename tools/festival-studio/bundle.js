// Studio state <-> festival.json (plan.md section 4). Pure: no DOM, no files. The export module turns the result into
// bytes, and "Open bundle folder" feeds a parsed manifest back through `stateFromManifest`.

import { validate } from './validate.js';
import { zonedToMs, msToZoned } from './meta.js';

export const SCHEMA_VERSION = 1;
export const MAX_LONG_EDGE = 4096;
export const MIN_ICON_SIZE = 96;
export const kindIconPath = (id) => `icons/${id}.png`;
export const poiIconPath = (id) => `icons/poi-${id}.png`;

const HEX = /^#[0-9A-Fa-f]{6}$/;
const round2 = (v) => Math.round(v * 100) / 100;
const round8 = (v) => Math.round(v * 1e8) / 1e8;

/** The factor that brings the long edge down to 4096 px (1 when it already fits). */
export function exportScale(width, height) {
  const long = Math.max(width, height);
  return long > MAX_LONG_EDGE ? MAX_LONG_EDGE / long : 1;
}

/** The exported image size for a scale. Both axes use their own factor so the result is an exact pixel size. */
export function exportSize(width, height, scale) {
  return { width: Math.max(1, Math.round(width * scale)), height: Math.max(1, Math.round(height * scale)) };
}

/** POIs sorted by kind, then id, so diffs stay readable. */
export const sortPois = (pois) => [...pois].sort((a, b) => (a.kind < b.kind ? -1 : a.kind > b.kind ? 1 : a.id < b.id ? -1 : a.id > b.id ? 1 : 0));

/**
 * The manifest for a Studio state, with keys in the stable order of plan.md section 4.
 * `opts.imageName` is the file the image will be written as, `opts.icons` is { kinds: Set(kindId), pois: Set(poiId) }
 * for the icon files that will exist, and `opts.scale` is the downsample factor (every pixel value is rescaled).
 */
export function buildManifest(state, { imageName, scale = 1, icons = { kinds: new Set(), pois: new Set() } }) {
  const im = state.image ?? { width: 1, height: 1 };
  const out = exportSize(im.width, im.height, scale);
  const sx = out.width / im.width, sy = out.height / im.height;
  const m = state.meta;
  const px = (v) => round2(v * sx), py = (v) => round2(v * sy);

  const kinds = state.kinds.map((k) => {
    const o = { id: k.id, name: k.name };
    if (icons.kinds.has(k.id)) o.icon = kindIconPath(k.id);
    if (k.symbol) o.symbol = k.symbol;
    if (HEX.test(k.tint ?? '')) o.tint = k.tint.toUpperCase();
    o.priority = k.priority;
    o.arrivalRadius = k.arrivalRadius;
    return o;
  });

  const pois = sortPois(state.pois).map((p) => {
    const o = { id: p.id, kind: p.kind, name: p.name };
    // A POI from an opened bundle may be lat/lng only; Studio-made ones always have a pixel position.
    if (Number.isFinite(p.px) && Number.isFinite(p.py)) { o.px = px(p.px); o.py = py(p.py); }
    if (Number.isFinite(p.lat) && Number.isFinite(p.lng)) { o.lat = round8(p.lat); o.lng = round8(p.lng); }
    if (icons.pois.has(p.id)) o.icon = poiIconPath(p.id);
    if (p.note) o.note = p.note;
    return o;
  });

  return {
    schemaVersion: SCHEMA_VERSION,
    id: m.id,
    version: m.version,
    name: m.name,
    timeZone: m.timeZone,
    startsAt: zonedToMs(m.start, m.timeZone),
    endsAt: zonedToMs(m.end, m.timeZone),
    overlay: {
      image: imageName,
      pixelWidth: out.width,
      pixelHeight: out.height,
      model: state.model,
      defaultOpacity: state.overlayOpacity,
      controlPoints: state.points.map((p) => ({ id: p.id, px: px(p.px), py: py(p.py), lat: round8(p.lat), lng: round8(p.lng), note: p.note })),
    },
    kinds,
    pois,
    sets: state.sets ?? [],
  };
}

/** `JSON.stringify` keeps insertion order, so building in the stable order is enough. Two-space indent, trailing newline. */
export const manifestJSON = (manifest) => `${JSON.stringify(manifest, null, 2)}\n`;

/**
 * Problems that stop an export before the validator can even run: things only Studio knows
 * (no image, no dates) that would otherwise surface as confusing validator messages.
 */
export function preflight(state, { imageLoaded }) {
  const issues = [];
  const err = (path, message) => issues.push({ severity: 'error', path, message });
  if (!state.image) err('image', 'Load the map image first.');
  else if (!imageLoaded) err('image', `The image ${state.image.name} is not loaded (it was too big to keep). Load it again on the Meta tab.`);
  if (!state.meta.name.trim()) err('name', 'Give the festival a name on the Meta tab.');
  if (zonedToMs(state.meta.start, state.meta.timeZone) == null) err('startsAt', 'Set the start date and time on the Meta tab.');
  if (zonedToMs(state.meta.end, state.meta.timeZone) == null) err('endsAt', 'Set the end date and time on the Meta tab.');
  return issues;
}

/**
 * Validate the state exactly as it would be exported, without rendering any pixels: the file list is the plan.
 * `icons` says which icon files will exist; the image is assumed to export at the scaled size.
 * Returns { manifest, issues, georef, plan } where plan = { imageName, imageSize, scale }.
 */
export function validateState(state, { imageLoaded, imageName = 'map.jpg', icons }) {
  const pre = preflight(state, { imageLoaded });
  const scale = state.image ? exportScale(state.image.width, state.image.height) : 1;
  const manifest = buildManifest(state, { imageName, scale, icons });
  if (pre.length > 0) return { manifest, issues: pre, georef: null, plan: { imageName, scale } };
  const size = exportSize(state.image.width, state.image.height, scale);
  // Studio never writes artist photos, so a set's image counts as present (the user copies the files in) with one warning.
  const setImages = [...new Set((manifest.sets ?? []).map((s) => s.image).filter(Boolean))];
  const present = new Set([imageName, ...[...icons.kinds].map(kindIconPath), ...[...icons.pois].map(poiIconPath), ...setImages]);
  const { issues, georef } = validate(manifest, {
    exists: (p) => present.has(p),
    imageSize: (p) => (p === imageName ? size : null),
  });
  if (setImages.length > 0) {
    issues.push({ severity: 'warning', path: 'sets', message: `${setImages.length} artist photo${setImages.length === 1 ? ' is' : 's are'} named in the sets but Studio does not write them: make sure they are in the bundle folder (for example artists/)` });
  }
  return { manifest, issues, georef, plan: { imageName, scale, imageSize: size } };
}

/** "Flies to" target for a validator path such as "pois[3].px" or "overlay.controlPoints[1]". */
export function issueTarget(path, manifest) {
  let m = /^pois\[(\d+)\]/.exec(path);
  if (m && manifest.pois[+m[1]]) return { type: 'poi', id: manifest.pois[+m[1]].id };
  m = /^overlay\.controlPoints\[(\d+)\]/.exec(path);
  if (m && manifest.overlay.controlPoints[+m[1]]) return { type: 'point', id: manifest.overlay.controlPoints[+m[1]].id };
  m = /^kinds\[(\d+)\]/.exec(path);
  if (m && manifest.kinds[+m[1]]) return { type: 'kind', id: manifest.kinds[+m[1]].id };
  if (/^(id|name|timeZone|startsAt|endsAt)$/.test(path)) return { type: 'meta' };
  return null;
}

/**
 * The reverse of `buildManifest`: Studio state from a parsed festival.json (for "Open bundle folder").
 * Kinds and POIs come back without crops; `hasIcon` records which had an icon file, and the caller attaches the images.
 * The next export's version is the opened one plus one.
 */
export function stateFromManifest(manifest, { fileName = 'map' } = {}) {
  const o = manifest.overlay;
  const cps = o.controlPoints ?? [];
  const nextId = cps.reduce((n, p) => { const mm = /^cp(\d+)$/.exec(p.id); return mm ? Math.max(n, +mm[1] + 1) : n; }, cps.length + 1);
  return {
    meta: {
      name: manifest.name, id: manifest.id, idAuto: false, timeZone: manifest.timeZone,
      start: msToZoned(manifest.startsAt, manifest.timeZone), end: msToZoned(manifest.endsAt, manifest.timeZone),
      version: (manifest.version ?? 0) + 1,
    },
    image: { name: fileName, width: o.pixelWidth, height: o.pixelHeight },
    points: cps.map((p) => ({ id: p.id, px: p.px, py: p.py, lat: p.lat, lng: p.lng, note: p.note ?? '', snapped: false })),
    model: o.model,
    nextId,
    overlayOpacity: o.defaultOpacity ?? 0.9,
    kinds: (manifest.kinds ?? []).map((k) => ({
      id: k.id, name: k.name, idAuto: false, symbol: k.symbol ?? '', tint: k.tint ?? '#7B61FF',
      priority: k.priority ?? 'low', arrivalRadius: k.arrivalRadius ?? 25, crop: null, hasIcon: k.icon != null,
    })),
    pois: (manifest.pois ?? []).map((p) => ({
      id: p.id, kind: p.kind, name: p.name, px: p.px ?? null, py: p.py ?? null,
      lat: p.lat ?? null, lng: p.lng ?? null, note: p.note ?? '', iconCrop: null, hasIcon: p.icon != null,
    })),
    sets: manifest.sets ?? [],
  };
}
