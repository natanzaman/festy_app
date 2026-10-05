// What MeshImageLayer draws, as plain data, so it can be tested without a browser.
// Mirrors the app renderer (FestivalOverlay): one affine for affine/similarity, one clipped affine per triangle for piecewise.

import { unproject, mapping } from './georef.js';

/**
 * Returns [{ clip: [{x,y}...] (image pixels), src: 3 image pixels, dst: 3 {lat,lng} }].
 * `src` -> `dst` is the exact affine that draws the `clip` region.
 */
export function meshPlan(g, width, height) {
  if (g.triangles.length > 0) {
    return g.triangles.map((t) => ({ clip: t.pixel, src: t.pixel, dst: t.map.map(unproject) }));
  }
  const corner = [{ x: 0, y: 0 }, { x: width, y: 0 }, { x: width, y: height }, { x: 0, y: height }];
  const src = [corner[0], corner[1], corner[3]];
  const dstMap = src.map((c) => ({ x: g.pixelToMap.a * c.x + g.pixelToMap.c * c.y + g.pixelToMap.tx,
                                   y: g.pixelToMap.b * c.x + g.pixelToMap.d * c.y + g.pixelToMap.ty }));
  return [{ clip: corner, src, dst: dstMap.map(unproject) }];
}

/** Grows a polygon outward by about `amount` px from its centroid so neighbouring triangles overlap and leave no hairline seam. */
export function inflate(points, amount) {
  const cx = points.reduce((s, p) => s + p.x, 0) / points.length;
  const cy = points.reduce((s, p) => s + p.y, 0) / points.length;
  return points.map((p) => {
    const dx = p.x - cx, dy = p.y - cy, len = Math.hypot(dx, dy);
    return len < 1e-9 ? p : { x: p.x + dx / len * amount, y: p.y + dy / len * amount };
  });
}

/** Canvas transform [a,b,c,d,e,f] taking the 3 source pixels to the 3 destination container points, or null if degenerate. */
export function canvasTransform(src, dstPoints) {
  const t = mapping(src, dstPoints);
  return t ? [t.a, t.b, t.c, t.d, t.tx, t.ty] : null;
}
