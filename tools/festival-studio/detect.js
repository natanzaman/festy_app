// Icon detection for the POIs tab. The OpenCV glue (loadOpenCV, detectRGBA) is thin; everything the tests can check
// without OpenCV (non-max suppression, legend exclusion, id numbering) is pure.

export const OPENCV_URL = 'https://docs.opencv.org/4.9.0/opencv.js';
export const SCALES = [0.8, 0.9, 1.0, 1.1, 1.25];
export const DEFAULT_THRESHOLD = 0.8;
/** Candidates below this are never kept, so moving the threshold slider up and down doesn't need another run. */
export const SCORE_FLOOR = 0.6;
/** Non-max suppression distance, as a fraction of the template's larger side. */
export const MIN_DIST_FACTOR = 0.6;
const MAX_RAW_CANDIDATES = 20000;

// MARK: Pure helpers

/**
 * Greedy non-max suppression: strongest first, and a candidate within `minDist` of a kept one is dropped.
 * Candidates are { cx, cy, score, ... } (centres in image pixels). Returns the kept ones, strongest first.
 */
export function nonMaxSuppression(cands, minDist) {
  const sorted = [...cands].sort((a, b) => b.score - a.score);
  const kept = [];
  const d2 = minDist * minDist;
  for (const c of sorted) {
    let clear = true;
    for (const k of kept) {
      const dx = k.cx - c.cx, dy = k.cy - c.cy;
      if (dx * dx + dy * dy < d2) { clear = false; break; }
    }
    if (clear) kept.push(c);
  }
  return kept;
}

/** True when the candidate's centre is inside `rect` ({x, y, w, h}); a missing rect contains nothing. */
export function insideRect(c, rect) {
  return !!rect && c.cx >= rect.x && c.cx <= rect.x + rect.w && c.cy >= rect.y && c.cy <= rect.y + rect.h;
}

/**
 * What the candidate list shows for a threshold: above it, outside the legend, and not already a POI.
 * `existing` is a list of { px, py } for POIs of the same kind.
 */
export function filterCandidates(cands, { threshold = DEFAULT_THRESHOLD, legendRect = null, existing = [], minDist = 0 }) {
  return cands.filter((c) => c.score >= threshold && !insideRect(c, legendRect)
    && !existing.some((p) => Math.hypot(p.px - c.cx, p.py - c.cy) < minDist));
}

/** The next free "<kind>-<n>" id, one past the highest number already used for that kind. */
export function nextPoiNumber(kindId, pois) {
  const re = new RegExp(`^${kindId.replace(/[^A-Za-z0-9_-]/g, '')}-(\\d+)$`);
  let max = 0;
  for (const p of pois) {
    const m = re.exec(p.id);
    if (m) max = Math.max(max, Number(m[1]));
  }
  return max + 1;
}

export const poiIdFor = (kindId, n) => `${kindId}-${n}`.slice(0, 40);

// MARK: OpenCV

let cvPromise = null;

/** Loads OpenCV.js (about 9 MB) the first time it is needed. Rejects with a readable message if the CDN is unreachable. */
export function loadOpenCV(url = OPENCV_URL) {
  if (cvPromise) return cvPromise;
  cvPromise = new Promise((resolve, reject) => {
    if (globalThis.cv?.Mat) { resolve(globalThis.cv); return; }
    const script = document.createElement('script');
    script.src = url;
    script.async = true;
    script.onerror = () => { cvPromise = null; reject(new Error(`Could not load OpenCV.js from ${url}. Check the network and try again.`)); };
    script.onload = () => {
      const cv = globalThis.cv;
      if (cv?.Mat) resolve(cv);
      else if (cv && typeof cv.then === 'function') cv.then((m) => { delete m.then; resolve(m); }, reject);
      else if (cv) cv.onRuntimeInitialized = () => resolve(globalThis.cv);
      else { cvPromise = null; reject(new Error('OpenCV.js loaded but did not define cv.')); }
    };
    document.head.append(script);
  });
  return cvPromise;
}

/**
 * Template matching at several scales. `image` and `template` are RGBA { data, width, height } (ImageData-like), so this
 * runs in a browser or in node with a Node build of OpenCV.js. Returns centre-based candidates above `floor`, after
 * non-max suppression: [{ cx, cy, score, w, h }].
 */
export function detectRGBA(cv, image, template, { scales = SCALES, floor = SCORE_FLOOR } = {}) {
  const mats = [];
  const track = (m) => { mats.push(m); return m; };
  try {
    const toRGB = (img) => {
      const rgba = track(cv.matFromArray(img.height, img.width, cv.CV_8UC4, img.data));
      const rgb = track(new cv.Mat());
      cv.cvtColor(rgba, rgb, cv.COLOR_RGBA2RGB);
      return rgb;
    };
    const src = toRGB(image);
    const tpl = toRGB(template);
    const raw = [];
    for (const s of scales) {
      const tw = Math.round(template.width * s), th = Math.round(template.height * s);
      if (tw < 8 || th < 8 || tw > image.width || th > image.height) continue;
      const scaled = track(new cv.Mat());
      cv.resize(tpl, scaled, new cv.Size(tw, th), 0, 0, s < 1 ? cv.INTER_AREA : cv.INTER_LINEAR);
      const result = track(new cv.Mat());
      cv.matchTemplate(src, scaled, result, cv.TM_CCOEFF_NORMED);
      const d = result.data32F, rw = result.cols;
      for (let i = 0; i < d.length; i++) {
        const score = d[i];
        // Flat regions give NaN or infinite scores; real matches are at most 1.
        if (score >= floor && score <= 1.0001) raw.push({ cx: (i % rw) + tw / 2, cy: Math.floor(i / rw) + th / 2, score, w: tw, h: th });
      }
    }
    raw.sort((a, b) => b.score - a.score);
    if (raw.length > MAX_RAW_CANDIDATES) raw.length = MAX_RAW_CANDIDATES;
    const minDist = MIN_DIST_FACTOR * Math.max(template.width, template.height);
    return nonMaxSuppression(raw, minDist);
  } finally {
    for (const m of mats) m.delete();
  }
}
