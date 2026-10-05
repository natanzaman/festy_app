// Helper for detect.test.mjs: runs detectRGBA on a synthetic scene with the local OpenCV.js build and prints the result
// as JSON. Kept out of the test file because OpenCV.js spins when loaded inside node:test's process.
import { createRequire } from 'node:module';
import { detectRGBA } from './detect.js';

/** A deterministic noisy RGBA picture with a distinctive 24x24 glyph stamped at each centre. */
function scene(width, height, centres) {
  let seed = 12345;
  const rnd = () => { seed = (seed * 1103515245 + 12345) & 0x7fffffff; return seed / 0x7fffffff; };
  const data = new Uint8ClampedArray(width * height * 4);
  for (let i = 0; i < width * height; i++) {
    const v = 150 + Math.floor(rnd() * 40);
    data[i * 4] = v; data[i * 4 + 1] = v + 10; data[i * 4 + 2] = v - 10; data[i * 4 + 3] = 255;
  }
  const stamp = (cx, cy) => {
    for (let dy = -12; dy < 12; dy++) for (let dx = -12; dx < 12; dx++) {
      const r = Math.hypot(dx + 0.5, dy + 0.5);
      let c = null;
      if (r > 9 && r < 11.5) c = [20, 60, 200];
      else if (r <= 9 && (Math.abs(dx) < 2 || (dy > 0 && Math.abs(dy - dx) < 2))) c = [220, 30, 30];
      if (!c) continue;
      const i = ((cy + dy) * width + (cx + dx)) * 4;
      data[i] = c[0]; data[i + 1] = c[1]; data[i + 2] = c[2];
    }
  };
  for (const [x, y] of centres) stamp(x, y);
  return { data, width, height };
}

const cv0 = createRequire(import.meta.url)(new URL('./local/opencv-4.9.0.js', import.meta.url).pathname);
// The module is a thenable that resolves to itself; awaiting it directly never settles, so drop `then` first.
const cv = cv0.Mat ? cv0 : await new Promise((resolve) => cv0.then((m) => { delete m.then; resolve(m); }));
const centres = [[60, 50], [200, 80], [90, 170], [230, 190]];
const found = detectRGBA(cv, scene(300, 240, centres), scene(40, 40, [[20, 20]]));
console.log(JSON.stringify({ centres, found }));
process.exit(0);
