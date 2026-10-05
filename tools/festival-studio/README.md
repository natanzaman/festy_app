# Festival Studio

Turns a published festival map into a validated bundle (`Festivals/<id>/festival.json`, one map image, `icons/`).
The format is section 4 of `plan.md`; the runbook is section 6.

**Status (2026-10-05):** steps 8a (maths, validator) and 8b (placement UI: Meta and Control points tabs) are done. Still to build: icons, detection and export (**8c**: `detect.js`, Kinds, POIs and export tabs, the Coachella bundle).
The full spec is Phase 8 in `plan.md`; the **"Phase 8 status and handoff"** subsection there is the place to resume from (decisions, per-step scope, environment checks, how to move machines).

## Run

```bash
cd tools/festival-studio && python3 -m http.server 8765   # then open http://localhost:8765 in Chrome
```

Studio is plain ES modules with no build step. Libraries come from CDNs: Leaflet 1.9.4, pdf.js, JSZip (cdnjs) and OpenCV.js **4.9.0** (`docs.opencv.org/4.9.0/opencv.js`; the `4.10.0` path is a 404). Ground imagery is Esri World Imagery; streets come from Overpass (curl needs a `User-Agent` header, browsers send their own).

## What is here

| File | What it does |
| --- | --- |
| `georef.js` | Web Mercator, similarity / affine / piecewise (rubber-sheet) fitting, leave-one-out error. A line-for-line port of `Sources/FestyCore/Georeference.swift`. |
| `validate.js` | Every rule in plan.md section 4, with the same paths and messages as `FestivalValidator.swift`. Pure: you tell it what the bundle folder contains. |
| `index.html`, `studio.js` | The placement UI: two Leaflet panes, Meta and Control points tabs, autosave. `groundPosition()` is the one place a control point's lat/lng comes from. |
| `streets.js` | Overpass fetch (debounced, cached), street lines, intersections and snapping. |
| `mesh-layer.js`, `mesh-plan.js` | `MeshImageLayer` (live warped preview) and the street-line layer; the pure triangle maths. |
| `meta.js` | Slug, time zone and lat,lng helpers. |
| `georef.test.mjs` | Checks `georef.js` against `Tests/Fixtures/georef-cases.json`, the same frozen numbers the Swift tests use, so the two can't drift. |
| `studio.test.mjs` | The pure parts of the UI: meta helpers, mesh plan, streets parsing, snapping and the fetch service. |
| `validate.test.mjs` | Validates the bundled demos and mutates them to trigger each error kind. |

## Tests

```bash
node --test "tools/festival-studio/*.test.mjs"
```

(Newer Node versions need the quoted glob; a bare directory is treated as a module path.)

## Private maps

Copyrighted festival maps go in `tools/festival-studio/local/` and the bundles made from them in `Festivals/coachella-*/`.
Both are git-ignored. `swift test` still validates a local bundle on this machine, so keep it valid.

Files that live only on the original machine (copy them by hand when you move): `local/coachella-full.jpg` (1080×1350, the overlay) and `local/coachella-venue.jpg` (399×501, a later second layer).
Without them you can still build and test 8b against `Festivals/demo-fest/map.png` and `demo-fest-bent/map.png`.
