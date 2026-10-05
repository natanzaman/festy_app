// Tests for detect.js. The pure parts always run; the OpenCV test runs only when tools/festival-studio/local/opencv-4.9.0.js
// exists (it is the same file the browser loads from docs.opencv.org, kept out of git because it is 10 MB).

import { test } from 'node:test';
import assert from 'node:assert/strict';
import { existsSync } from 'node:fs';
import { execFileSync } from 'node:child_process';
import {
  nonMaxSuppression, insideRect, filterCandidates, nextPoiNumber, poiIdFor, DEFAULT_THRESHOLD,
} from './detect.js';

test('non-max suppression keeps the strongest of a cluster', () => {
  const cands = [
    { cx: 100, cy: 100, score: 0.90 }, { cx: 103, cy: 101, score: 0.95 }, { cx: 98, cy: 99, score: 0.85 },
    { cx: 300, cy: 100, score: 0.82 }, { cx: 100, cy: 160, score: 0.81 },
  ];
  const kept = nonMaxSuppression(cands, 30);
  assert.deepEqual(kept.map((c) => c.score), [0.95, 0.82, 0.81]);
  assert.deepEqual(nonMaxSuppression([], 30), []);
  // The distance is strict: candidates exactly minDist apart are both kept.
  assert.equal(nonMaxSuppression([{ cx: 0, cy: 0, score: 1 }, { cx: 30, cy: 0, score: 0.9 }], 30).length, 2);
});

test('legend exclusion uses the candidate centre', () => {
  const legend = { x: 100, y: 100, w: 50, h: 40 };
  assert.equal(insideRect({ cx: 120, cy: 120 }, legend), true);
  assert.equal(insideRect({ cx: 99, cy: 120 }, legend), false);
  assert.equal(insideRect({ cx: 150, cy: 140 }, legend), true);
  assert.equal(insideRect({ cx: 120, cy: 120 }, null), false);
});

test('filterCandidates applies threshold, legend and existing POIs', () => {
  const cands = [
    { cx: 10, cy: 10, score: 0.95 }, { cx: 500, cy: 500, score: 0.79 }, { cx: 120, cy: 120, score: 0.99 }, { cx: 300, cy: 300, score: 0.85 },
  ];
  const legend = { x: 100, y: 100, w: 50, h: 50 };
  assert.deepEqual(filterCandidates(cands, { legendRect: legend }).map((c) => c.cx), [10, 300]);
  assert.deepEqual(filterCandidates(cands, { threshold: 0.8, legendRect: legend, existing: [{ px: 302, py: 299 }], minDist: 20 }).map((c) => c.cx), [10]);
  assert.equal(filterCandidates(cands, { threshold: 0.5 }).length, 4);
  assert.equal(DEFAULT_THRESHOLD, 0.8);
});

test('POI numbering continues after the highest number for that kind', () => {
  const pois = [{ id: 'water-1' }, { id: 'water-7' }, { id: 'water-lily-9' }, { id: 'food-3' }, { id: 'main-stage' }];
  assert.equal(nextPoiNumber('water', pois), 8);
  assert.equal(nextPoiNumber('food', pois), 4);
  assert.equal(nextPoiNumber('stage', pois), 1);
  assert.equal(poiIdFor('water', 8), 'water-8');
  assert.match(poiIdFor('x'.repeat(40), 12), /^[A-Za-z0-9_-]{1,40}$/);
});

// MARK: OpenCV (optional)

const cvPath = new URL('./local/opencv-4.9.0.js', import.meta.url);

// OpenCV.js misbehaves inside node:test's process (it spins), so the real matching runs in a child process
// (detect-cv-check.mjs) that prints what it found.
test('detectRGBA finds every stamped glyph and nothing else', { skip: !existsSync(cvPath) && 'local/opencv-4.9.0.js not present' }, () => {
  const out = JSON.parse(execFileSync(process.execPath, [new URL('./detect-cv-check.mjs', import.meta.url).pathname], { encoding: 'utf8', timeout: 90_000 }));
  const hits = out.found.filter((c) => c.score >= DEFAULT_THRESHOLD);
  assert.equal(hits.length, out.centres.length, JSON.stringify(hits));
  for (const [x, y] of out.centres) {
    assert.ok(hits.some((c) => Math.hypot(c.cx - x, c.cy - y) <= 2), `no match near ${x},${y}`);
  }
  // A legend rectangle around one glyph drops exactly that one.
  const kept = filterCandidates(hits, { legendRect: { x: 70, y: 150, w: 40, h: 40 } });
  assert.equal(kept.length, out.centres.length - 1);
});
