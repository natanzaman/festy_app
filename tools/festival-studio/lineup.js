// Pure helpers for the Lineup tab: read a CSV of sets (artist, stage, start, end, genre, blurb, image) into the
// bundle's `sets`, with festival-local times, and write sets back out as CSV. No DOM, so it is tested with node.
import { zonedToMs, msToZoned, slugify } from './meta.js';

/** Rows of cells from CSV text: quoted cells may hold commas, quotes ("") and line breaks; comma, semicolon or tab separated. */
export function parseCsv(text) {
  let src = String(text ?? '').replace(/^﻿/, '');
  const first = src.split(/\r?\n/, 1)[0] ?? '';
  const delimiter = [',', ';', '\t'].map((d) => [d, (first.match(new RegExp(d === '\t' ? '\t' : `\\${d}`, 'g')) ?? []).length]).sort((a, b) => b[1] - a[1])[0];
  const sep = delimiter[1] > 0 ? delimiter[0] : ',';
  const rows = [];
  let row = [], cell = '', quoted = false, i = 0;
  const endCell = () => { row.push(cell); cell = ''; };
  const endRow = () => { endCell(); if (row.some((c) => c.trim() !== '')) rows.push(row); row = []; };
  while (i < src.length) {
    const ch = src[i];
    if (quoted) {
      if (ch === '"') { if (src[i + 1] === '"') { cell += '"'; i++; } else quoted = false; }
      else cell += ch;
    } else if (ch === '"' && cell === '') quoted = true;
    else if (ch === sep) endCell();
    else if (ch === '\n' || ch === '\r') { if (ch === '\r' && src[i + 1] === '\n') i++; endRow(); }
    else cell += ch;
    i++;
  }
  if (cell !== '' || row.length > 0) endRow();
  return rows.map((r) => r.map((c) => c.trim()));
}

const HEADERS = {
  artist: ['artist', 'act', 'name', 'band', 'performer'],
  stage: ['stage', 'venue', 'location'],
  start: ['start', 'starts', 'begin', 'from', 'start time'],
  end: ['end', 'ends', 'finish', 'to', 'end time'],
  genre: ['genre', 'style'],
  blurb: ['blurb', 'bio', 'description', 'about'],
  image: ['image', 'photo', 'picture'],
};
const FIELDS = Object.keys(HEADERS);

/** Which column holds which field. A first row that names at least artist and stage is a header; otherwise the order is fixed. */
export function detectColumns(firstRow) {
  const names = firstRow.map((c) => c.toLowerCase());
  const map = {};
  for (const f of FIELDS) {
    const idx = names.findIndex((n) => HEADERS[f].includes(n));
    if (idx >= 0) map[f] = idx;
  }
  if (map.artist != null && map.stage != null) return { header: true, map };
  return { header: false, map: Object.fromEntries(FIELDS.map((f, i) => [f, i])) };
}

const pad = (n) => String(n).padStart(2, '0');

/** "2027-08-06 18:30", "8/6/2027 6:30 PM", "2027-08-06 6:30pm" -> "2027-08-06T18:30"; null if it isn't a date and time. */
export function normalizeLocal(text) {
  const t = String(text ?? '').trim();
  let m = /^(\d{4})-(\d{1,2})-(\d{1,2})[T\s]+(\d{1,2}):(\d{2})(?::\d{2})?\s*([AaPp][Mm])?$/.exec(t);
  let y, mo, d, h, mi, ap;
  if (m) [, y, mo, d, h, mi, ap] = m;
  else {
    m = /^(\d{1,2})\/(\d{1,2})\/(\d{4})[T\s]+(\d{1,2}):(\d{2})(?::\d{2})?\s*([AaPp][Mm])?$/.exec(t);
    if (!m) return null;
    [, mo, d, y, h, mi, ap] = m;
  }
  h = Number(h); mi = Number(mi); mo = Number(mo); d = Number(d); y = Number(y);
  if (ap) { if (h < 1 || h > 12) return null; h = (h % 12) + (/p/i.test(ap) ? 12 : 0); }
  if (mo < 1 || mo > 12 || d < 1 || d > 31 || h > 23 || mi > 59) return null;
  const check = new Date(Date.UTC(y, mo - 1, d));
  if (check.getUTCMonth() !== mo - 1) return null;
  return `${y}-${pad(mo)}-${pad(d)}T${pad(h)}:${pad(mi)}`;
}

/** "11:30 PM" or "23:30" with no date -> { h, mi }, or null. */
export function parseClock(text) {
  const m = /^(\d{1,2}):(\d{2})(?::\d{2})?\s*([AaPp][Mm])?$/.exec(String(text ?? '').trim());
  if (!m) return null;
  let h = Number(m[1]); const mi = Number(m[2]);
  if (m[3]) { if (h < 1 || h > 12) return null; h = (h % 12) + (/p/i.test(m[3]) ? 12 : 0); }
  return h > 23 || mi > 59 ? null : { h, mi };
}

const addDay = (local) => {
  const [date, time] = local.split('T');
  const d = new Date(`${date}T00:00:00Z`);
  d.setUTCDate(d.getUTCDate() + 1);
  return `${d.toISOString().slice(0, 10)}T${time}`;
};

const squash = (s) => String(s).toLowerCase().normalize('NFKD').replace(/[̀-ͯ]/g, '').replace(/[^a-z0-9]+/g, ' ').trim();

/** The POI a stage name in the CSV means: an exact (case, accent, punctuation insensitive) match on a stage's name or id. */
export function matchStage(name, pois) {
  const want = squash(name);
  if (want === '') return null;
  const stages = pois.filter((p) => p.kind === 'stage');
  const found = [...stages, ...pois.filter((p) => p.kind !== 'stage')].find((p) => squash(p.name) === want || squash(p.id) === want);
  return found ? found.id : null;
}

/** `<stage>-<ddhhmm>-<artist>` inside the 40-character id limit, with -2, -3 ... added when it is already taken. */
export function makeSetId(poiId, startLocal, artist, taken) {
  const stage = poiId.slice(0, 12).replace(/-+$/g, '');
  const stamp = `${startLocal.slice(2, 4)}${startLocal.slice(5, 7)}${startLocal.slice(8, 10)}-${startLocal.slice(11, 13)}${startLocal.slice(14, 16)}`;
  const head = `${stage}-${stamp}`;
  const slug = slugify(artist) || 'set';
  const build = (suffix) => {
    const room = 40 - head.length - 1 - suffix.length;
    return `${head}-${slug.slice(0, Math.max(1, room)).replace(/-+$/g, '')}${suffix}`;
  };
  let id = build(''), n = 2;
  while (taken.has(id)) id = build(`-${n++}`);
  taken.add(id);
  return id;
}

/**
 * Turns CSV text into sets.
 * `pois` are the bundle's POIs ({id, kind, name}); `stageMap` maps a stage name from the CSV to a POI id for names that don't
 * match by themselves; `window` is { startsAt, endsAt } in ms (sets outside it are warned about, not rejected).
 * Returns { rows, columns, sets }: one entry per CSV row with its own errors and warnings, and the sets that are good to import.
 */
export function importLineup(text, { pois, timeZone, stageMap = {}, window, takenIds = [] }) {
  const rows = parseCsv(text);
  if (rows.length === 0) return { rows: [], columns: null, sets: [], unmatchedStages: [] };
  const columns = detectColumns(rows[0]);
  const body = columns.header ? rows.slice(1) : rows;
  const taken = new Set(takenIds);
  const out = [], sets = [], unmatched = new Set();
  const cell = (r, f) => (columns.map[f] != null ? (r[columns.map[f]] ?? '').trim() : '');
  body.forEach((r, i) => {
    const line = i + 1 + (columns.header ? 1 : 0);
    const errors = [], warnings = [];
    const artist = cell(r, 'artist'), stageName = cell(r, 'stage');
    if (artist === '') errors.push('no artist name');
    else if ([...artist].length > 80) errors.push('artist name is over 80 characters');
    let poiId = null;
    if (stageName === '') errors.push('no stage');
    else {
      poiId = stageMap[stageName] ?? matchStage(stageName, pois);
      if (!poiId) { errors.push(`no stage called "${stageName}"`); unmatched.add(stageName); }
      else if (pois.find((p) => p.id === poiId)?.kind !== 'stage') warnings.push(`"${stageName}" is not a stage-kind place`);
    }
    const startLocal = normalizeLocal(cell(r, 'start'));
    const startAt = startLocal ? zonedToMs(startLocal, timeZone) : null;
    if (startAt == null) errors.push(cell(r, 'start') === '' ? 'no start time' : `can't read the start time "${cell(r, 'start')}"`);
    let endLocal = null;
    const endText = cell(r, 'end');
    if (endText === '') errors.push('no end time (Studio never guesses one)');
    else {
      endLocal = normalizeLocal(endText);
      const clock = endLocal ? null : parseClock(endText);
      if (!endLocal && clock && startLocal) {
        // A time with no date ends on the start's day, or the next day when that would be before the start (a set past midnight).
        endLocal = `${startLocal.slice(0, 10)}T${pad(clock.h)}:${pad(clock.mi)}`;
        if (endLocal <= startLocal) endLocal = addDay(endLocal);
      }
      if (!endLocal) errors.push(`can't read the end time "${endText}"`);
    }
    const endAt = endLocal ? zonedToMs(endLocal, timeZone) : null;
    if (startAt != null && endAt != null && endAt <= startAt) errors.push('the end is not after the start');
    if (startAt != null && endAt != null && window && (startAt < window.startsAt || endAt > window.endsAt)) warnings.push('outside the festival dates');
    const genre = cell(r, 'genre'), blurb = cell(r, 'blurb'), image = cell(r, 'image');
    if ([...genre].length > 40) errors.push('genre is over 40 characters');
    if ([...blurb].length > 280) errors.push('blurb is over 280 characters');
    const row = { line, artist, stageName, poiId, startLocal, endLocal, startAt, endAt, genre, blurb, image, errors, warnings, set: null };
    if (errors.length === 0) {
      const set = { id: makeSetId(poiId, startLocal, artist, taken), artist, poiId, startAt, endAt };
      if (genre) set.genre = genre;
      if (blurb) set.blurb = blurb;
      if (image) set.image = image;
      row.set = set;
      sets.push(set);
    }
    out.push(row);
  });
  return { rows: out, columns, sets, unmatchedStages: [...unmatched].sort() };
}

/** Sets as CSV text (festival-local times), for editing in a spreadsheet and importing again. */
export function setsToCsv(sets, pois, timeZone) {
  const name = (id) => pois.find((p) => p.id === id)?.name ?? id;
  const q = (v) => (/[",\n\r]/.test(v) ? `"${v.replace(/"/g, '""')}"` : v);
  const lines = [['artist', 'stage', 'start', 'end', 'genre', 'blurb', 'image'].join(',')];
  for (const s of sets) {
    lines.push([s.artist, name(s.poiId), msToZoned(s.startAt, timeZone).replace('T', ' '), msToZoned(s.endAt, timeZone).replace('T', ' '),
      s.genre ?? '', s.blurb ?? '', s.image ?? ''].map((v) => q(String(v))).join(','));
  }
  return `${lines.join('\n')}\n`;
}

/** Imported sets merged into the existing ones: "replace" swaps them all, "add" skips a set already there (same artist, stage and start). */
export function mergeSets(existing, imported, mode) {
  if (mode === 'replace') return imported.map((s) => ({ ...s }));
  const key = (s) => `${s.poiId}|${s.startAt}|${s.artist.toLowerCase()}`;
  const have = new Set(existing.map(key));
  const taken = new Set(existing.map((s) => s.id));
  const added = [];
  for (const s of imported) {
    if (have.has(key(s))) continue;
    let id = s.id, n = 2;
    while (taken.has(id)) id = `${s.id.slice(0, 38)}-${n++}`;
    taken.add(id);
    added.push({ ...s, id });
  }
  return [...existing, ...added];
}
