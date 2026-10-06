// Lineup tab: paste or choose a CSV of set times, preview what would be imported (with a mapping step for stage names that
// match nothing), then replace or add to the bundle's sets. The parsing is in lineup.js; this file only draws and wires it.

import { importLineup, setsToCsv, mergeSets } from './lineup.js';
import { zonedToMs } from './meta.js';

const EXAMPLE = [
  'artist,stage,start,end,genre,blurb',
  'Velvet Foxes,Lands End,2027-08-06 20:00,2027-08-06 21:15,Indie,A made-up act',
  'Night Owls,Twin Peaks,2027-08-06 23:30,00:45,Electronic,',
].join('\n');

export function initLineup(ctx) {
  const { $, escapeHtml } = ctx;
  const meta = () => ctx.state.meta;
  const stageMap = {};               // stage name in the CSV -> POI id, chosen in the mapping step
  let current = null;                // the latest importLineup result

  const status = (text, bad = false) => { $('lineup-status').textContent = text; $('lineup-status').classList.toggle('err', bad); };

  function windowMs() {
    const startsAt = zonedToMs(meta().start, meta().timeZone), endsAt = zonedToMs(meta().end, meta().timeZone);
    return startsAt != null && endsAt != null ? { startsAt, endsAt } : undefined;
  }

  function preview() {
    const text = $('lineup-text').value;
    if (text.trim() === '') { current = null; render(); return; }
    const takenIds = $('lineup-body').dataset.mode === 'add' ? ctx.state.sets.map((s) => s.id) : [];
    current = importLineup(text, { pois: ctx.state.pois, timeZone: meta().timeZone, stageMap, window: windowMs(), takenIds });
    render();
  }

  const fmt = (local) => (local ? local.replace('T', ' ') : '');

  function render() {
    const has = !!current && current.rows.length > 0;
    $('lineup-empty').classList.toggle('hidden', has);
    $('lineup-table').classList.toggle('hidden', !has);
    const body = $('lineup-body');
    body.replaceChildren();
    if (!has) {
      $('lineup-counts').textContent = '';
      $('lineup-columns').textContent = '';
      $('lineup-map').classList.add('hidden');
      $('lineup-import').disabled = true;
      renderTotal();
      return;
    }
    const good = current.sets.length, bad = current.rows.filter((r) => r.errors.length > 0).length;
    const warned = current.rows.filter((r) => r.errors.length === 0 && r.warnings.length > 0).length;
    $('lineup-counts').textContent = `${good} ready, ${bad} with errors${warned ? `, ${warned} with warnings` : ''}`;
    $('lineup-columns').textContent = current.columns.header ? 'First row read as a header.' : 'No header row: columns are artist, stage, start, end, genre, blurb, image in that order.';
    for (const r of current.rows) {
      const tr = document.createElement('tr');
      const note = [...r.errors.map((e) => `<span class="err">${escapeHtml(e)}</span>`), ...r.warnings.map((w) => `<span style="color:var(--amber)">${escapeHtml(w)}</span>`)].join('; ');
      tr.innerHTML = `<td>${r.line}</td><td>${escapeHtml(r.artist)}</td><td>${escapeHtml(r.stageName)}</td><td>${escapeHtml(fmt(r.startLocal))}</td><td>${escapeHtml(fmt(r.endLocal))}</td><td>${r.errors.length === 0 ? '<span class="ok">✓</span> ' : ''}${note}</td>`;
      body.append(tr);
    }
    // Mapping step: every stage name that matched nothing gets a select of the bundle's stages.
    const rows = $('lineup-map-rows');
    rows.replaceChildren();
    for (const name of current.unmatchedStages) {
      const row = document.createElement('div');
      row.className = 'row';
      row.style.margin = '4px 0';
      const label = document.createElement('span');
      label.style.flex = '1';
      label.textContent = `“${name}” is`;
      const sel = document.createElement('select');
      sel.add(new Option('(choose a stage)', ''));
      for (const p of ctx.state.pois.filter((q) => q.kind === 'stage')) sel.add(new Option(p.name, p.id));
      sel.addEventListener('change', () => { if (sel.value) stageMap[name] = sel.value; else delete stageMap[name]; preview(); });
      row.append(label, sel);
      rows.append(row);
    }
    $('lineup-map').classList.toggle('hidden', current.unmatchedStages.length === 0);
    $('lineup-import').disabled = good === 0;
    renderTotal();
  }

  function renderTotal() {
    const n = ctx.state.sets.length;
    $('lineup-total').textContent = `${n} set${n === 1 ? '' : 's'}`;
    $('lineup-copy').disabled = n === 0;
    $('lineup-clear').disabled = n === 0;
  }

  function currentMode() { return document.querySelector('input[name="lineup-mode"]:checked')?.value ?? 'replace'; }

  $('lineup-text').addEventListener('input', preview);
  for (const r of document.querySelectorAll('input[name="lineup-mode"]')) {
    r.addEventListener('change', () => { $('lineup-body').dataset.mode = currentMode(); preview(); });
  }
  $('lineup-sample').addEventListener('click', () => { $('lineup-text').value = EXAMPLE; preview(); });
  $('lineup-file-btn').addEventListener('click', () => $('lineup-file').click());
  $('lineup-file').addEventListener('change', async (e) => {
    const file = e.target.files?.[0];
    if (!file) return;
    $('lineup-text').value = await file.text();
    e.target.value = '';
    preview();
  });

  $('lineup-import').addEventListener('click', () => {
    if (!current || current.sets.length === 0) return;
    const mode = currentMode();
    const before = ctx.state.sets.length;
    ctx.state.sets = mergeSets(ctx.state.sets, current.sets, mode);
    const added = mode === 'replace' ? current.sets.length : ctx.state.sets.length - before;
    ctx.scheduleSave();
    ctx.emit('sets');
    status(mode === 'replace' ? `Replaced the sets with ${added} from the file.` : `Added ${added} new set${added === 1 ? '' : 's'}; ${current.sets.length - added} already there.`);
    $('lineup-text').value = '';
    current = null;
    render();
  });

  $('lineup-copy').addEventListener('click', async () => {
    const csv = setsToCsv(ctx.state.sets, ctx.state.pois, meta().timeZone);
    try { await navigator.clipboard.writeText(csv); status('Copied the sets as CSV.'); }
    catch { $('lineup-text').value = csv; preview(); status('Could not use the clipboard; the CSV is in the box above.', true); }
  });

  $('lineup-clear').addEventListener('click', () => {
    if (!confirm(`Remove all ${ctx.state.sets.length} sets from this bundle?`)) return;
    ctx.state.sets = [];
    ctx.scheduleSave();
    ctx.emit('sets');
    status('Removed all sets.');
    renderTotal();
  });

  // A new time zone or POI list changes how rows read, so refresh the preview.
  ctx.on('structure', () => { preview(); });
  ctx.on('kinds', () => { if (current) preview(); });
  renderTotal();
  $('lineup-import').disabled = true;
  return { preview, render };
}
