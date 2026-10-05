// Validate and export tab, and "Open bundle folder". The manifest maths is in bundle.js; this file renders the pixels
// (image, icon PNGs), writes the folder (or a zip), and reads a bundle back.

import {
  validateState, manifestJSON, exportSize, issueTarget, stateFromManifest,
  kindIconPath, poiIconPath, SCHEMA_VERSION,
} from './bundle.js';
import { cropToCanvas, canvasToBlob } from './kinds.js';

export const JSZIP_URL = 'https://cdnjs.cloudflare.com/ajax/libs/jszip/3.10.1/jszip.min.js';
const JPEG_QUALITY = 0.85;
const PNG_KEEP_LIMIT = 8 * 1024 * 1024;
const JPEG_KEEP_LIMIT = 3 * 1024 * 1024;

/** Which image file the export writes: PNG for a PNG source under 8 MB, otherwise JPEG. */
export function chooseImageFormat(blob) {
  return blob && blob.type === 'image/png' && blob.size < PNG_KEEP_LIMIT ? { ext: 'png', type: 'image/png' } : { ext: 'jpg', type: 'image/jpeg' };
}

let jszipPromise = null;
function loadJSZip() {
  if (globalThis.JSZip) return Promise.resolve(globalThis.JSZip);
  jszipPromise ??= new Promise((resolve, reject) => {
    const s = document.createElement('script');
    s.src = JSZIP_URL; s.async = true;
    s.onload = () => (globalThis.JSZip ? resolve(globalThis.JSZip) : reject(new Error('JSZip loaded but is not defined.')));
    s.onerror = () => { jszipPromise = null; reject(new Error(`Could not load JSZip from ${JSZIP_URL}. Check the network.`)); };
    document.head.append(s);
  });
  return jszipPromise;
}

export function initExport(ctx) {
  const { $ } = ctx;
  let lastResult = null;

  const state = () => ctx.state;
  const status = (text, bad = false) => { $('export-status').textContent = text; $('export-status').classList.toggle('err', bad); };

  /** Icon files that will exist: a kind with a crop (and a picture to crop from) or an imported icon. */
  function iconSets() {
    const haveSource = !!ctx.getDetectSource();
    const kinds = new Set(state().kinds.filter((k) => (k.crop && haveSource) || ctx.assets.kindIcons.has(k.id)).map((k) => k.id));
    const pois = new Set(state().pois.filter((p) => (p.iconCrop && haveSource) || ctx.assets.poiIcons.has(p.id)).map((p) => p.id));
    return { kinds, pois };
  }

  function currentPlan() {
    const img = ctx.getImage();
    const fmt = chooseImageFormat(img?.blob);
    return { fmt, imageName: `map.${fmt.ext}`, icons: iconSets(), imageLoaded: !!img };
  }

  // MARK: Validate

  function runValidate() {
    const p = currentPlan();
    const result = validateState(state(), { imageLoaded: p.imageLoaded, imageName: p.imageName, icons: p.icons });
    lastResult = { ...result, ...p };
    renderValidate(result, p);
    return lastResult;
  }

  function renderValidate(result, p) {
    const errors = result.issues.filter((i) => i.severity === 'error');
    const warnings = result.issues.filter((i) => i.severity === 'warning');
    const s = state();
    const sc = result.plan.scale;
    $('export-summary').textContent = s.image
      ? `${s.kinds.length} kinds, ${s.pois.length} POIs, ${s.points.length} control points (${s.model}). Image ${p.imageName}${sc < 1 ? `, downscaled to ${exportSize(s.image.width, s.image.height, sc).width}×${exportSize(s.image.width, s.image.height, sc).height}` : `, ${s.image.width}×${s.image.height}`}. Version ${s.meta.version}.`
      : 'No image loaded.';
    const host = $('issues');
    host.replaceChildren();
    for (const issue of [...errors, ...warnings]) {
      const li = document.createElement('li');
      li.className = `issue ${issue.severity}`;
      li.innerHTML = `<b>${issue.severity === 'error' ? 'Error' : 'Warning'}</b> <code>${ctx.escapeHtml(issue.path)}</code> ${ctx.escapeHtml(issue.message)}`;
      const target = issueTarget(issue.path, result.manifest);
      if (target) { li.classList.add('go'); li.title = 'Click to show it'; li.addEventListener('click', () => goTo(target)); }
      host.append(li);
    }
    $('issues-clean').classList.toggle('hidden', result.issues.length > 0);
    $('issues-clean').textContent = 'Valid: no errors and no warnings.';
    $('export-dir').disabled = errors.length > 0;
    $('export-zip').disabled = errors.length > 0;
    $('validate-counts').textContent = `${errors.length} error${errors.length === 1 ? '' : 's'}, ${warnings.length} warning${warnings.length === 1 ? '' : 's'}`;
    $('validate-counts').classList.toggle('err', errors.length > 0);
  }

  function goTo(t) {
    if (t.type === 'meta') { ctx.selectTab('meta'); return; }
    if (t.type === 'kind') { ctx.selectTab('kinds'); return; }
    if (t.type === 'poi') { ctx.selectTab('pois'); const p = state().pois.find((x) => x.id === t.id); if (p) { ctx.poisTab.select(p.id); ctx.poisTab.flyTo(p); } return; }
    if (t.type === 'point') { ctx.selectTab('points'); const p = state().points.find((x) => x.id === t.id); if (p) ctx.flyToPoint(p); }
  }

  const visible = () => $('tab-validate').classList.contains('on');
  for (const ev of ['points', 'kinds', 'pois', 'fit', 'structure', 'image']) ctx.on(ev, () => { if (visible()) runValidate(); });
  document.querySelector('.tabs button[data-tab="validate"]').addEventListener('click', () => { status(''); runValidate(); });
  $('validate-run').addEventListener('click', () => { status(''); runValidate(); });

  $('overlay-opacity').addEventListener('input', () => {
    const v = Number($('overlay-opacity').value);
    state().overlayOpacity = v;
    $('overlay-opacity-val').textContent = v.toFixed(2);
    ctx.scheduleSave();
  });
  function renderOpacity() {
    $('overlay-opacity').value = state().overlayOpacity;
    $('overlay-opacity-val').textContent = state().overlayOpacity.toFixed(2);
  }
  ctx.on('structure', renderOpacity);

  // MARK: Build the files

  async function renderImage(plan, scale, out) {
    const img = ctx.getImage();
    const blob = img.blob;
    const keepBytes = scale === 1 && blob && ((plan.fmt.ext === 'png' && blob.type === 'image/png') ||
      (plan.fmt.ext === 'jpg' && blob.type === 'image/jpeg' && blob.size <= JPEG_KEEP_LIMIT));
    if (keepBytes) return blob;
    const c = document.createElement('canvas');
    c.width = out.width; c.height = out.height;
    const g = c.getContext('2d');
    g.imageSmoothingEnabled = true; g.imageSmoothingQuality = 'high';
    if (plan.fmt.ext === 'jpg') { g.fillStyle = '#fff'; g.fillRect(0, 0, c.width, c.height); }
    g.drawImage(img.el, 0, 0, out.width, out.height);
    return canvasToBlob(c, plan.fmt.type, plan.fmt.ext === 'jpg' ? JPEG_QUALITY : undefined);
  }

  /** The finished bundle: { manifest, issues, files: Map(relativePath -> Blob) }. Throws if there are errors. */
  async function buildBundle() {
    const r = runValidate();
    const errors = r.issues.filter((i) => i.severity === 'error');
    if (errors.length > 0) throw new Error(`${errors.length} error${errors.length === 1 ? '' : 's'} to fix first.`);
    const s = state();
    const scale = r.plan.scale, out = r.plan.imageSize;
    const files = new Map();
    files.set(r.imageName, await renderImage(r, scale, out));
    const source = ctx.getDetectSource();
    for (const k of s.kinds) {
      if (!r.icons.kinds.has(k.id)) continue;
      files.set(kindIconPath(k.id), k.crop && source ? await canvasToBlob(cropToCanvas(source, k.crop)) : ctx.assets.kindIcons.get(k.id));
    }
    for (const p of s.pois) {
      if (!r.icons.pois.has(p.id)) continue;
      files.set(poiIconPath(p.id), p.iconCrop && source ? await canvasToBlob(cropToCanvas(source, p.iconCrop)) : ctx.assets.poiIcons.get(p.id));
    }
    files.set('festival.json', new Blob([manifestJSON(r.manifest)], { type: 'application/json' }));
    return { manifest: r.manifest, issues: r.issues, files };
  }

  // MARK: Export

  function afterExport(where) {
    const v = state().meta.version;
    state().meta.version = v + 1;
    ctx.renderMeta();
    ctx.scheduleSave();
    status(`Exported version ${v} to ${where}. The next export will be version ${v + 1}.`);
    runValidate();
  }

  async function writeFile(dirHandle, path, blob) {
    const parts = path.split('/');
    let dir = dirHandle;
    for (const part of parts.slice(0, -1)) dir = await dir.getDirectoryHandle(part, { create: true });
    const fh = await dir.getFileHandle(parts.at(-1), { create: true });
    const w = await fh.createWritable();
    await w.write(blob);
    await w.close();
  }

  $('export-dir').addEventListener('click', async () => {
    if (!globalThis.showDirectoryPicker) { status('This browser cannot write folders. Use "Download zip" (Chrome can write folders).', true); return; }
    try {
      status('Building…');
      const bundle = await buildBundle();
      const picked = await showDirectoryPicker({ id: 'festy-festivals', mode: 'readwrite' });
      // Pick the Festivals folder and a <id> folder is made inside it; picking the bundle folder itself works too.
      const id = bundle.manifest.id;
      const target = picked.name === id ? picked : await picked.getDirectoryHandle(id, { create: true });
      for (const [path, blob] of bundle.files) await writeFile(target, path, blob);
      afterExport(`${picked.name === id ? id : `${picked.name}/${id}`} (${bundle.files.size} files)`);
    } catch (e) {
      if (e?.name === 'AbortError') status('Cancelled.'); else status(e.message || String(e), true);
    }
  });

  async function makeZip() {
    const bundle = await buildBundle();
    const JSZip = await loadJSZip();
    const zip = new JSZip();
    const folder = zip.folder(bundle.manifest.id);
    for (const [path, blob] of bundle.files) folder.file(path, blob);
    return { zip: await zip.generateAsync({ type: 'blob' }), bundle };
  }

  $('export-zip').addEventListener('click', async () => {
    try {
      status('Building the zip…');
      const { zip, bundle } = await makeZip();
      const a = document.createElement('a');
      a.href = URL.createObjectURL(zip);
      a.download = `${bundle.manifest.id}.zip`;
      document.body.append(a); a.click(); a.remove();
      setTimeout(() => URL.revokeObjectURL(a.href), 10_000);
      afterExport(`${a.download} (unzip it into Festivals/)`);
    } catch (e) {
      status(e.message || String(e), true);
    }
  });

  // MARK: Open a bundle

  /**
   * Reads a bundle from [{ path, blob }] (paths relative to the bundle folder) and replaces the session with it.
   * Returns a one-line summary. Throws a readable Error when the folder is not a bundle.
   */
  async function openEntries(entries) {
    const byPath = new Map(entries.map((e) => [e.path, e.blob]));
    const manifestBlob = byPath.get('festival.json');
    if (!manifestBlob) throw new Error('No festival.json in that folder. Pick the bundle folder itself (for example Festivals/demo-fest).');
    let manifest;
    try { manifest = JSON.parse(await manifestBlob.text()); } catch (e) { throw new Error(`festival.json is not valid JSON (${e.message}).`); }
    if (manifest.schemaVersion !== SCHEMA_VERSION) throw new Error(`festival.json has schemaVersion ${manifest.schemaVersion}; Studio reads ${SCHEMA_VERSION}.`);
    const imageName = manifest.overlay?.image;
    const image = byPath.get(imageName);
    if (!image) throw new Error(`The map image ${imageName} is missing from that folder.`);
    const mime = /\.png$/i.test(imageName) ? 'image/png' : 'image/jpeg';
    const typed = (b, type) => (b.type ? b : new Blob([b], { type }));
    const kindIcons = new Map(), poiIcons = new Map();
    for (const k of manifest.kinds ?? []) if (k.icon && byPath.has(k.icon)) kindIcons.set(k.id, typed(byPath.get(k.icon), 'image/png'));
    for (const p of manifest.pois ?? []) if (p.icon && byPath.has(p.icon)) poiIcons.set(p.id, typed(byPath.get(p.icon), 'image/png'));
    const partial = stateFromManifest(manifest, { fileName: imageName });
    await ctx.openLoaded(partial, typed(image, mime), { kindIcons, poiIcons });
    return `Opened ${manifest.name} (version ${manifest.version}): ${partial.kinds.length} kinds, ${partial.pois.length} POIs, ${partial.points.length} control points. The next export is version ${partial.meta.version}.`;
  }

  $('open-bundle').addEventListener('click', () => $('open-bundle-input').click());
  $('open-bundle-input').addEventListener('change', async () => {
    const files = [...$('open-bundle-input').files];
    $('open-bundle-input').value = '';
    if (files.length === 0) return;
    const s = state();
    if ((s.points.length || s.pois.length || s.kinds.length) && !confirm('Replace the current session with that bundle?')) return;
    // webkitRelativePath is "<folder>/festival.json": drop the folder name.
    const entries = files.map((f) => ({ path: f.webkitRelativePath.split('/').slice(1).join('/'), blob: f }));
    try { status(await openEntries(entries)); ctx.selectTab('points'); } catch (e) { status(e.message || String(e), true); }
  });

  return { runValidate, buildBundle, makeZip, openEntries, iconSets, get last() { return lastResult; } };
}
