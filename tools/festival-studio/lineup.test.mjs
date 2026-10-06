import { test } from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { parseCsv, detectColumns, normalizeLocal, parseClock, matchStage, makeSetId, importLineup, setsToCsv, mergeSets } from './lineup.js';
import { msToZoned } from './meta.js';

const demo = JSON.parse(readFileSync(new URL('../../Festivals/demo-fest/festival.json', import.meta.url), 'utf8'));
const pois = demo.pois;
const TZ = 'America/Los_Angeles';
const base = { pois, timeZone: TZ, window: { startsAt: demo.startsAt, endsAt: demo.endsAt } };

test('csv: quotes, commas inside quotes, doubled quotes, line breaks, CRLF, BOM', () => {
  const text = '﻿artist,stage,note\r\n"Smith, John","Lands ""End""",x\r\n"two\nlines",b,c\r\n\r\n';
  assert.deepEqual(parseCsv(text), [['artist', 'stage', 'note'], ['Smith, John', 'Lands "End"', 'x'], ['two\nlines', 'b', 'c']]);
});

test('csv: semicolon and tab separators are detected', () => {
  assert.deepEqual(parseCsv('a;b;c\n1;2;3'), [['a', 'b', 'c'], ['1', '2', '3']]);
  assert.deepEqual(parseCsv('a\tb\n1\t2'), [['a', 'b'], ['1', '2']]);
  assert.deepEqual(parseCsv(''), []);
});

test('columns: a header names them in any order, otherwise the order is fixed', () => {
  const h = detectColumns(['Stage', 'Artist', 'Ends', 'Starts', 'Genre']);
  assert.equal(h.header, true);
  assert.deepEqual(h.map, { artist: 1, stage: 0, start: 3, end: 2, genre: 4 });
  const p = detectColumns(['Some Band', 'Sutro', '2027-08-06 18:00', '2027-08-06 19:00']);
  assert.equal(p.header, false);
  assert.equal(p.map.artist, 0); assert.equal(p.map.end, 3);
});

test('times: ISO, US date with AM/PM, 24 hour, bad values', () => {
  assert.equal(normalizeLocal('2027-08-06 18:30'), '2027-08-06T18:30');
  assert.equal(normalizeLocal('2027-08-06T18:30:00'), '2027-08-06T18:30');
  assert.equal(normalizeLocal('8/6/2027 6:30 PM'), '2027-08-06T18:30');
  assert.equal(normalizeLocal('8/6/2027 12:15 AM'), '2027-08-06T00:15');
  assert.equal(normalizeLocal('8/6/2027 12:15 PM'), '2027-08-06T12:15');
  assert.equal(normalizeLocal('2027-8-6 6:30pm'), '2027-08-06T18:30');
  for (const bad of ['', 'tonight', '2027-13-01 10:00', '2027-02-30 10:00', '2027-08-06 25:00', '8/6/2027 13:00 PM']) assert.equal(normalizeLocal(bad), null, bad);
  assert.deepEqual(parseClock('11:45 PM'), { h: 23, mi: 45 });
  assert.deepEqual(parseClock('00:30'), { h: 0, mi: 30 });
  assert.equal(parseClock('soon'), null);
});

test('stage names match case, accent and punctuation insensitively, by name or id', () => {
  assert.equal(matchStage('lands end', pois), 'main-stage');
  assert.equal(matchStage('  LANDS-END ', pois), 'main-stage');
  assert.equal(matchStage('twin peaks', pois), 'twin-peaks');
  assert.equal(matchStage('twin-peaks', pois), 'twin-peaks');
  assert.equal(matchStage('Outdoor Theatre', pois), null);
  assert.equal(matchStage('', pois), null);
});

test('set ids fit 40 characters, are valid ids and never repeat', () => {
  const taken = new Set();
  const a = makeSetId('main-stage', '2027-08-06T18:30', 'The Velvet Foxes', taken);
  assert.equal(a, 'main-stage-270806-1830-the-velvet-foxes');
  assert.ok(a.length <= 40);
  const b = makeSetId('main-stage', '2027-08-06T18:30', 'The Velvet Foxes', taken);
  assert.notEqual(a, b);
  assert.match(b, /^[A-Za-z0-9_-]{1,40}$/);
  const long = makeSetId('a-very-long-stage-poi-id-that-goes-on', '2027-08-06T18:30', 'An Extremely Long Artist Name That Will Not Fit', taken);
  assert.ok(long.length <= 40 && /^[A-Za-z0-9_-]+$/.test(long), long);
  assert.equal(makeSetId('s', '2027-08-06T18:30', '!!!', new Set()), 's-270806-1830-set');
});

test('import: a good file becomes sets with festival-local times (including a set past midnight and a time-only end)', () => {
  const csv = [
    'artist,stage,start,end,genre,blurb',
    'Velvet Foxes,Lands End,2027-08-06 20:00,2027-08-06 21:15,Indie,"Loud, then quiet"',
    'Night Owls,Twin Peaks,2027-08-06 23:30,00:45,,',
    '"Smith, John",sutro,8/7/2027 2:00 PM,8/7/2027 3:00 PM,,',
  ].join('\n');
  const r = importLineup(csv, base);
  assert.deepEqual(r.rows.map((x) => x.errors), [[], [], []]);
  assert.equal(r.sets.length, 3);
  const [a, b, c] = r.sets;
  assert.equal(a.poiId, 'main-stage');
  assert.equal(msToZoned(a.startAt, TZ), '2027-08-06T20:00');
  assert.equal(a.genre, 'Indie'); assert.equal(a.blurb, 'Loud, then quiet');
  assert.equal(msToZoned(b.endAt, TZ), '2027-08-07T00:45');          // the end rolled into the next day
  assert.ok(!('genre' in b) && !('blurb' in b));
  assert.equal(c.artist, 'Smith, John');
  assert.equal(msToZoned(c.startAt, TZ), '2027-08-07T14:00');
  assert.equal(new Set(r.sets.map((s) => s.id)).size, 3);
  assert.deepEqual(Object.keys(a), ['id', 'artist', 'poiId', 'startAt', 'endAt', 'genre', 'blurb']);
});

test('import: every kind of bad row is reported on its own line, and good rows still come through', () => {
  const csv = [
    'artist,stage,start,end',
    'Fine Band,Sutro,2027-08-06 18:00,2027-08-06 19:00',
    ',Sutro,2027-08-06 18:00,2027-08-06 19:00',
    'No Stage,,2027-08-06 18:00,2027-08-06 19:00',
    'Wrong Stage,Outdoor Theatre,2027-08-06 18:00,2027-08-06 19:00',
    'Bad Start,Sutro,tonight,2027-08-06 19:00',
    'No End,Sutro,2027-08-06 18:00,',
    'Backwards,Sutro,2027-08-06 19:00,2027-08-06 18:00',
    'Early Bird,Sutro,2027-08-01 10:00,2027-08-01 11:00',
  ].join('\n');
  const r = importLineup(csv, base);
  assert.equal(r.sets.length, 2);                        // Fine Band, and Early Bird (only warned about)
  const errs = r.rows.map((x) => x.errors.join('|'));
  assert.equal(errs[0], '');
  assert.match(errs[1], /no artist/);
  assert.match(errs[2], /no stage/);
  assert.match(errs[3], /no stage called "Outdoor Theatre"/);
  assert.match(errs[4], /can't read the start time/);
  assert.match(errs[5], /no end time/);
  assert.match(errs[6], /not after the start/);
  assert.deepEqual(r.rows[7].warnings, ['outside the festival dates']);
  assert.deepEqual(r.unmatchedStages, ['Outdoor Theatre']);
  assert.equal(r.rows[3].line, 5);                       // line numbers count the header
  // The mapping step: tell Studio what "Outdoor Theatre" means and it imports.
  const fixed = importLineup(csv, { ...base, stageMap: { 'Outdoor Theatre': 'sutro' } });
  assert.equal(fixed.sets.length, 3);
});

test('import: a file with no header uses the fixed column order; ids avoid ones already taken', () => {
  const csv = 'Velvet Foxes,Sutro,2027-08-06 18:00,2027-08-06 19:00\nVelvet Foxes,Sutro,2027-08-06 18:00,2027-08-06 19:00';
  const r = importLineup(csv, { ...base, takenIds: [] });
  assert.equal(r.sets.length, 2);
  assert.notEqual(r.sets[0].id, r.sets[1].id);
  assert.equal(importLineup('', base).sets.length, 0);
});

test('csv round trip: sets -> csv -> sets, for the demo lineup', () => {
  const csv = setsToCsv(demo.sets, pois, TZ);
  const r = importLineup(csv, base);
  assert.deepEqual(r.rows.filter((x) => x.errors.length > 0), []);
  const strip = (s) => ({ artist: s.artist, poiId: s.poiId, startAt: s.startAt, endAt: s.endAt, genre: s.genre, blurb: s.blurb });
  assert.deepEqual(r.sets.map(strip), demo.sets.map(strip));
});

test('merge: replace swaps everything; add skips duplicates and keeps ids unique', () => {
  const existing = [{ id: 'x', artist: 'A', poiId: 'sutro', startAt: 1, endAt: 2 }];
  const imported = [{ id: 'x', artist: 'B', poiId: 'sutro', startAt: 5, endAt: 6 }, { id: 'y', artist: 'a', poiId: 'sutro', startAt: 1, endAt: 2 }];
  assert.deepEqual(mergeSets(existing, imported, 'replace').map((s) => s.id), ['x', 'y']);
  const added = mergeSets(existing, imported, 'add');
  assert.equal(added.length, 2);                         // "a" at the same stage and time is a duplicate of "A"
  assert.equal(new Set(added.map((s) => s.id)).size, 2);
  assert.equal(added[1].artist, 'B');
});
