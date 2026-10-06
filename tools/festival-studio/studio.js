// Festival Studio, step 8b: the placement UI (Meta and Control points tabs). The Lineup tab (lineup-tab.js) imports set times.
// Two Leaflet panes (the festival image in L.CRS.Simple, the real ground), control points, model fit with leave-one-out
// error, a live mesh preview, and the street check. Step 8c adds the Kinds, POIs and Validate tabs (kinds.js, pois.js,
// export.js), which talk to this file through the `ctx` object near the bottom.

import { fit, pixel, corners, MIN_POINTS, GeoreferenceError } from './georef.js';
import { slugify, zonedToMs, msToZoned, isValidTimeZone, parseLatLng } from './meta.js';
import {
  StreetsService, nearestIntersection, intersectionLabel, boundsOf, SNAP_RADIUS_PX,
} from './streets.js';
import { initKinds } from './kinds.js';
import { initPois } from './pois.js';
import { initExport } from './export.js';
import { initLineup } from './lineup-tab.js';

const $ = (id) => document.getElementById(id);
const L = globalThis.L;

if (!L) {
  document.body.insertAdjacentHTML('afterbegin',
    '<div style="padding:16px;background:#7a1f1f;color:#fff">Leaflet could not be loaded from cdnjs.cloudflare.com. Check the network and reload. Studio needs it for both maps.</div>');
  throw new Error('Leaflet is not available');
}
const { MeshImageLayer, StreetLinesLayer } = await import('./mesh-layer.js');

// MARK: Constants and small helpers

/** A tiny event bus for the tab modules: 'structure' (a whole new session), 'image', 'kinds', 'pois', 'fit', 'mode', 'detectImage'. */
const handlers = {};
const on = (name, fn) => { (handlers[name] ??= []).push(fn); };
const emit = (name, ...args) => { for (const fn of handlers[name] ?? []) fn(...args); };

const STORAGE_KEY = 'festy-studio-v1';
const MODELS = ['similarity', 'affine', 'piecewise'];
const MODEL_NAMES = { similarity: 'Similarity', affine: 'Affine', piecewise: 'Piecewise' };
/** The simplest model within this many metres of the best leave-one-out RMS is the recommended one. */
const RECOMMEND_SLACK_M = 2;
const AMBER_M = 10, RED_M = 20;
/** A bigger file than this is not kept in localStorage (the 5 MB quota is shared with everything else). */
const MAX_PERSISTED_IMAGE_BYTES = 1_500_000;
const TIME_ZONES = [
  'America/Los_Angeles', 'America/Denver', 'America/Phoenix', 'America/Chicago', 'America/New_York', 'America/Anchorage',
  'Pacific/Honolulu', 'America/Toronto', 'America/Mexico_City', 'America/Sao_Paulo', 'Europe/London', 'Europe/Dublin',
  'Europe/Paris', 'Europe/Berlin', 'Europe/Amsterdam', 'Europe/Madrid', 'Europe/Rome', 'Africa/Johannesburg',
  'Asia/Dubai', 'Asia/Kolkata', 'Asia/Tokyo', 'Australia/Sydney', 'Pacific/Auckland', 'UTC',
];

/** In L.CRS.Simple, lat = -py and lng = px. These two are the only place that convention appears. */
const toPx = (latlng) => ({ x: latlng.lng, y: -latlng.lat });
const toLatLng = (px, py) => L.latLng(-py, px);

const round1 = (v) => Math.round(v * 10) / 10;
const round8 = (v) => Math.round(v * 1e8) / 1e8;
const fmtM = (v) => (v < 10 ? v.toFixed(1) : Math.round(v).toString());
const safeId = (id) => String(id).replace(/[^A-Za-z0-9_-]/g, '');

// MARK: State (what autosave keeps)

const blankState = () => ({
  meta: { name: '', id: '', idAuto: true, timeZone: 'America/Los_Angeles', start: '', end: '', version: 1 },
  image: null,           // { name, width, height }: the pixels themselves are not part of the state
  points: [],            // { id, px, py, lat, lng, note, snapped }, in file order
  model: 'affine',
  nextId: 1,
  ui: { snap: true, showOverlay: true, opacity: 0.6, streetCheck: false, threshold: 0.8 },
  overlayOpacity: 0.9,   // the bundle's defaultOpacity (the preview slider above is only for Studio)
  kinds: [],             // { id, name, idAuto, symbol, tint, priority, arrivalRadius, crop: {x,y,w,h}|null, hasIcon }
  legendRect: null,      // detection ignores matches inside it
  pois: [],              // { id, kind, name, px, py, lat, lng, note, iconCrop }
  detectImage: null,     // { name, width, height }: pixels live in memory only
  sets: [],
});

const finite = (v) => typeof v === 'number' && Number.isFinite(v);
const cleanRect = (r) => (r && [r.x, r.y, r.w, r.h].every(finite) && r.w > 0 && r.h > 0 ? { x: r.x, y: r.y, w: r.w, h: r.h } : null);

function sanitize(s) {
  const base = blankState();
  const out = {
    meta: { ...base.meta, ...(s.meta ?? {}) },
    image: s.image && s.image.width > 0 && s.image.height > 0 ? { name: String(s.image.name ?? ''), width: +s.image.width, height: +s.image.height } : null,
    points: (Array.isArray(s.points) ? s.points : []).filter((p) => [p.px, p.py, p.lat, p.lng].every(Number.isFinite) && /^[A-Za-z0-9_-]+$/.test(p.id))
      .map((p) => ({ id: p.id, px: p.px, py: p.py, lat: p.lat, lng: p.lng, note: String(p.note ?? ''), snapped: !!p.snapped })),
    model: MODELS.includes(s.model) ? s.model : base.model,
    nextId: Number.isInteger(s.nextId) ? s.nextId : 1,
    ui: { ...base.ui, ...(s.ui ?? {}) },
    overlayOpacity: finite(s.overlayOpacity) && s.overlayOpacity >= 0 && s.overlayOpacity <= 1 ? s.overlayOpacity : base.overlayOpacity,
    kinds: (Array.isArray(s.kinds) ? s.kinds : []).filter((k) => /^[A-Za-z0-9_-]{1,35}$/.test(k?.id)).map((k) => ({
      id: k.id, name: String(k.name ?? k.id), idAuto: !!k.idAuto, symbol: String(k.symbol ?? ''),
      tint: /^#[0-9A-Fa-f]{6}$/.test(k.tint) ? k.tint.toUpperCase() : '#7B61FF',
      priority: ['required', 'high', 'low'].includes(k.priority) ? k.priority : 'low',
      arrivalRadius: finite(k.arrivalRadius) && k.arrivalRadius > 0 ? k.arrivalRadius : 25, crop: cleanRect(k.crop), hasIcon: !!k.hasIcon,
    })),
    legendRect: cleanRect(s.legendRect),
    pois: (Array.isArray(s.pois) ? s.pois : []).filter((p) => /^[A-Za-z0-9_-]{1,40}$/.test(p?.id) && typeof p.kind === 'string' && (finite(p.px) && finite(p.py) || finite(p.lat) && finite(p.lng)))
      .map((p) => ({ id: p.id, kind: p.kind, name: String(p.name ?? p.id), px: finite(p.px) ? p.px : null, py: finite(p.py) ? p.py : null,
        lat: finite(p.lat) ? p.lat : null, lng: finite(p.lng) ? p.lng : null, note: String(p.note ?? ''), iconCrop: cleanRect(p.iconCrop), hasIcon: !!p.hasIcon })),
    detectImage: null,
    sets: Array.isArray(s.sets) ? s.sets : [],
  };
  if (!isValidTimeZone(out.meta.timeZone)) out.meta.timeZone = base.meta.timeZone;
  return out;
}

let state = blankState();
/** Icon pictures that came from an opened bundle (and so have no crop), by kind id and POI id. In memory only. */
const assets = { kindIcons: new Map(), poiIcons: new Map() };
let persistedImage = null;   // data URL of the image, kept only when small

try {
  const raw = localStorage.getItem(STORAGE_KEY);
  if (raw) {
    const saved = JSON.parse(raw);
    state = sanitize(saved.state ?? {});
    persistedImage = typeof saved.imageData === 'string' ? saved.imageData : null;
  }
} catch { /* blocked or corrupt storage: start fresh */ }

// MARK: Autosave

let saveTimer = null;
function scheduleSave() { clearTimeout(saveTimer); saveTimer = setTimeout(save, 400); }

function setSaveStatus(text, bad = false) {
  $('autosave').textContent = text;
  $('autosave').classList.toggle('bad', bad);
}

function save() {
  const time = new Date().toLocaleTimeString([], { hour: '2-digit', minute: '2-digit', second: '2-digit' });
  try {
    try {
      localStorage.setItem(STORAGE_KEY, JSON.stringify({ state, imageData: persistedImage }));
      setSaveStatus(`Autosaved ${time}`, false);
    } catch {
      // Probably over quota: keep the points and drop the picture, which can be re-added.
      localStorage.setItem(STORAGE_KEY, JSON.stringify({ state, imageData: null }));
      setSaveStatus(`Autosaved ${time} (image not kept: too big)`, true);
    }
  } catch {
    setSaveStatus('Autosave unavailable (storage blocked)', true);
  }
}

// MARK: Maps

const imageMap = L.map('image-map', { crs: L.CRS.Simple, minZoom: -4, maxZoom: 4, zoomSnap: 0.25, zoomAnimation: false, attributionControl: false });
imageMap.setView([0, 0], 0);

// Canvas layers don't follow Leaflet's zoom animation, so both maps zoom without it.
const groundMap = L.map('ground-map', { zoomAnimation: false, maxZoom: 21 });
const esri = L.tileLayer('https://server.arcgisonline.com/ArcGIS/rest/services/World_Imagery/MapServer/tile/{z}/{y}/{x}',
  { maxNativeZoom: 19, maxZoom: 21, attribution: 'Tiles © Esri' }).addTo(groundMap);
const osm = L.tileLayer('https://tile.openstreetmap.org/{z}/{x}/{y}.png',
  { maxNativeZoom: 19, maxZoom: 21, attribution: '© OpenStreetMap contributors' });
L.control.layers({ 'Satellite (Esri)': esri, 'Street map (OSM)': osm }, {}, { collapsed: false }).addTo(groundMap);

// Tell the user when the ground tiles aren't arriving (blocked network, Esri down) instead of a silent grey map.
let tileOk = 0, tileBad = 0;
for (const layer of [esri, osm]) {
  layer.on('tileload', () => { tileOk++; $('ground-notice').classList.add('hidden'); });
  layer.on('tileerror', () => {
    tileBad++;
    if (tileOk === 0 && tileBad >= 4) {
      $('ground-notice').textContent = 'Ground tiles are not loading. Esri (or OpenStreetMap) may be blocked or offline; you can still enter points with the lat, lng box.';
      $('ground-notice').classList.remove('hidden');
    }
  });
}

groundMap.setView([37.7694, -122.4862], 16);   // Golden Gate Park, where the demo festivals sit

// MARK: Image

let imageEl = null, imageUrl = null;
let imageBlob = null;    // the file the picture came from (kept for export), when known
let detectEl = null;     // optional second picture, same size, used only for icon detection
let imageOverlay = null, imageFrame = null, mesh = null;

const imageBounds = () => (state.image ? L.latLngBounds([-state.image.height, 0], [0, state.image.width]) : null);

function readAsDataURL(file) {
  return new Promise((resolve, reject) => {
    const r = new FileReader();
    r.onload = () => resolve(r.result);
    r.onerror = () => reject(r.error);
    r.readAsDataURL(file);
  });
}

async function loadImageFile(file) {
  if (!file || !/^image\//.test(file.type)) { setAddStatus('That is not an image file (PNG, JPEG or WebP).', true); return; }
  const url = URL.createObjectURL(file);
  const img = new Image();
  img.src = url;
  try { await img.decode(); } catch { URL.revokeObjectURL(url); setAddStatus('Could not read that image.', true); return; }
  const previous = state.image;
  imageBlob = file;
  persistedImage = file.size <= MAX_PERSISTED_IMAGE_BYTES ? await readAsDataURL(file).catch(() => null) : null;
  state.image = { name: file.name, width: img.naturalWidth, height: img.naturalHeight };
  useImage(img, url);
  imageMap.fitBounds(imageBounds(), { animate: false });
  const sizeChanged = previous && state.points.length > 0 && (previous.width !== state.image.width || previous.height !== state.image.height);
  setAddStatus(sizeChanged ? `This image is ${state.image.width}×${state.image.height} but the points were placed on ${previous.width}×${previous.height}. They are in pixels, so check them.` : '', sizeChanged);
  renderMeta();
  commit();
  emit('image');
}

/** Puts a decoded image on the image pane and (re)builds the ground-pane layer that warps it. */
function useImage(img, url) {
  if (imageUrl && imageUrl.startsWith('blob:')) URL.revokeObjectURL(imageUrl);
  imageEl = img;
  imageUrl = url;
  imageOverlay?.remove();
  imageOverlay = L.imageOverlay(url, imageBounds(), { interactive: false }).addTo(imageMap);
  imageOverlay.bringToBack();
  mesh?.remove();
  mesh = new MeshImageLayer(img, state.image.width, state.image.height);
  drawImageFrame();
}

/** With no picture (reload without a kept image) the pane still shows where the picture's edges are. */
function drawImageFrame() {
  imageFrame?.remove();
  imageFrame = null;
  const b = imageBounds();
  if (b) imageFrame = L.rectangle(b, { color: '#7b61ff', weight: 1, dashArray: '6 4', fill: false, interactive: false }).addTo(imageMap);
  $('image-empty').classList.toggle('hidden', !!imageEl);
  $('image-empty').innerHTML = state.image && !imageEl
    ? `Re-add the image <b>${escapeHtml(state.image.name)}</b> (${state.image.width}×${state.image.height}).<br>Your control points are kept.`
    : 'Load a map image, or drop one here.<br>Use the festival\'s published site map that shows the surrounding streets.';
}

const escapeHtml = (s) => String(s).replace(/[&<>"']/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]));

$('load-image').addEventListener('click', () => $('file').click());
$('file').addEventListener('change', () => { const f = $('file').files[0]; $('file').value = ''; loadImageFile(f); });
const imagePaneEl = $('image-map');
imagePaneEl.addEventListener('dragover', (e) => e.preventDefault());
imagePaneEl.addEventListener('drop', (e) => { e.preventDefault(); loadImageFile(e.dataTransfer?.files?.[0]); });

// MARK: Streets

const streets = new StreetsService({
  onChange: () => {
    renderStreetsStatus();
    groundStreets.invalidate();
    imageStreets.invalidate();
  },
});

const groundStreets = new StreetLinesLayer({
  getWays: () => streets.allWays(),
  toLatLng: (p) => [p.lat, p.lng],
});

let currentFit = null;   // the selected model's fit, or null

const imageStreets = new StreetLinesLayer({
  getWays: () => (currentFit ? streets.allWays() : []),
  toLatLng: (p) => { const q = pixel(currentFit, p.lat, p.lng); return [-q.y, q.x]; },
});

function renderStreetsStatus() {
  const s = streets.status;
  const counts = `${streets.ways.size} streets, ${streets.intersections.length} intersections`;
  const text = {
    idle: state.ui.snap ? 'Streets load when you zoom in.' : 'Streets are off.',
    loading: s.message,
    ok: `${counts} (${streets.requests} request${streets.requests === 1 ? '' : 's'}).`,
    tooLarge: `${s.message} ${streets.ways.size ? counts + '.' : ''}`,
    error: s.message,
  }[s.state];
  $('streets-status').textContent = streetsZoomedOut && s.state !== 'loading' ? `Zoom in to level ${MIN_STREET_ZOOM} or closer to load more streets. ${streets.ways.size ? counts + ' loaded.' : ''}` : text;
  $('streets-status').classList.toggle('err', s.state === 'error');
  $('streets-retry').classList.toggle('hidden', s.state !== 'error');
}

/** Below this zoom the view covers whole neighbourhoods: thousands of paths and a slow request. */
const MIN_STREET_ZOOM = 15;
let streetsZoomedOut = false;

function wantGroundStreets() {
  streetsZoomedOut = state.ui.snap && groundMap.getZoom() < MIN_STREET_ZOOM;
  streets.want('view', state.ui.snap && !streetsZoomedOut ? bboxOf(groundMap.getBounds()) : null);
  renderStreetsStatus();
}
const bboxOf = (b) => ({ south: b.getSouth(), west: b.getWest(), north: b.getNorth(), east: b.getEast() });
groundMap.on('moveend', wantGroundStreets);

function applyStreetToggles() {
  if (state.ui.snap) { if (!groundMap.hasLayer(groundStreets)) groundStreets.addTo(groundMap); wantGroundStreets(); }
  else { groundStreets.remove(); streets.want('view', null); }
  renderStreetsStatus();
}

// MARK: Ground source (the only place a control point's lat/lng comes from)

let altDown = false;
window.addEventListener('keydown', (e) => { if (e.key === 'Alt') { altDown = true; hideSnapHint(); } });
window.addEventListener('keyup', (e) => { if (e.key === 'Alt') altDown = false; });
window.addEventListener('blur', () => { altDown = false; });

function snapCandidate(latlng, alt) {
  if (alt || !state.ui.snap || streets.intersections.length === 0) return null;
  const click = groundMap.latLngToContainerPoint(latlng);
  return nearestIntersection(streets.intersections, click, (lat, lng) => groundMap.latLngToContainerPoint([lat, lng]), SNAP_RADIUS_PX);
}

/**
 * The ground position for a control point: today a click or drag on the ground map, snapped to a real intersection when
 * snapping is on and Alt isn't held. Everything that sets a point's lat/lng goes through here, and it returns
 * { lat, lng, snapped, note }, so a later "place by reference image" source only has to return the same shape.
 */
function groundPosition({ latlng, alt = false }) {
  const hit = snapCandidate(latlng, alt);
  if (hit) return { lat: hit.lat, lng: hit.lng, snapped: true, note: intersectionLabel(hit) };
  return { lat: round8(latlng.lat), lng: round8(latlng.lng), snapped: false, note: '' };
}

let snapHint = null;
function showSnapHint(latlng, alt) {
  const hit = snapCandidate(latlng, alt);
  if (!hit) { hideSnapHint(); return; }
  const icon = L.divIcon({ className: 'snap-hint', html: '<div><em>⊕ snapped</em></div>', iconSize: [20, 20], iconAnchor: [10, 10] });
  if (!snapHint) snapHint = L.marker([hit.lat, hit.lng], { icon, interactive: false, keyboard: false, zIndexOffset: 2000 }).addTo(groundMap);
  else snapHint.setLatLng([hit.lat, hit.lng]);
}
function hideSnapHint() { snapHint?.remove(); snapHint = null; }

// MARK: Fits

let analysis = {};   // model -> { fit } | { error }

const imageSize = () => (state.image ? { width: state.image.width, height: state.image.height } : { width: 1, height: 1 });

function recompute() {
  const pts = state.points.map(({ id, px, py, lat, lng }) => ({ id, px, py, lat, lng }));
  analysis = {};
  for (const m of MODELS) {
    try { analysis[m] = { fit: fit(pts, m, imageSize()) }; }
    catch (e) { if (e instanceof GeoreferenceError) analysis[m] = { error: e }; else throw e; }
  }
  currentFit = analysis[state.model]?.fit ?? null;
  renderModels();
  renderBanner();
  updateTableValues();
  updateOverlay();
  updateStreetCheck();
  emit('fit');
}

let recomputeTimer = null;
/** Coalesces the many events of a drag into one fit. */
function scheduleRecompute() {
  if (recomputeTimer) return;
  recomputeTimer = setTimeout(() => { recomputeTimer = null; recompute(); }, 30);
}

function recommendedModel() {
  const rms = MODELS.map((m) => analysis[m]?.fit?.leaveOneOutRmsMeters ?? null);
  const known = rms.filter((v) => v !== null);
  if (known.length === 0) return null;
  const best = Math.min(...known);
  return MODELS[rms.findIndex((v) => v !== null && v <= best + RECOMMEND_SLACK_M)];
}

function renderModels() {
  const rec = recommendedModel();
  const host = $('models');
  if (!host.children.length) {
    for (const m of MODELS) {
      host.insertAdjacentHTML('beforeend',
        `<label class="model" data-model="${m}"><input type="radio" name="model" value="${m}">` +
        `<b>${MODEL_NAMES[m]}</b><span class="rms">–</span><span class="sub"></span><span class="badge">recommended</span></label>`);
    }
    host.addEventListener('change', (e) => { state.model = e.target.value; commit(); });
  }
  for (const label of host.children) {
    const m = label.dataset.model, a = analysis[m];
    label.classList.toggle('sel', m === state.model);
    label.classList.toggle('rec', m === rec);
    label.querySelector('input').checked = m === state.model;
    const rms = a?.fit?.leaveOneOutRmsMeters;
    label.querySelector('.rms').textContent = rms == null ? '–' : `${fmtM(rms)} m`;
    label.querySelector('.sub').textContent =
      a?.error?.kind === 'folded' ? 'folds over itself'
      : a?.error?.kind === 'mirrored' ? 'mirrored'
      : a?.error?.kind === 'degenerate' ? 'points in a line'
      : a?.error?.kind === 'notEnoughPoints' ? `needs ${MIN_POINTS[m]}+ points`
      : rms == null ? 'needs one more point' : `${MIN_POINTS[m]}+ points`;
  }
}

function renderBanner() {
  const e = analysis[state.model]?.error;
  const el = $('banner');
  el.className = '';
  if (!e) {
    // plan.md 3b: a rigid model that misses by more than 8 m with enough points to judge is the cue for piecewise.
    const rms = analysis[state.model]?.fit?.leaveOneOutRmsMeters;
    if (state.model !== 'piecewise' && rms != null && rms > 8 && state.points.length >= MIN_POINTS.piecewise) {
      el.className = 'info';
      el.textContent = `${MODEL_NAMES[state.model]} is off by ${fmtM(rms)} m leave-one-out. Add points where the error is high, or switch to piecewise.`;
    } else {
      el.classList.add('hidden');
    }
    return;
  }
  if (e.kind === 'folded') {
    el.className = 'error';
    el.textContent = `Fold error: the image folds over itself near ${e.ids.join(', ')}. Two points may be swapped or badly placed.`;
  } else if (e.kind === 'mirrored') {
    el.className = 'error';
    el.textContent = 'The fit is mirrored, so the points disagree about left/right or up/down. Two points are probably swapped.';
  } else if (e.kind === 'degenerate') {
    el.className = 'error';
    el.textContent = 'These points are in a line, or two share a spot. Spread them out.';
  } else {
    el.className = 'info';
    el.textContent = `${MODEL_NAMES[state.model]} needs ${e.needed} points; you have ${e.got}.`;
  }
}

// MARK: Ground preview (MeshImageLayer) and street check

let flickerTimer = null;

function updateOverlay() {
  if (!mesh) { $('overlay-info').textContent = ''; return; }
  mesh.setFit(currentFit);
  mesh.setOpacity(state.ui.opacity);
  const show = !!currentFit && state.ui.showOverlay;
  if (show && !groundMap.hasLayer(mesh)) mesh.addTo(groundMap);
  if (!show && groundMap.hasLayer(mesh)) mesh.remove();
  $('overlay-info').textContent = !currentFit ? ''
    : currentFit.triangles.length ? `(${MODEL_NAMES[state.model]}, ${currentFit.triangles.length} triangles)` : `(${MODEL_NAMES[state.model]})`;
}

function updateStreetCheck() {
  const on = state.ui.streetCheck && currentFit && state.image;
  if (!on) {
    imageStreets.remove();
    streets.want('footprint', null);
    return;
  }
  const b = imageBounds();
  imageStreets.setClipBounds([[b.getSouth(), b.getWest()], [b.getNorth(), b.getEast()]]);
  if (!imageMap.hasLayer(imageStreets)) imageStreets.addTo(imageMap);
  imageStreets.invalidate();
  streets.want('footprint', boundsOf(corners(currentFit, state.image.width, state.image.height)));
}

// MARK: Control points: markers

const markers = new Map();   // id -> { img, grd, sig }
let selectedId = null;
let adding = false;        // true only in the 'add-cp' mode
/** One interaction mode at a time: null | 'add-cp' | 'crop-kind' | 'legend' | 'add-poi' | 'poi-icon'. Toggles when repeated. */
let mode = null;
function setMode(next) {
  const target = next === mode ? null : next;
  mode = target;
  adding = mode === 'add-cp';
  if (!adding) setPending(null);
  renderAddMode();
  emit('mode', mode);
}
let pending = null;          // { px, py }: image clicked, waiting for the ground click
let pendingMarker = null;

function dotIcon(p, ground, selected) {
  const label = safeId(p.id).replace(/^cp/, '');
  const snapped = ground && p.snapped ? '<em>⊕ snapped</em>' : '';
  return L.divIcon({ className: 'cp-icon', iconSize: [22, 22], iconAnchor: [11, 11],
    html: `<div class="cp-dot ${ground ? 'ground' : ''} ${selected ? 'sel' : ''}">${label}${snapped}</div>` });
}

function syncMarkers() {
  for (const [id, m] of markers) {
    if (!state.points.some((p) => p.id === id)) { m.img.remove(); m.grd.remove(); markers.delete(id); }
  }
  for (const p of state.points) {
    let m = markers.get(p.id);
    if (!m) {
      m = { img: L.marker(toLatLng(p.px, p.py), { draggable: true, icon: dotIcon(p, false, false) }).addTo(imageMap),
            grd: L.marker([p.lat, p.lng], { draggable: true, icon: dotIcon(p, true, false) }).addTo(groundMap), sig: '' };
      markers.set(p.id, m);
      wireMarker(p.id, m);
    }
    const sig = `${p.id}|${p.snapped}|${p.id === selectedId}`;
    if (sig !== m.sig) {
      m.img.setIcon(dotIcon(p, false, p.id === selectedId));
      m.grd.setIcon(dotIcon(p, true, p.id === selectedId));
      m.sig = sig;
    }
    m.img.setLatLng(toLatLng(p.px, p.py));
    m.grd.setLatLng([p.lat, p.lng]);
  }
}

function wireMarker(id, m) {
  const point = () => state.points.find((p) => p.id === id);
  m.img.on('click', () => select(id));
  m.grd.on('click', () => select(id));
  m.img.on('drag', () => { const p = point(); if (!p) return; const q = toPx(m.img.getLatLng()); p.px = q.x; p.py = q.y; scheduleRecompute(); });
  m.img.on('dragend', () => { const p = point(); if (!p) return; p.px = round1(p.px); p.py = round1(p.py); commit(); });
  m.grd.on('drag', () => {
    const p = point(); if (!p) return;
    const ll = m.grd.getLatLng(); p.lat = ll.lat; p.lng = ll.lng; p.snapped = false;
    showSnapHint(ll, altDown);
    scheduleRecompute();
  });
  m.grd.on('dragend', () => {
    const p = point(); if (!p) return;
    hideSnapHint();
    const g = groundPosition({ latlng: m.grd.getLatLng(), alt: altDown });
    p.lat = g.lat; p.lng = g.lng; p.snapped = g.snapped;
    if (g.snapped && !p.note) p.note = g.note;
    commit();
  });
}

function select(id) {
  selectedId = id;
  syncMarkers();
  for (const tr of $('points-body').children) tr.classList.toggle('sel', tr.dataset.id === id);
}

function flyToPoint(p) {
  imageMap.setView(toLatLng(p.px, p.py), Math.max(imageMap.getZoom(), 0), { animate: false });
  groundMap.setView([p.lat, p.lng], Math.max(groundMap.getZoom(), 18), { animate: false });
  select(p.id);
}

function addPoint({ px, py, lat, lng, snapped = false, note = '' }) {
  let id;
  do { id = `cp${state.nextId++}`; } while (state.points.some((p) => p.id === id));
  const p = { id, px: round1(px), py: round1(py), lat, lng, note, snapped };
  state.points.push(p);
  selectedId = id;
  commit();
  return p;
}

function deletePoint(id) {
  state.points = state.points.filter((p) => p.id !== id);
  if (selectedId === id) selectedId = null;
  commit();
}

// MARK: Adding points (click the image, then the ground)

function setAddStatus(text, bad = false) {
  $('add-status').textContent = text;
  $('add-status').classList.toggle('err', bad);
}

function renderAddMode() {
  $('add-mode').classList.toggle('on', adding);
  $('add-mode').textContent = adding ? 'Adding… (Esc to stop)' : 'Add point';
  if (!adding) { if (!$('add-status').classList.contains('err')) setAddStatus(''); return; }
  setAddStatus(pending ? '2. Click the same spot on the ground map.' : '1. Click the intersection on the image.');
}

function setPending(p) {
  pending = p;
  pendingMarker?.remove();
  pendingMarker = null;
  if (p) {
    pendingMarker = L.marker(toLatLng(p.px, p.py), {
      icon: L.divIcon({ className: 'cp-icon', iconSize: [22, 22], iconAnchor: [11, 11], html: '<div class="cp-dot pending">+</div>' }),
      interactive: false,
    }).addTo(imageMap);
  }
  if (!p) hideSnapHint();
  renderAddMode();
}

$('add-mode').addEventListener('click', () => {
  if (mode !== 'add-cp' && !state.image) { setAddStatus('Load a map image first.', true); return; }
  setAddStatus('');
  setMode('add-cp');
});

window.addEventListener('keydown', (e) => {
  if (e.key !== 'Escape') return;
  if (pending) setPending(null);
  else if (mode) setMode(mode);   // toggling the current mode switches it off
});

imageMap.on('click', (e) => {
  if (!adding || !state.image) return;
  const q = toPx(e.latlng);
  if (q.x < 0 || q.y < 0 || q.x > state.image.width || q.y > state.image.height) { setAddStatus('Click inside the image.', true); return; }
  setAddStatus('');
  setPending({ px: round1(q.x), py: round1(q.y) });
});

groundMap.on('click', (e) => {
  if (!adding) return;
  if (!pending) { setAddStatus('Click the image first, then the ground.', true); return; }
  const g = groundPosition({ latlng: e.latlng, alt: e.originalEvent?.altKey ?? false });
  addPoint({ ...pending, lat: g.lat, lng: g.lng, snapped: g.snapped, note: g.note });
  setPending(null);
  setAddStatus('');
});

groundMap.on('mousemove', (e) => {
  if (adding && pending) showSnapHint(e.latlng, e.originalEvent?.altKey ?? false);
});
groundMap.on('mouseout', hideSnapHint);

// MARK: Control points: table

function renderTable() {
  const body = $('points-body');
  body.replaceChildren();
  for (const p of state.points) {
    const tr = document.createElement('tr');
    tr.className = 'cp-row';
    tr.dataset.id = p.id;
    tr.title = `px ${p.px}, ${p.py}  ·  ${p.lat.toFixed(6)}, ${p.lng.toFixed(6)}`;
    const idCell = document.createElement('td'); idCell.textContent = p.id;
    const noteCell = document.createElement('td');
    const note = document.createElement('input'); note.type = 'text'; note.value = p.note; note.placeholder = 'e.g. Main St × 1st Ave';
    note.addEventListener('click', (e) => e.stopPropagation());
    note.addEventListener('input', () => { p.note = note.value; scheduleSave(); });
    noteCell.append(note);
    const loo = document.createElement('td'); loo.className = 'loo';
    const snap = document.createElement('td'); snap.textContent = p.snapped ? '⊕' : ''; snap.title = p.snapped ? 'Snapped to an OpenStreetMap intersection' : 'Placed freely';
    const del = document.createElement('td');
    const x = document.createElement('button'); x.className = 'small'; x.textContent = '×'; x.title = `Delete ${p.id}`;
    x.addEventListener('click', (e) => { e.stopPropagation(); deletePoint(p.id); });
    del.append(x);
    tr.append(idCell, noteCell, loo, snap, del);
    tr.addEventListener('click', () => flyToPoint(p));
    tr.classList.toggle('sel', p.id === selectedId);
    body.append(tr);
  }
  $('points-empty').classList.toggle('hidden', state.points.length > 0);
}

/** Leave-one-out values change on every drag, so they are updated in place and the note fields keep focus. */
function updateTableValues() {
  const loo = analysis[state.model]?.fit?.leaveOneOutMeters ?? {};
  for (const tr of $('points-body').children) {
    const cell = tr.querySelector('.loo');
    const v = loo[tr.dataset.id];
    cell.textContent = v == null ? '–' : fmtM(v);
    cell.classList.toggle('amber', v != null && v > AMBER_M && v <= RED_M);
    cell.classList.toggle('red', v != null && v > RED_M);
  }
}

// MARK: Meta tab

function renderMeta() {
  const m = state.meta;
  // Only assign when different, so a half-typed date or a caret position isn't disturbed.
  const setVal = (id, v) => { if ($(id).value !== v) $(id).value = v; };
  setVal('meta-name', m.name);
  setVal('meta-id', m.id);
  $('meta-id-auto').classList.toggle('on', m.idAuto);
  $('meta-id-msg').textContent = m.id && !/^[A-Za-z0-9_-]{1,40}$/.test(m.id) ? 'Use letters, digits, - and _ only (up to 40).' : '';
  setVal('meta-tz', m.timeZone);
  setVal('meta-start', m.start);
  setVal('meta-end', m.end);
  $('meta-version').textContent = m.version;
  const s = zonedToMs(m.start, m.timeZone), e = zonedToMs(m.end, m.timeZone);
  $('meta-times').textContent = s != null && e != null
    ? (e > s ? `startsAt ${s} · endsAt ${e} (ms since epoch)` : 'The end must be after the start.')
    : 'Pick a start and an end.';
  $('meta-times').classList.toggle('err', s != null && e != null && e <= s);
  const im = state.image;
  $('meta-image').textContent = im
    ? `${im.name}: ${im.width}×${im.height} px${imageEl ? '' : ' (not loaded: re-add it)'}${Math.max(im.width, im.height) > 4096 ? '. Longer than 4096 px, so export will downsample it.' : ''}`
    : 'No image loaded.';
  $('image-info').textContent = im ? `${im.name} · ${im.width}×${im.height}` : '';
}

for (const tz of TIME_ZONES) $('meta-tz').add(new Option(tz, tz));
$('meta-name').addEventListener('input', () => {
  state.meta.name = $('meta-name').value;
  if (state.meta.idAuto) state.meta.id = slugify(state.meta.name);
  renderMeta(); scheduleSave();
});
$('meta-id').addEventListener('input', () => { state.meta.id = $('meta-id').value; state.meta.idAuto = false; renderMeta(); scheduleSave(); });
$('meta-id-auto').addEventListener('click', () => { state.meta.idAuto = true; state.meta.id = slugify(state.meta.name); renderMeta(); scheduleSave(); });
$('meta-tz').addEventListener('change', () => { state.meta.timeZone = $('meta-tz').value; renderMeta(); scheduleSave(); });
$('meta-start').addEventListener('input', () => { state.meta.start = $('meta-start').value; renderMeta(); scheduleSave(); });
$('meta-end').addEventListener('input', () => { state.meta.end = $('meta-end').value; renderMeta(); scheduleSave(); });

// MARK: Side panel controls

for (const tab of document.querySelectorAll('.tabs button')) {
  tab.addEventListener('click', () => {
    for (const t of document.querySelectorAll('.tabs button')) t.classList.toggle('on', t === tab);
    for (const p of document.querySelectorAll('.tab')) p.classList.toggle('on', p.id === `tab-${tab.dataset.tab}`);
  });
}

$('streets-retry').addEventListener('click', () => streets.retry());
$('snap-on').addEventListener('change', () => { state.ui.snap = $('snap-on').checked; applyStreetToggles(); scheduleSave(); });
$('show-overlay').addEventListener('change', () => { state.ui.showOverlay = $('show-overlay').checked; updateOverlay(); scheduleSave(); });
$('opacity').addEventListener('input', () => { state.ui.opacity = +$('opacity').value; mesh?.setOpacity(state.ui.opacity); scheduleSave(); });
$('street-check').addEventListener('change', () => { state.ui.streetCheck = $('street-check').checked; updateStreetCheck(); scheduleSave(); });

$('flicker').addEventListener('click', () => {
  if (flickerTimer) { clearInterval(flickerTimer); flickerTimer = null; mesh?.setVisible(true); $('flicker').classList.remove('on'); return; }
  $('flicker').classList.add('on');
  let visible = true;
  flickerTimer = setInterval(() => { visible = !visible; mesh?.setVisible(visible); }, 500);
});

$('zoom-overlay').addEventListener('click', () => {
  if (!currentFit || !state.image) return;
  const c = corners(currentFit, state.image.width, state.image.height);
  groundMap.fitBounds(L.latLngBounds(c.map((p) => [p.lat, p.lng])), { animate: false, maxZoom: 19 });
});

$('search').addEventListener('submit', (e) => {
  e.preventDefault();
  const msg = $('search-msg');
  const ll = parseLatLng($('search-input').value);
  if (!ll) { msg.textContent = 'Enter coordinates as lat, lng (addresses are not looked up).'; msg.classList.remove('hidden'); return; }
  msg.classList.add('hidden');
  groundMap.setView([ll.lat, ll.lng], Math.max(groundMap.getZoom(), 17), { animate: false });
});

$('new-session').addEventListener('click', () => {
  if (!confirm('Forget this festival, its control points and the image?')) return;
  resetSession();
});

function resetSession() {
  state = blankState();
  persistedImage = null;
  imageEl = null; imageBlob = null; detectEl = null;
  assets.kindIcons.clear(); assets.poiIcons.clear();
  imageOverlay?.remove(); imageOverlay = null;
  mesh?.remove(); mesh = null;
  selectedId = null;
  mode = null; adding = false;
  setPending(null);
  try { localStorage.removeItem(STORAGE_KEY); } catch { /* ignore */ }
  drawImageFrame();
  renderAll();
  recompute();
  emit('structure');
  setSaveStatus('');
}

// MARK: Wiring

/** Something structural changed (points added, removed, moved at the end of a drag, model switched). */
function commit() {
  syncMarkers();
  renderTable();
  recompute();
  scheduleSave();
  emit('points');
}

function renderAll() {
  renderMeta();
  $('snap-on').checked = state.ui.snap;
  $('show-overlay').checked = state.ui.showOverlay;
  $('opacity').value = state.ui.opacity;
  $('street-check').checked = state.ui.streetCheck;
  renderAddMode();
  syncMarkers();
  renderTable();
}

async function restoreImage() {
  if (!state.image || !persistedImage) return;
  const img = new Image();
  img.src = persistedImage;
  try { await img.decode(); } catch { return; }
  if (img.naturalWidth !== state.image.width || img.naturalHeight !== state.image.height) return;
  useImage(img, persistedImage);
  imageBlob = await (await fetch(persistedImage)).blob().catch(() => null);
}

// MARK: Detection image (optional, same size as the map; icons are detected and cropped from it)

async function loadDetectImage(file) {
  if (!state.image) throw new Error('Load the map image first.');
  if (!file || !/^image\//.test(file.type)) throw new Error('That is not an image file.');
  const url = URL.createObjectURL(file);
  const img = new Image();
  img.src = url;
  try { await img.decode(); } catch { URL.revokeObjectURL(url); throw new Error('Could not read that image.'); }
  if (img.naturalWidth !== state.image.width || img.naturalHeight !== state.image.height) {
    URL.revokeObjectURL(url);
    throw new Error(`The detection image is ${img.naturalWidth}×${img.naturalHeight} but the map is ${state.image.width}×${state.image.height}. They must match.`);
  }
  detectEl = img;
  state.detectImage = { name: file.name, width: img.naturalWidth, height: img.naturalHeight };
  emit('detectImage');
}

function clearDetectImage() { detectEl = null; state.detectImage = null; emit('detectImage'); }

// MARK: Opening a bundle (the parsed result comes from export.js)

/** Replaces the whole session with an opened bundle: `partial` is `stateFromManifest`'s result, `blob` the map image file. */
async function openLoaded(partial, blob, { kindIcons = new Map(), poiIcons = new Map() } = {}) {
  resetSession();
  state = sanitize(partial);
  state.image = partial.image;
  for (const [k, v] of kindIcons) assets.kindIcons.set(k, v);
  for (const [k, v] of poiIcons) assets.poiIcons.set(k, v);
  await loadImageFile(new File([blob], partial.image.name, { type: blob.type || 'image/png' }));
  renderAll();
  recompute();
  if (state.points.length > 0) groundMap.fitBounds(L.latLngBounds(state.points.map((p) => [p.lat, p.lng])), { animate: false, maxZoom: 18, padding: [40, 40] });
  emit('structure');
  scheduleSave();
}

// MARK: Context for the tab modules

function selectTab(name) { document.querySelector(`.tabs button[data-tab="${name}"]`)?.click(); }

const ctx = {
  L, $, escapeHtml, imageMap, groundMap, toPx, toLatLng, on, emit, setMode, scheduleSave, commit, assets,
  get state() { return state; },
  get mode() { return mode; },
  getImage: () => (imageEl && state.image ? { el: imageEl, blob: imageBlob, name: state.image.name } : null),
  getDetectSource: () => detectEl ?? imageEl,
  getFit: () => currentFit,
  selectTab, loadDetectImage, clearDetectImage, openLoaded, flyToPoint, renderMeta,
};
const kindsTab = initKinds(ctx);
const poisTab = initPois(ctx);
ctx.poisTab = poisTab;
const lineupTab = initLineup(ctx);
const exportTab = initExport(ctx);

async function start() {
  renderAll();
  await restoreImage();
  drawImageFrame();
  renderMeta();
  if (state.image) imageMap.fitBounds(imageBounds(), { animate: false });
  if (state.points.length > 0) {
    groundMap.fitBounds(L.latLngBounds(state.points.map((p) => [p.lat, p.lng])), { animate: false, maxZoom: 18, padding: [40, 40] });
  }
  applyStreetToggles();
  recompute();
  emit('structure');
}

await start();
// Fresh sessions have nothing to say yet; a restored one shows what came back.
if (state.points.length > 0 || state.image) setSaveStatus('Restored from the last session');

// Handy from the console and for automated checks; not used by the UI itself.
globalThis.festyStudio = {
  get state() { return state; },
  get analysis() { return analysis; },
  get mesh() { return mesh; },
  ctx, kindsTab, poisTab, lineupTab, exportTab, streets, imageMap, groundMap, groundPosition, addPoint, deletePoint, loadImageFile, recompute, resetSession, save,
  get markers() { return markers; },
};
