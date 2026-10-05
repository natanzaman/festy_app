// Kinds tab: the legend icons. A kind is a crop rectangle on the festival image plus its name, SF Symbol fallback, tint,
// priority and arrival radius. The pure helpers come first (tested in studio.test.mjs); initKinds wires the DOM.

import { slugify } from './meta.js';
import { MIN_ICON_SIZE } from './bundle.js';

export const PRIORITIES = ['required', 'high', 'low'];
export const SYMBOL_SUGGESTIONS = [
  'music.mic', 'music.note', 'drop.fill', 'fork.knife', 'cup.and.saucer.fill', 'cross.case.fill', 'door.left.hand.open',
  'figure.dress.line.vertical.figure', 'shower.fill', 'snowflake', 'bolt.fill', 'battery.100.bolt', 'info.circle.fill',
  'cart.fill', 'sun.max.fill', 'phone.fill', 'parkingsign', 'tent.fill', 'bus.fill', 'bicycle', 'accessibility', 'mappin',
];

// MARK: Pure helpers

/** Two corner points (image pixels) -> an integer { x, y, w, h } clamped to the image. */
export function normalizeRect(a, b, image) {
  const clamp = (v, hi) => Math.min(Math.max(v, 0), hi);
  const x0 = clamp(Math.min(a.x, b.x), image.width), x1 = clamp(Math.max(a.x, b.x), image.width);
  const y0 = clamp(Math.min(a.y, b.y), image.height), y1 = clamp(Math.max(a.y, b.y), image.height);
  const x = Math.floor(x0), y = Math.floor(y0);
  return { x, y, w: Math.ceil(x1) - x, h: Math.ceil(y1) - y };
}

/** "Water" -> "water", then "water-2", "water-3" when taken. `selfId` is the kind being renamed (it may keep its own id). */
export function uniqueKindId(name, kinds, selfId = null) {
  const base = slugify(name).slice(0, 35) || 'kind';
  const taken = new Set(kinds.filter((k) => k.id !== selfId).map((k) => k.id));
  if (!taken.has(base)) return base;
  for (let n = 2; ; n++) {
    const id = `${base.slice(0, 35 - String(n).length - 1)}-${n}`;
    if (!taken.has(id)) return id;
  }
}

/**
 * The icon's own colour as "#RRGGBB": the most common colour in the middle of an RGBA crop, ignoring near-white and
 * near-black pixels (so a white glyph on a coloured disc, or a white outline, doesn't win). Colours are grouped in
 * 16 levels per channel and the winning group is averaged.
 */
export function dominantTint(img) {
  const cx = img.width / 2, cy = img.height / 2, r = Math.min(img.width, img.height) * 0.4;
  const buckets = new Map();
  for (let y = 0; y < img.height; y++) {
    for (let x = 0; x < img.width; x++) {
      if (Math.hypot(x + 0.5 - cx, y + 0.5 - cy) > r) continue;
      const i = (y * img.width + x) * 4;
      const [R, G, B, A] = [img.data[i], img.data[i + 1], img.data[i + 2], img.data[i + 3]];
      if (A < 128 || (R > 225 && G > 225 && B > 225) || (R < 30 && G < 30 && B < 30)) continue;
      const key = (R >> 4) << 8 | (G >> 4) << 4 | (B >> 4);
      const b = buckets.get(key) ?? { n: 0, r: 0, g: 0, b: 0 };
      b.n++; b.r += R; b.g += G; b.b += B;
      buckets.set(key, b);
    }
  }
  let best = null;
  for (const b of buckets.values()) if (!best || b.n > best.n) best = b;
  if (!best) return '#7B61FF';
  return `#${[best.r, best.g, best.b].map((v) => Math.round(v / best.n).toString(16).padStart(2, '0')).join('').toUpperCase()}`;
}

/** Upscale factor that brings an icon's long side to at least MIN_ICON_SIZE. */
export const iconScale = (w, h) => Math.max(1, MIN_ICON_SIZE / Math.max(w, h));

export function newKind(name, crop, kinds, tint) {
  return { id: uniqueKindId(name, kinds), name, idAuto: true, symbol: '', tint, priority: 'low', arrivalRadius: 25, crop, hasIcon: false };
}

// MARK: Canvas helpers (browser only)

/** The crop of `source` (image or canvas) as a canvas, upscaled with smoothing to at least MIN_ICON_SIZE. */
export function cropToCanvas(source, rect, { minSize = true } = {}) {
  const s = minSize ? iconScale(rect.w, rect.h) : 1;
  const c = document.createElement('canvas');
  c.width = Math.round(rect.w * s); c.height = Math.round(rect.h * s);
  const g = c.getContext('2d');
  g.imageSmoothingEnabled = true; g.imageSmoothingQuality = 'high';
  g.drawImage(source, rect.x, rect.y, rect.w, rect.h, 0, 0, c.width, c.height);
  return c;
}

export const canvasToBlob = (canvas, type = 'image/png', quality) =>
  new Promise((resolve, reject) => canvas.toBlob((b) => (b ? resolve(b) : reject(new Error('Could not encode the image'))), type, quality));

/** The RGBA pixels of a rectangle of the image, for detection and tint sampling. */
export function imageDataOf(source, rect) {
  const c = cropToCanvas(source, rect, { minSize: false });
  return c.getContext('2d', { willReadFrequently: true }).getImageData(0, 0, c.width, c.height);
}

/**
 * Drag a rectangle on the image pane. Calls onDone(rect) with image pixels, or onCancel(). Returns a cancel function.
 * Panning is switched off while it is active.
 */
export function startRectDraw(ctx, { style, onDone, onCancel = () => {} }) {
  const { L, imageMap } = ctx;
  let start = null, last = null, box = null, active = true;
  imageMap.dragging.disable();
  imageMap.getContainer().style.cursor = 'crosshair';
  const finish = () => {
    if (!active) return;
    active = false;
    box?.remove(); box = null;
    imageMap.off('mousedown', down); imageMap.off('mousemove', move); imageMap.off('mouseup', up);
    document.removeEventListener('mouseup', outside);
    imageMap.dragging.enable();
    imageMap.getContainer().style.cursor = '';
  };
  // preventDefault stops the browser starting a native image drag (Leaflet only does this while map dragging is on),
  // which would swallow every mousemove and make the box impossible to drag.
  const down = (e) => {
    if (e.originalEvent.button !== 0) return;
    L.DomEvent.preventDefault(e.originalEvent);
    start = last = e.latlng; box = L.rectangle([start, start], { ...style, interactive: false }).addTo(imageMap);
  };
  const move = (e) => { last = e.latlng; box?.setBounds([start, e.latlng]); };
  const complete = (end) => {
    if (!box) return;
    const rect = normalizeRect(ctx.toPx(start), ctx.toPx(end), ctx.state.image);
    finish();
    if (rect.w >= 4 && rect.h >= 4) onDone(rect); else onCancel();
  };
  const up = (e) => complete(e.latlng);
  // Released outside the pane: finish at the last point seen inside it, rather than leaving the box stuck.
  const outside = (e) => { if (box && !imageMap.getContainer().contains(e.target)) complete(last); };
  document.addEventListener('mouseup', outside);
  imageMap.on('mousedown', down); imageMap.on('mousemove', move); imageMap.on('mouseup', up);
  return () => { const was = active; finish(); if (was) onCancel(); };
}

// MARK: Tab

export function initKinds(ctx) {
  const { L, $ } = ctx;
  let cancelDraw = null;
  let selectedKind = null;
  let cropLayer = null, legendLayer = null;

  const status = (text, bad = false) => { $('kinds-status').textContent = text; $('kinds-status').classList.toggle('err', bad); };
  const kinds = () => ctx.state.kinds;

  function stopDraw() { cancelDraw?.(); cancelDraw = null; }

  ctx.on('mode', (mode) => {
    if (mode !== 'crop-kind' && mode !== 'legend') { stopDraw(); }
    $('crop-kind').classList.toggle('on', mode === 'crop-kind');
    $('mark-legend').classList.toggle('on', mode === 'legend');
  });

  function startCrop(mode) {
    if (!ctx.state.image || !ctx.getImage()) { status('Load the map image first.', true); ctx.setMode(null); return; }
    ctx.setMode(mode);
    if (ctx.mode !== mode) { stopDraw(); status(''); return; }
    stopDraw();
    status(mode === 'crop-kind' ? 'Drag a box around one legend icon.' : 'Drag a box around the whole legend, so detection ignores it.');
    cancelDraw = startRectDraw(ctx, {
      style: { color: mode === 'crop-kind' ? '#ffd400' : '#f2a93b', weight: 2, dashArray: '5 4', fill: false },
      onDone: (rect) => { cancelDraw = null; ctx.setMode(null); status(''); mode === 'crop-kind' ? addKindFromCrop(rect) : setLegend(rect); },
      onCancel: () => { cancelDraw = null; if (ctx.mode === mode) ctx.setMode(null); status('Drag a larger box.', true); },
    });
  }

  function addKindFromCrop(rect) {
    const tint = dominantTint(imageDataOf(ctx.getDetectSource(), rect));
    const n = kinds().length + 1;
    const k = newKind(`Kind ${n}`, rect, kinds(), tint);
    kinds().push(k);
    selectedKind = k.id;
    ctx.emit('kinds'); renderList(); drawCrops(); ctx.scheduleSave();
    setTimeout(() => document.querySelector(`[data-kind="${k.id}"] .k-name`)?.select(), 0);
  }

  function setLegend(rect) {
    ctx.state.legendRect = rect;
    drawCrops(); ctx.scheduleSave(); ctx.emit('kinds');
  }

  $('crop-kind').addEventListener('click', () => startCrop('crop-kind'));
  $('mark-legend').addEventListener('click', () => startCrop('legend'));
  $('clear-legend').addEventListener('click', () => { ctx.state.legendRect = null; drawCrops(); ctx.scheduleSave(); ctx.emit('kinds'); });

  // Rectangles on the image pane: the legend area, and the selected kind's crop.
  function drawCrops() {
    cropLayer?.remove(); legendLayer?.remove(); cropLayer = legendLayer = null;
    const toBounds = (r) => [ctx.toLatLng(r.x, r.y), ctx.toLatLng(r.x + r.w, r.y + r.h)];
    const lr = ctx.state.legendRect;
    if (lr && ctx.state.image) legendLayer = L.rectangle(toBounds(lr), { color: '#f2a93b', weight: 1.5, dashArray: '6 4', fillOpacity: 0.05, interactive: false }).addTo(ctx.imageMap);
    const k = kinds().find((x) => x.id === selectedKind);
    if (k?.crop && ctx.state.image) cropLayer = L.rectangle(toBounds(k.crop), { color: '#ffd400', weight: 2, fill: false, interactive: false }).addTo(ctx.imageMap);
  }

  // MARK: List

  function iconBlobFor(k) { return ctx.assets.kindIcons.get(k.id) ?? null; }

  function previewFor(k) {
    const c = document.createElement('canvas');
    c.width = c.height = 40; c.className = 'k-icon';
    const g = c.getContext('2d');
    const img = ctx.getDetectSource();
    if (k.crop && img) {
      const s = Math.min(40 / k.crop.w, 40 / k.crop.h);
      g.imageSmoothingQuality = 'high';
      g.drawImage(img, k.crop.x, k.crop.y, k.crop.w, k.crop.h, (40 - k.crop.w * s) / 2, (40 - k.crop.h * s) / 2, k.crop.w * s, k.crop.h * s);
    } else if (iconBlobFor(k)) {
      const url = URL.createObjectURL(iconBlobFor(k)); const im = new Image();
      im.onload = () => { g.drawImage(im, 0, 0, 40, 40); URL.revokeObjectURL(url); };
      im.src = url;
    } else {
      g.fillStyle = k.tint; g.beginPath(); g.arc(20, 20, 14, 0, Math.PI * 2); g.fill();
    }
    return c;
  }

  function renameKind(k, newId) {
    if (newId === k.id) return;
    for (const p of ctx.state.pois) if (p.kind === k.id) p.kind = newId;
    if (ctx.assets.kindIcons.has(k.id)) { ctx.assets.kindIcons.set(newId, ctx.assets.kindIcons.get(k.id)); ctx.assets.kindIcons.delete(k.id); }
    if (selectedKind === k.id) selectedKind = newId;
    k.id = newId;
  }

  function renderList() {
    const host = $('kinds-list');
    host.replaceChildren();
    $('kinds-empty').classList.toggle('hidden', kinds().length > 0);
    for (const k of kinds()) {
      const count = ctx.state.pois.filter((p) => p.kind === k.id).length;
      const card = document.createElement('div');
      card.className = 'kind-card'; card.dataset.kind = k.id;
      card.classList.toggle('sel', k.id === selectedKind);
      card.innerHTML = `
        <div class="k-head"><span class="k-prev"></span><input type="text" class="k-name" aria-label="Kind name">
          <button class="small k-del" title="Delete this kind" type="button">×</button></div>
        <div class="k-grid">
          <label>Id <input type="text" class="k-id" spellcheck="false"></label>
          <label>SF Symbol <input type="text" class="k-symbol" list="sf-symbols" spellcheck="false"></label>
          <label>Tint <input type="color" class="k-tint"></label>
          <label>Priority <select class="k-priority">${PRIORITIES.map((p) => `<option>${p}</option>`).join('')}</select></label>
          <label>Arrival radius (m) <input type="number" class="k-radius" min="1" max="500" step="1"></label>
          <span class="dim k-count"></span>
        </div>
        <div class="k-msg err"></div>`;
      card.querySelector('.k-prev').append(previewFor(k));
      const q = (s) => card.querySelector(s);
      q('.k-name').value = k.name; q('.k-id').value = k.id; q('.k-symbol').value = k.symbol;
      q('.k-tint').value = /^#[0-9A-Fa-f]{6}$/.test(k.tint) ? k.tint.toLowerCase() : '#7b61ff';
      q('.k-priority').value = k.priority; q('.k-radius').value = k.arrivalRadius;
      q('.k-count').textContent = `${count} POI${count === 1 ? '' : 's'}${k.crop ? '' : k.hasIcon || iconBlobFor(k) ? ' · icon from bundle' : ' · no icon'}`;
      card.addEventListener('click', () => { if (selectedKind !== k.id) { selectedKind = k.id; for (const c of host.children) c.classList.toggle('sel', c === card); drawCrops(); ctx.emit('kinds'); } });
      q('.k-name').addEventListener('input', () => {
        k.name = q('.k-name').value;
        if (k.idAuto && k.name.trim()) { renameKind(k, uniqueKindId(k.name, kinds(), k.id)); q('.k-id').value = k.id; card.dataset.kind = k.id; }
        ctx.emit('kinds'); ctx.scheduleSave();
      });
      q('.k-id').addEventListener('input', () => {
        const v = q('.k-id').value;
        const ok = /^[A-Za-z0-9_-]{1,35}$/.test(v) && !kinds().some((o) => o !== k && o.id === v);
        q('.k-msg').textContent = ok ? '' : /^[A-Za-z0-9_-]{1,35}$/.test(v) ? 'Another kind has this id.' : 'Letters, digits, - and _ only (up to 35).';
        if (!ok) return;
        k.idAuto = false; renameKind(k, v); card.dataset.kind = v; ctx.emit('kinds'); ctx.scheduleSave();
      });
      q('.k-symbol').addEventListener('input', () => { k.symbol = q('.k-symbol').value.trim(); ctx.scheduleSave(); });
      q('.k-tint').addEventListener('input', () => { k.tint = q('.k-tint').value.toUpperCase(); ctx.emit('kinds'); ctx.scheduleSave(); });
      q('.k-priority').addEventListener('change', () => { k.priority = q('.k-priority').value; ctx.scheduleSave(); });
      q('.k-radius').addEventListener('input', () => { const v = Number(q('.k-radius').value); if (v > 0) { k.arrivalRadius = v; ctx.scheduleSave(); } });
      q('.k-del').addEventListener('click', (e) => {
        e.stopPropagation();
        if (count > 0 && !confirm(`Delete "${k.name}" and its ${count} POI${count === 1 ? '' : 's'}?`)) return;
        ctx.state.pois = ctx.state.pois.filter((p) => p.kind !== k.id);
        ctx.state.kinds = kinds().filter((o) => o !== k);
        ctx.assets.kindIcons.delete(k.id);
        if (selectedKind === k.id) selectedKind = null;
        ctx.emit('kinds'); ctx.emit('pois'); renderList(); drawCrops(); ctx.scheduleSave();
      });
      host.append(card);
    }
  }

  const list = $('sf-symbols');
  for (const s of SYMBOL_SUGGESTIONS) list.append(new Option(s));

  ctx.on('structure', () => { renderList(); drawCrops(); });
  ctx.on('image', () => { renderList(); drawCrops(); });
  return { renderList, drawCrops, select(id) { selectedKind = id; renderList(); drawCrops(); }, get selected() { return selectedKind; } };
}
