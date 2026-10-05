// POIs tab: places on the festival image. They come from icon detection (candidates the user accepts) or are added by hand.
// A POI has a pixel position; optionally a surveyed lat/lng (right-click its ground marker and drag it to the true spot).

import { coordinate } from './georef.js';
import { slugify } from './meta.js';
import {
  DEFAULT_THRESHOLD, MIN_DIST_FACTOR, loadOpenCV, detectRGBA, filterCandidates, nextPoiNumber, poiIdFor,
} from './detect.js';
import { imageDataOf, startRectDraw } from './kinds.js';

const round1 = (v) => Math.round(v * 10) / 10;

/** A unique POI id for a hand-added spot: its name as a slug, or "<kind>-<n>" when unnamed. */
export function manualPoiId(name, kindId, pois) {
  const taken = new Set(pois.map((p) => p.id));
  const base = slugify(name).slice(0, 36);
  if (base && !taken.has(base)) return base;
  if (base) { for (let n = 2; ; n++) { const id = `${base}-${n}`; if (!taken.has(id)) return id; } }
  return poiIdFor(kindId, nextPoiNumber(kindId, pois));
}

export function initPois(ctx) {
  const { L, $ } = ctx;
  const pois = () => ctx.state.pois;
  const kindOf = (id) => ctx.state.kinds.find((k) => k.id === id);
  const candidates = new Map();     // kind id -> raw candidates [{ cx, cy, score, w, h, poiId? }]
  let candLayer = null;
  let selectedId = null;
  let cancelDraw = null;
  const markers = new Map();        // poi id -> { img, grd }
  let threshold = ctx.state.ui.threshold ?? DEFAULT_THRESHOLD;

  const status = (text, bad = false) => { $('poi-status').textContent = text; $('poi-status').classList.toggle('err', bad); };
  const detectStatus = (text, bad = false) => { $('detect-status').textContent = text; $('detect-status').classList.toggle('err', bad); };

  // MARK: Kind select

  function renderKindSelects() {
    for (const id of ['poi-kind', 'poi-filter']) {
      const sel = $(id), previous = sel.value;
      sel.replaceChildren();
      if (id === 'poi-filter') sel.add(new Option('All kinds', ''));
      for (const k of ctx.state.kinds) sel.add(new Option(k.name || k.id, k.id));
      if ([...sel.options].some((o) => o.value === previous)) sel.value = previous;
    }
    const none = ctx.state.kinds.length === 0;
    $('poi-kind-empty').classList.toggle('hidden', !none);
    for (const id of ['add-poi', 'detect-run', 'detect-all']) $(id).disabled = none;
  }

  // MARK: Markers

  const dotIcon = (p, ground) => {
    const k = kindOf(p.kind);
    return L.divIcon({ className: 'poi-icon', iconSize: [16, 16], iconAnchor: [8, 8],
      html: `<div class="poi-dot ${ground ? 'ground' : ''} ${p.id === selectedId ? 'sel' : ''} ${ground && Number.isFinite(p.lat) ? 'surveyed' : ''}" style="background:${k?.tint ?? '#999'}" title="${ctx.escapeHtml(p.name)}"></div>` });
  };

  const groundLatLng = (p) => {
    if (Number.isFinite(p.lat) && Number.isFinite(p.lng)) return L.latLng(p.lat, p.lng);
    const fit = ctx.getFit();
    if (!fit || !Number.isFinite(p.px)) return null;
    const c = coordinate(fit, p.px, p.py);
    return L.latLng(c.lat, c.lng);
  };

  function syncMarkers() {
    const ids = new Set(pois().map((p) => p.id));
    for (const [id, m] of markers) if (!ids.has(id)) { m.img?.remove(); m.grd?.remove(); markers.delete(id); }
    for (const p of pois()) {
      let m = markers.get(p.id);
      if (!m) { m = { img: null, grd: null }; markers.set(p.id, m); }
      if (Number.isFinite(p.px)) {
        if (!m.img) {
          m.img = L.marker(ctx.toLatLng(p.px, p.py), { draggable: true, icon: dotIcon(p, false) }).addTo(ctx.imageMap);
          m.img.on('click', () => select(p.id));
          m.img.on('dragend', () => { const q = ctx.toPx(m.img.getLatLng()); p.px = round1(q.x); p.py = round1(q.y); ctx.emit('pois'); ctx.scheduleSave(); });
        }
        m.img.setLatLng(ctx.toLatLng(p.px, p.py));
        m.img.setIcon(dotIcon(p, false));
      } else if (m.img) { m.img.remove(); m.img = null; }
      const ll = groundLatLng(p);
      if (ll) {
        if (!m.grd) {
          m.grd = L.marker(ll, { draggable: false, icon: dotIcon(p, true) }).addTo(ctx.groundMap);
          m.grd.on('click', () => select(p.id));
          m.grd.on('contextmenu', () => {
            m.grd.dragging.enable();
            status(`Drag "${p.name}" to its true spot on the ground, then let go.`);
          });
          m.grd.on('dragend', () => {
            const at = m.grd.getLatLng();
            p.lat = Math.round(at.lat * 1e8) / 1e8; p.lng = Math.round(at.lng * 1e8) / 1e8;
            m.grd.dragging.disable();
            status(`"${p.name}" is surveyed at ${p.lat.toFixed(6)}, ${p.lng.toFixed(6)}.`);
            ctx.emit('pois'); ctx.scheduleSave();
          });
        }
        m.grd.setLatLng(ll);
        m.grd.setIcon(dotIcon(p, true));
      } else if (m.grd) { m.grd.remove(); m.grd = null; }
    }
  }

  // MARK: Table

  function renderTable() {
    const body = $('pois-body');
    body.replaceChildren();
    const filter = $('poi-filter').value;
    const shown = pois().filter((p) => !filter || p.kind === filter);
    for (const p of shown) {
      const tr = document.createElement('tr');
      tr.className = 'cp-row'; tr.dataset.id = p.id;
      tr.classList.toggle('sel', p.id === selectedId);
      tr.title = `${p.id}${Number.isFinite(p.px) ? `  ·  px ${p.px}, ${p.py}` : ''}`;
      const name = document.createElement('input'); name.type = 'text'; name.value = p.name;
      name.addEventListener('click', (e) => e.stopPropagation());
      name.addEventListener('input', () => { p.name = name.value; ctx.scheduleSave(); });
      const kind = document.createElement('select');
      for (const k of ctx.state.kinds) kind.add(new Option(k.name || k.id, k.id));
      kind.value = p.kind;
      kind.addEventListener('click', (e) => e.stopPropagation());
      kind.addEventListener('change', () => { p.kind = kind.value; ctx.emit('pois'); syncMarkers(); ctx.scheduleSave(); });
      const tools = document.createElement('td'); tools.className = 'tools';
      const btn = (label, title, fn) => {
        const b = document.createElement('button'); b.className = 'small'; b.type = 'button'; b.textContent = label; b.title = title;
        b.addEventListener('click', (e) => { e.stopPropagation(); fn(); });
        tools.append(b); return b;
      };
      btn(p.iconCrop ? '✂✓' : '✂', p.iconCrop ? 'Own icon (click to redraw)' : 'Draw an icon crop just for this POI', () => cropIconFor(p));
      if (Number.isFinite(p.lat)) btn('⌖×', 'Clear the surveyed position', () => { p.lat = p.lng = null; syncMarkers(); renderTable(); ctx.emit('pois'); ctx.scheduleSave(); });
      btn('×', `Delete ${p.name}`, () => removePoi(p.id));
      const c1 = document.createElement('td'); c1.append(name);
      const c2 = document.createElement('td'); c2.append(kind);
      tr.append(c1, c2, tools);
      tr.addEventListener('click', () => { select(p.id); flyTo(p); });
      body.append(tr);
    }
    $('pois-empty').classList.toggle('hidden', pois().length > 0);
    $('poi-count').textContent = pois().length ? `${shown.length} of ${pois().length}` : '';
  }

  function select(id) {
    selectedId = id;
    for (const tr of $('pois-body').children) tr.classList.toggle('sel', tr.dataset.id === id);
    syncMarkers();
  }

  function flyTo(p) {
    if (Number.isFinite(p.px)) ctx.imageMap.setView(ctx.toLatLng(p.px, p.py), Math.max(ctx.imageMap.getZoom(), 0), { animate: false });
    const ll = groundLatLng(p);
    if (ll) ctx.groundMap.setView(ll, Math.max(ctx.groundMap.getZoom(), 18), { animate: false });
  }

  function removePoi(id) {
    ctx.state.pois = pois().filter((p) => p.id !== id);
    ctx.assets.poiIcons.delete(id);
    for (const list of candidates.values()) for (const c of list) if (c.poiId === id) delete c.poiId;
    if (selectedId === id) selectedId = null;
    refresh(); ctx.emit('pois'); ctx.scheduleSave();
  }

  function cropIconFor(p) {
    if (!ctx.getImage()) { status('Load the image first.', true); return; }
    ctx.setMode('poi-icon');
    status(`Drag a box around the icon for "${p.name}".`);
    cancelDraw?.();
    cancelDraw = startRectDraw(ctx, {
      style: { color: '#ffd400', weight: 2, dashArray: '5 4', fill: false },
      onDone: (rect) => { cancelDraw = null; p.iconCrop = rect; ctx.assets.poiIcons.delete(p.id); ctx.setMode(null); status(`"${p.name}" has its own icon.`); renderTable(); ctx.scheduleSave(); },
      onCancel: () => { cancelDraw = null; ctx.setMode(null); status('Drag a larger box.', true); },
    });
  }

  // MARK: Adding by hand

  function addPoi({ px, py, kind, name = '' }) {
    const k = kindOf(kind);
    if (!k) return null;
    const id = manualPoiId(name, kind, pois());
    const n = nextPoiNumber(kind, pois());
    const poi = { id, kind, name: name.trim() || `${k.name} ${n}`, px: round1(px), py: round1(py), lat: null, lng: null, note: '', iconCrop: null };
    pois().push(poi);
    select(poi.id);
    refresh(); ctx.emit('pois'); ctx.scheduleSave();
    return poi;
  }

  $('add-poi').addEventListener('click', () => {
    if (!ctx.state.image) { status('Load the map image first.', true); return; }
    if (!$('poi-kind').value) { status('Make a kind first (Kinds tab).', true); return; }
    ctx.setMode('add-poi');
    status(ctx.mode === 'add-poi' ? 'Click the spot on the image.' : '');
  });
  ctx.on('mode', (mode) => {
    $('add-poi').classList.toggle('on', mode === 'add-poi');
    if (mode !== 'add-poi' && mode !== 'poi-icon') { cancelDraw?.(); cancelDraw = null; }
  });
  ctx.imageMap.on('click', (e) => {
    if (ctx.mode !== 'add-poi' || !ctx.state.image) return;
    const q = ctx.toPx(e.latlng);
    if (q.x < 0 || q.y < 0 || q.x > ctx.state.image.width || q.y > ctx.state.image.height) { status('Click inside the image.', true); return; }
    const p = addPoi({ px: q.x, py: q.y, kind: $('poi-kind').value, name: $('poi-name').value });
    $('poi-name').value = '';
    status(p ? `Added "${p.name}". Click again to add another, or press Esc.` : '');
  });

  $('poi-filter').addEventListener('change', renderTable);

  // MARK: Detection

  $('threshold').value = threshold;
  $('threshold-val').textContent = threshold.toFixed(2);
  $('threshold').addEventListener('input', () => {
    threshold = Number($('threshold').value);
    ctx.state.ui.threshold = threshold;
    $('threshold-val').textContent = threshold.toFixed(2);
    drawCandidates(); ctx.scheduleSave();
  });

  $('detect-image-btn').addEventListener('click', () => $('detect-file').click());
  $('detect-file').addEventListener('change', async () => {
    const f = $('detect-file').files[0]; $('detect-file').value = '';
    if (f) await ctx.loadDetectImage(f).catch((e) => detectStatus(e.message, true));
  });
  $('detect-image-clear').addEventListener('click', () => ctx.clearDetectImage());
  function renderDetectImage() {
    const d = ctx.state.detectImage;
    $('detect-image-info').textContent = d ? `Detecting on ${d.name} (${d.width}×${d.height}). The export uses the main image.` : 'Detecting on the main image.';
    $('detect-image-clear').classList.toggle('hidden', !d);
  }

  const visibleCandidates = (kindId) => filterCandidates(candidates.get(kindId) ?? [], {
    threshold, legendRect: ctx.state.legendRect,
  }).filter((c) => !c.rejected);
  let selectedCand = null;
  const isAccepted = (c) => !!c.poiId && pois().some((p) => p.id === c.poiId);

  /** The review list: every visible candidate, kinds in their tab order, top to bottom on the image. */
  function renderCandidates() {
    const body = $('cands-body');
    body.replaceChildren();
    const rows = [];
    for (const k of ctx.state.kinds) for (const c of visibleCandidates(k.id)) rows.push({ k, c });
    rows.sort((a, b) => ctx.state.kinds.indexOf(a.k) - ctx.state.kinds.indexOf(b.k) || a.c.cy - b.c.cy || a.c.cx - b.c.cx);
    for (const { k, c } of rows) {
      const tr = document.createElement('tr');
      tr.className = 'cp-row cand-row';
      tr.classList.toggle('sel', c === selectedCand);
      tr.classList.toggle('done', isAccepted(c));
      tr.title = `px ${Math.round(c.cx)}, ${Math.round(c.cy)}`;
      const name = document.createElement('td'); name.textContent = `${k.name} · ${Math.round(c.cx)}, ${Math.round(c.cy)}`;
      const score = document.createElement('td'); score.textContent = c.score.toFixed(2);
      const tools = document.createElement('td'); tools.className = 'tools';
      const btn = (label, title, fn) => {
        const b = document.createElement('button'); b.className = 'small'; b.type = 'button'; b.textContent = label; b.title = title;
        b.addEventListener('click', (e) => { e.stopPropagation(); fn(); });
        tools.append(b);
      };
      btn(isAccepted(c) ? '✓ Added' : 'Accept', isAccepted(c) ? 'Click to remove this POI again' : 'Make this a POI', () => toggleCandidate(k.id, c));
      if (!isAccepted(c)) btn('Reject', 'Hide this candidate', () => { c.rejected = true; if (selectedCand === c) selectedCand = null; refresh(); });
      tr.append(name, score, tools);
      tr.addEventListener('click', () => {
        selectedCand = c;
        ctx.imageMap.setView(ctx.toLatLng(c.cx, c.cy), Math.max(ctx.imageMap.getZoom(), 0), { animate: false });
        drawCandidates();
      });
      body.append(tr);
    }
    $('cands-table').classList.toggle('hidden', rows.length === 0);
    $('cands-empty').classList.toggle('hidden', rows.length > 0);
    const left = rows.filter((r) => !isAccepted(r.c)).length;
    $('cand-count').textContent = rows.length ? `${left} to review of ${rows.length}` : '';
  }

  function drawCandidates() {
    candLayer?.remove(); candLayer = null;
    const group = L.layerGroup();
    let total = 0, accepted = 0;
    for (const [kindId, raw] of candidates) {
      const k = kindOf(kindId);
      for (const c of visibleCandidates(kindId)) {
        total++;
        const on = !!c.poiId && pois().some((p) => p.id === c.poiId);
        if (on) accepted++;
        const r = L.rectangle([ctx.toLatLng(c.cx - c.w / 2, c.cy - c.h / 2), ctx.toLatLng(c.cx + c.w / 2, c.cy + c.h / 2)], {
          color: c === selectedCand ? '#ffd400' : on ? '#3ecf8e' : (k?.tint ?? '#00e5ff'), weight: c === selectedCand ? 4 : 2, fill: true, fillColor: '#3ecf8e', fillOpacity: on ? 0.35 : 0.02,
          dashArray: on ? null : '4 3',
        });
        r.bindTooltip(`${k?.name ?? kindId} ${c.score.toFixed(2)}`, { sticky: true });
        r.on('click', (e) => { L.DomEvent.stopPropagation(e); toggleCandidate(kindId, c); });
        r.addTo(group);
      }
    }
    candLayer = group.addTo(ctx.imageMap);
    $('detect-count').textContent = candidates.size ? `${accepted} accepted of ${total} candidates` : '';
    renderCandidates();
  }

  function acceptCandidate(kindId, c) {
    const k = kindOf(kindId);
    if (!k) return;
    const n = nextPoiNumber(kindId, pois());
    const poi = { id: poiIdFor(kindId, n), kind: kindId, name: `${k.name} ${n}`, px: round1(c.cx), py: round1(c.cy), lat: null, lng: null, note: '', iconCrop: null };
    pois().push(poi);
    c.poiId = poi.id;
  }

  function toggleCandidate(kindId, c) {
    if (c.poiId && pois().some((p) => p.id === c.poiId)) removePoiQuiet(c.poiId); else acceptCandidate(kindId, c);
    refresh(); ctx.emit('pois'); ctx.scheduleSave();
  }
  function removePoiQuiet(id) { ctx.state.pois = pois().filter((p) => p.id !== id); ctx.assets.poiIcons.delete(id); }

  $('accept-all').addEventListener('click', () => {
    let n = 0;
    for (const [kindId] of candidates) {
      for (const c of visibleCandidates(kindId)) {
        if (c.poiId && pois().some((p) => p.id === c.poiId)) continue;
        acceptCandidate(kindId, c); n++;
      }
    }
    detectStatus(n ? `Accepted ${n}.` : 'Nothing new to accept.');
    refresh(); ctx.emit('pois'); ctx.scheduleSave();
  });
  $('clear-cands').addEventListener('click', () => { candidates.clear(); selectedCand = null; drawCandidates(); detectStatus(''); });

  async function runDetection(kindIds) {
    const img = ctx.getImage();
    const source = ctx.getDetectSource();
    if (!img || !source) { detectStatus('Load the map image first.', true); return; }
    const usable = kindIds.map(kindOf).filter((k) => k && k.crop);
    if (usable.length === 0) { detectStatus('That kind has no crop to match. Draw one on the Kinds tab.', true); return; }
    $('detect-run').disabled = $('detect-all').disabled = true;
    try {
      detectStatus('Loading OpenCV (about 9 MB, once per page load; it can take a minute)…');
      const cv = await loadOpenCV();
      const full = { x: 0, y: 0, w: ctx.state.image.width, h: ctx.state.image.height };
      const image = imageDataOf(source, full);
      for (const k of usable) {
        detectStatus(`Detecting ${k.name}…`);
        await new Promise((r) => setTimeout(r, 20));      // let the status paint before the blocking match
        const tpl = imageDataOf(source, k.crop);
        const found = detectRGBA(cv, image, tpl);
        const minDist = MIN_DIST_FACTOR * Math.max(k.crop.w, k.crop.h);
        // A candidate on top of a POI that already exists counts as accepted, so re-running never duplicates.
        for (const c of found) {
          const near = pois().find((p) => p.kind === k.id && Math.hypot(p.px - c.cx, p.py - c.cy) < minDist);
          if (near) c.poiId = near.id;
        }
        candidates.set(k.id, found);
      }
      drawCandidates();
      const n = usable.reduce((s, k) => s + visibleCandidates(k.id).length, 0);
      detectStatus(`Found ${n} candidate${n === 1 ? '' : 's'} at ${threshold.toFixed(2)} or better. Click one to accept it, or Accept all.`);
    } catch (e) {
      detectStatus(e.message || String(e), true);
    } finally {
      renderKindSelects();
    }
  }
  $('detect-run').addEventListener('click', () => runDetection([$('poi-kind').value]));
  $('detect-all').addEventListener('click', () => runDetection(ctx.state.kinds.filter((k) => k.crop).map((k) => k.id)));

  // MARK: Wiring

  function refresh() { syncMarkers(); renderTable(); drawCandidates(); }

  ctx.on('structure', () => {
    for (const m of markers.values()) { m.img?.remove(); m.grd?.remove(); }
    markers.clear();
    candidates.clear();
    selectedId = null;
    renderKindSelects(); renderDetectImage(); refresh();
  });
  ctx.on('kinds', () => { renderKindSelects(); renderTable(); syncMarkers(); drawCandidates(); });
  ctx.on('fit', () => syncMarkers());
  ctx.on('image', () => { renderDetectImage(); });
  ctx.on('detectImage', renderDetectImage);

  return { addPoi, select, flyTo, refresh, renderKindSelects, candidates, runDetection, markers,
    get selected() { return selectedId; } };
}
