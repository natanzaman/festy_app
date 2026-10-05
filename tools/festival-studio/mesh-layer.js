// Leaflet layers for Studio: MeshImageLayer (the festival picture on the ground, drawn the way the app draws it)
// and StreetLinesLayer (OpenStreetMap streets, on either pane). Both draw into one <canvas> that follows the map.
// Needs the global `L` (Leaflet from the CDN), so studio.js imports this only after Leaflet has loaded.

import { meshPlan, inflate, canvasTransform } from './mesh-plan.js';

const L = globalThis.L;

/** A canvas in the overlay pane that stays the size of the map and is redrawn on every move. Subclasses implement `draw(ctx, dpr)`. */
const CanvasLayer = L.Layer.extend({
  onAdd(map) {
    this._canvas = L.DomUtil.create('canvas', 'studio-canvas-layer');
    this._canvas.style.pointerEvents = 'none';
    this._canvas.style.opacity = this._opacity ?? 1;
    map.getPane('overlayPane').appendChild(this._canvas);
    map.on('move zoom viewreset resize', this.redraw, this);
    this.redraw();
  },

  onRemove(map) {
    map.off('move zoom viewreset resize', this.redraw, this);
    L.DomUtil.remove(this._canvas);
    this._canvas = null;
  },

  setOpacity(v) { this._opacity = v; if (this._canvas) this._canvas.style.opacity = v; },

  setVisible(on) { this._hidden = !on; if (this._canvas) this._canvas.style.display = on ? '' : 'none'; },

  redraw() {
    if (!this._map || !this._canvas) return;
    const size = this._map.getSize(), dpr = window.devicePixelRatio || 1;
    const c = this._canvas;
    if (c.width !== Math.round(size.x * dpr) || c.height !== Math.round(size.y * dpr)) {
      c.width = Math.round(size.x * dpr); c.height = Math.round(size.y * dpr);
      c.style.width = `${size.x}px`; c.style.height = `${size.y}px`;
    }
    // The pane moves with the map; park the canvas at the container's top-left so container points are canvas points.
    L.DomUtil.setPosition(c, this._map.containerPointToLayerPoint([0, 0]));
    const ctx = c.getContext('2d');
    ctx.setTransform(1, 0, 0, 1, 0, 0);
    ctx.clearRect(0, 0, c.width, c.height);
    if (!this._hidden) this.draw(ctx, dpr);
  },
});

/**
 * The map picture warped onto the ground: the single global affine for similarity/affine, or one clipped affine per
 * triangle for piecewise (the same algorithm as the app's renderer, so what you see here is what the app shows).
 * Clipping is inflated by 0.7 px so neighbouring triangles overlap instead of leaving hairline seams (plan.md section 7).
 */
export const MeshImageLayer = CanvasLayer.extend({
  initialize(image, width, height) {
    this._image = image;
    this._width = width;
    this._height = height;
    this._plan = [];
  },

  /** `g` is a georef.fit result, or null to show nothing. */
  setFit(g) {
    this._plan = g ? meshPlan(g, this._width, this._height) : [];
    this.redraw();
  },

  /** How many separate pieces the last fit is drawn in (1 for a global affine). */
  pieceCount() { return this._plan.length; },

  draw(ctx, dpr) {
    for (const item of this._plan) {
      const dst = item.dst.map((ll) => this._map.latLngToContainerPoint([ll.lat, ll.lng]));
      const m = canvasTransform(item.src, dst);
      if (!m) continue;
      const [a, b, c, d, e, f] = m;
      const clip = inflate(item.clip.map((p) => ({ x: a * p.x + c * p.y + e, y: b * p.x + d * p.y + f })), 0.7);

      // Only the part of the picture inside this piece needs drawing.
      const xs = item.clip.map((p) => p.x), ys = item.clip.map((p) => p.y);
      const sx = Math.max(0, Math.floor(Math.min(...xs)) - 2), sy = Math.max(0, Math.floor(Math.min(...ys)) - 2);
      const sw = Math.min(this._width, Math.ceil(Math.max(...xs)) + 2) - sx, sh = Math.min(this._height, Math.ceil(Math.max(...ys)) + 2) - sy;
      if (sw <= 0 || sh <= 0) continue;

      ctx.save();
      ctx.setTransform(dpr, 0, 0, dpr, 0, 0);
      ctx.beginPath();
      clip.forEach((p, i) => (i === 0 ? ctx.moveTo(p.x, p.y) : ctx.lineTo(p.x, p.y)));
      ctx.closePath();
      ctx.clip();
      ctx.setTransform(dpr * a, dpr * b, dpr * c, dpr * d, dpr * e, dpr * f);
      ctx.drawImage(this._image, sx, sy, sw, sh, sx, sy, sw, sh);
      ctx.restore();
    }
  },
});

/**
 * Street polylines. `toLatLng({lat, lng})` says where a street node sits on this pane (identity on the ground pane;
 * through the fit on the image pane). `clipBounds` (optional) is an [[south, west], [north, east]] in pane coordinates
 * that lines are cut to. Call `invalidate()` when the ways or the fit change.
 */
export const StreetLinesLayer = CanvasLayer.extend({
  initialize({ getWays, toLatLng, clipBounds = null, color = '#ffd400' }) {
    this._getWays = getWays;
    this._toLatLng = toLatLng;
    this._clipBounds = clipBounds;
    this._color = color;
    this._cache = null;
  },

  setClipBounds(b) { this._clipBounds = b; this.redraw(); },

  invalidate() { this._cache = null; this.redraw(); },

  wayCount() { return this._getWays().length; },

  _ensure() {
    if (this._cache) return;
    this._cache = this._getWays().map((w) => {
      const pts = w.pts.map((p) => this._toLatLng(p));
      let minLat = Infinity, maxLat = -Infinity, minLng = Infinity, maxLng = -Infinity;
      for (const p of pts) {
        minLat = Math.min(minLat, p[0]); maxLat = Math.max(maxLat, p[0]);
        minLng = Math.min(minLng, p[1]); maxLng = Math.max(maxLng, p[1]);
      }
      return { pts, minLat, maxLat, minLng, maxLng };
    });
  },

  draw(ctx, dpr) {
    this._ensure();
    const view = this._map.getBounds();
    const [vs, vw, vn, ve] = [view.getSouth(), view.getWest(), view.getNorth(), view.getEast()];
    ctx.save();
    ctx.setTransform(dpr, 0, 0, dpr, 0, 0);
    if (this._clipBounds) {
      const [[s, w], [n, e]] = this._clipBounds;
      const a = this._map.latLngToContainerPoint([n, w]), b = this._map.latLngToContainerPoint([s, e]);
      ctx.beginPath(); ctx.rect(a.x, a.y, b.x - a.x, b.y - a.y); ctx.clip();
    }
    ctx.lineJoin = 'round'; ctx.lineCap = 'round';
    const paths = new Path2D();
    for (const w of this._cache) {
      if (w.maxLat < vs || w.minLat > vn || w.maxLng < vw || w.minLng > ve) continue;
      w.pts.forEach((p, i) => {
        const c = this._map.latLngToContainerPoint(p);
        if (i === 0) paths.moveTo(c.x, c.y); else paths.lineTo(c.x, c.y);
      });
    }
    // A dark halo first so the yellow reads on both satellite imagery and the printed map.
    ctx.strokeStyle = 'rgba(0,0,0,0.55)'; ctx.lineWidth = 3; ctx.stroke(paths);
    ctx.strokeStyle = this._color; ctx.lineWidth = 1.4; ctx.stroke(paths);
    ctx.restore();
  },
});
