// Tests for the pure helpers in kinds.js and pois.js (the Leaflet and DOM parts are checked in the browser).

import { test } from 'node:test';
import assert from 'node:assert/strict';
import { normalizeRect, uniqueKindId, dominantTint, iconScale, newKind } from './kinds.js';
import { manualPoiId } from './pois.js';

test('normalizeRect orders corners, clamps to the image and rounds outwards', () => {
  const image = { width: 1000, height: 800 };
  assert.deepEqual(normalizeRect({ x: 50.4, y: 70.2 }, { x: 20.6, y: 10.9 }, image), { x: 20, y: 10, w: 31, h: 61 });
  assert.deepEqual(normalizeRect({ x: -30, y: -5 }, { x: 40, y: 20 }, image), { x: 0, y: 0, w: 40, h: 20 });
  assert.deepEqual(normalizeRect({ x: 990, y: 790 }, { x: 1200, y: 900 }, image), { x: 990, y: 790, w: 10, h: 10 });
});

test('kind ids are unique slugs within 35 characters', () => {
  const kinds = [{ id: 'water' }, { id: 'water-2' }];
  assert.equal(uniqueKindId('Water', kinds), 'water-3');
  assert.equal(uniqueKindId('Water', kinds, 'water'), 'water');   // a kind may keep its own id
  assert.equal(uniqueKindId('Food & Drink', kinds), 'food-drink');
  assert.equal(uniqueKindId('!!!', []), 'kind');
  assert.ok(uniqueKindId('x'.repeat(80), []).length <= 35);
  assert.match(newKind('Info Kiosk', { x: 0, y: 0, w: 5, h: 5 }, kinds, '#112233').id, /^info-kiosk$/);
});

test('dominantTint picks the icon colour, not a white glyph on it', () => {
  const size = 20, data = new Uint8ClampedArray(size * size * 4);
  for (let y = 0; y < size; y++) for (let x = 0; x < size; x++) {
    const i = (y * size + x) * 4;
    const glyph = Math.abs(x - 10) < 3 && Math.abs(y - 10) < 3;       // white square in the middle
    const disc = Math.hypot(x - 9.5, y - 9.5) < 8;
    const rgb = glyph ? [255, 255, 255] : disc ? [0x2d, 0x9c, 0xdb] : [0xc8, 0xe6, 0xb4];   // blue disc, green map outside
    data[i] = rgb[0]; data[i + 1] = rgb[1]; data[i + 2] = rgb[2]; data[i + 3] = 255;
  }
  assert.equal(dominantTint({ data, width: size, height: size }), '#2D9CDB');
  assert.equal(dominantTint({ data: new Uint8ClampedArray(16).fill(255), width: 2, height: 2 }), '#7B61FF');   // all white: fallback
});

test('icons are upscaled to at least 96 px on the long side, never shrunk', () => {
  assert.equal(iconScale(24, 24), 4);
  assert.equal(iconScale(48, 20), 2);
  assert.equal(iconScale(200, 100), 1);
});

test('hand-added POIs use their name as the id, else kind-n', () => {
  const pois = [{ id: 'main-stage' }, { id: 'water-1' }];
  assert.equal(manualPoiId('Sahara Tent', 'stage', pois), 'sahara-tent');
  assert.equal(manualPoiId('Main Stage', 'stage', pois), 'main-stage-2');
  assert.equal(manualPoiId('', 'water', pois), 'water-2');
  assert.match(manualPoiId('Ünïcode Fête!', 'stage', []), /^[A-Za-z0-9_-]{1,40}$/);
});
