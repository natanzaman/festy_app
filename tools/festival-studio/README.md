# Festival Studio

Turns a published festival map into a validated bundle (`Festivals/<id>/festival.json`, one map image, `icons/`).
The format is section 4 of `plan.md`; the runbook is section 6.

**Status:** step 8a is done (the maths and the validator, with tests). The placement UI (8b) and icons, detection and export (8c) are still to come.

## What is here

| File | What it does |
| --- | --- |
| `georef.js` | Web Mercator, similarity / affine / piecewise (rubber-sheet) fitting, leave-one-out error. A line-for-line port of `Sources/FestyCore/Georeference.swift`. |
| `validate.js` | Every rule in plan.md section 4, with the same paths and messages as `FestivalValidator.swift`. Pure: you tell it what the bundle folder contains. |
| `georef.test.mjs` | Checks `georef.js` against `Tests/Fixtures/georef-cases.json`, the same frozen numbers the Swift tests use, so the two can't drift. |
| `validate.test.mjs` | Validates the bundled demos and mutates them to trigger each error kind. |

## Tests

```bash
node --test "tools/festival-studio/*.test.mjs"
```

(Newer Node versions need the quoted glob; a bare directory is treated as a module path.)

## Private maps

Copyrighted festival maps go in `tools/festival-studio/local/` and the bundles made from them in `Festivals/coachella-*/`.
Both are git-ignored. `swift test` still validates a local bundle on this machine, so keep it valid.
