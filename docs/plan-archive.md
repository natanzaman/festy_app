# Festy plan archive

Moved verbatim from plan.md on 2026-10-15 (agent-setup B7, F-4): finished Phases 0 to 8 and the Progress log entries before 2026-10-14. Headings unchanged. The live roadmap is plan.md.

## 5. Phases (archived: Phases 0 to 8)

### Phase 0: Safety net, conventions, headless demo launch (S)

- [x] **Set up git.**
  - `git init`.
  - Check `.gitignore` already covers `.build/`, `DerivedData/`, `xcuserdata/`, `App/GoogleService-Info.plist` and `rules/node_modules/`.
  - Add `build/` and `.DS_Store` if missing.
  - First commit: "Baseline before festival map work".
- [x] **Create `CLAUDE.md`** at the root. Keep it under about 60 lines, with:
  - **Layout:** the summary from section 2.
  - **Commands:**
    - Core tests: `swift test`.
    - Regenerate the project: `xcodegen generate`. Run it after any `project.yml` change or after adding files under `App/` or `Festivals/`. Install it with `brew install xcodegen` if missing.
    - Build for simulator: `xcodebuild -project Festy.xcodeproj -scheme Festy -destination 'platform=iOS Simulator,name=<an available iPhone>' -derivedDataPath build/DerivedData build`. Get device names from `xcrun simctl list devices available`.
    - Rules tests: `cd rules && npm test`.
  - **Conventions:** from section 2.
  - A note: "plan.md is the roadmap; update its Progress log."
- [x] **Add a mock launch flag.** In `FestyApp.makeStore()`, if `ProcessInfo.processInfo.arguments.contains("-mock")`, return `MockLocationStore()` even when the plist exists.
- [x] **Add a headless demo crew.** In `CrewModel.didSignIn`, if the `-mockCrew` argument is present, the store is the mock, and `myCrew` is nil, auto-create a crew named "Demo crew". This makes the map screen reachable with no taps, so the agent can take screenshots.
- [x] **Add a simulator recipe to `CLAUDE.md`:**
  ```
  xcrun simctl boot "<iPhone name>" || true
  xcrun simctl install booted build/DerivedData/Build/Products/Debug-iphonesimulator/Festy.app
  xcrun simctl privacy booted grant location com.enzee.festy
  xcrun simctl location booted set 37.7694,-122.4862
  xcrun simctl launch booted com.enzee.festy -mock -mockCrew
  sleep 6 && xcrun simctl io booted screenshot /tmp/festy.png   # then view the PNG
  ```

**Verify:** `swift test` passes; the app builds; the recipe above produces a screenshot of the map with Ava, Milo and Zoe; committed.

---

### Phase 1: Geo math in FestyCore (S)

New file `Sources/FestyCore/Georeference.swift`. **Imports: Foundation and CoreLocation only (no MapKit in core).**

```swift
/// Web Mercator in MapKit's MKMapPoint units: the world is 2^28 points square, x east, y south.
public struct MapPoint: Equatable, Sendable { public var x: Double; public var y: Double }

public enum WebMercator {
    public static let worldSize: Double = 268_435_456
    public static func project(_ c: CLLocationCoordinate2D) -> MapPoint {
        let x = (c.longitude + 180) / 360 * worldSize
        let s = sin(c.latitude * .pi / 180)
        let y = (0.5 - log((1 + s) / (1 - s)) / (4 * .pi)) * worldSize
        return MapPoint(x: x, y: y)
    }
    public static func unproject(_ p: MapPoint) -> CLLocationCoordinate2D {
        let lng = p.x / worldSize * 360 - 180
        let lat = atan(sinh(.pi * (1 - 2 * p.y / worldSize))) * 180 / .pi
        return CLLocationCoordinate2D(latitude: lat, longitude: lng)
    }
    /// Same as MKMetersPerMapPointAtLatitude.
    public static func metersPerPoint(atLatitude lat: Double) -> Double {
        2 * .pi * 6_378_137 / worldSize * cos(lat * .pi / 180)
    }
}

/// x' = a·x + c·y + tx ; y' = b·x + d·y + ty  (CGAffineTransform's convention, so it converts 1:1)
public struct Affine2D: Equatable, Sendable {
    public var a, b, c, d, tx, ty: Double
    public func apply(_ x: Double, _ y: Double) -> (x: Double, y: Double)
    public var determinant: Double { a * d - b * c }
    public func inverted() -> Affine2D?      // nil when |det| < 1e-12
}

public enum GeoModel: String, Codable, Sendable { case similarity, affine, piecewise }

public struct ControlPoint: Codable, Equatable, Sendable, Identifiable {
    public var id: String; public var px: Double; public var py: Double
    public var lat: Double; public var lng: Double; public var note: String?
}

public enum GeoreferenceError: Error, Equatable, Sendable {
    case notEnoughPoints(needed: Int, got: Int), degenerate, mirrored, folded(controlPointIds: [String])
}

/// One triangle of the rubber sheet: pixel triangle -> map triangle, as an exact affine.
public struct GeoTriangle: Equatable, Sendable {
    public let pixel: [(x: Double, y: Double)]     // 3 vertices (make Equatable by hand)
    public let map: [MapPoint]                     // the same 3 vertices on the ground
    public let pixelToMap: Affine2D
    public let mapToPixel: Affine2D
}

public struct Georeference: Equatable, Sendable {
    public let model: GeoModel
    public let pixelToMap: Affine2D          // global least-squares fit (used by every model, and outside the mesh)
    public let mapToPixel: Affine2D
    public let triangles: [GeoTriangle]       // empty unless model == .piecewise
    public let residualsMeters: [String: Double]   // fit error at each point (always ~0 for piecewise)
    /// Honest accuracy: for each point, re-fit without it and measure how far off it lands. Missing when too few points remain.
    public let leaveOneOutMeters: [String: Double]
    public let leaveOneOutRmsMeters: Double?
    public static func fit(_ points: [ControlPoint], model: GeoModel, imageSize: (width: Double, height: Double)) throws -> Georeference
    public func mapPoint(px: Double, py: Double) -> MapPoint          // triangle containing the pixel, else global affine
    public func coordinate(px: Double, py: Double) -> CLLocationCoordinate2D
    public func pixel(for c: CLLocationCoordinate2D) -> (x: Double, y: Double)   // triangle containing the map point, else global inverse
    /// Image corners on the ground: top-left, top-right, bottom-right, bottom-left.
    public func corners(width: Double, height: Double) -> [CLLocationCoordinate2D]
}

public extension Affine2D {
    /// The exact affine taking three source points to three destination points (nil if the source is degenerate).
    static func mapping(from s: [(x: Double, y: Double)], to d: [(x: Double, y: Double)]) -> Affine2D?
}
```

**Fit algorithm.** Implement exactly this; the JS port (Phase 8) mirrors it line for line.
1. Project each control point to a MapPoint `(x, y)`, keeping its pixel `(u, v) = (px, py)`.
2. **Centre both sets.** Subtract the means `ū, v̄, x̄, ȳ`. Without this, MapPoint values around 1e8 lose precision in the sums. Then accumulate `Suu = Σu'², Suv = Σu'v', Svv = Σv'², Sux = Σu'x', Svx = Σv'x', Suy = Σu'y', Svy = Σv'y'`.
3. **Affine** (needs n ≥ 3):
   - `det = Suu·Svv − Suv²`. If `det <= 1e-9·(Suu+Svv)²`, throw `.degenerate` (the points are collinear).
   - `a = (Svv·Sux − Suv·Svx)/det`, `c = (Suu·Svx − Suv·Sux)/det`
   - `b = (Svv·Suy − Suv·Svy)/det`, `d = (Suu·Svy − Suv·Suy)/det`
4. **Similarity** (needs n ≥ 2):
   - `s2 = Suu + Svv`. If `s2 == 0`, throw `.degenerate`.
   - `a = (Sux + Svy)/s2`, `b = (Suy − Svx)/s2`, `c = −b`, `d = a`.
5. **Translation:** `tx = x̄ − a·ū − c·v̄`, `ty = ȳ − b·ū − d·v̄`.
6. If `determinant < 0`, throw `.mirrored`. Pixel y and Mercator y both point down, so a real map never mirrors.
7. **Residuals:** `hypot(predicted − actual)` in map points × `metersPerPoint(atLatitude: point.lat)`. `rms = sqrt(mean(r²))`.
8. **Piecewise (rubber sheet; needs n ≥ 6):**
   1. Fit the global affine `A` over all points, as in step 3.
   2. Add the 4 image corners `(0,0)`, `(w,0)`, `(w,h)`, `(0,h)` as extra vertices with targets `A(corner)`, so the mesh covers the whole image. Skip a corner if a control point already lies within 1 px of it.
   3. Triangulate the vertices **in pixel space** with Bowyer–Watson Delaunay: a plain O(n²) version is fine for n ≤ 60. Use a super-triangle, then remove the triangles that touch it.
   4. For each triangle, `pixelToMap = Affine2D.mapping(from: pixel triangle, to: map triangle)`, plus its inverse.
   5. **Fold check:** the signed area of the pixel triangle and of the map triangle must have the same sign (both spaces are y-down). If they don't, throw `.folded` with the ids of that triangle's control points.
   6. **Lookup:** find the containing triangle by barycentric test (ε = 1e-9). Outside every triangle (only possible beyond the image), use `A`. `pixel(for:)` does the same in map space with the inverse affines.
9. **Leave-one-out**, for every model: for each point `i`, fit the same model on the others and predict `i`. For piecewise with fewer than 6 points left, fall back to affine for that one prediction. The error is `hypot(predicted − actual) × metersPerPoint`. Skip `i` when the remaining points are below the model's minimum. `leaveOneOutRmsMeters` is the RMS of what was computed, or nil if nothing was.

**Shared fixture** at `Tests/Fixtures/georef-cases.json`. Generate its expected numbers once with the Swift implementation and freeze them. It holds about 6 cases:
- exact affine, 3 points
- noisy affine, 6 points
- similarity, 2 points
- collinear (expect an error)
- piecewise, 8 points on a deliberately bent map
- piecewise with two points swapped (expect `folded`)

Each case has `points`, `model`, `imageSize` and `expected: {a,b,c,d,tx,ty, rms, leaveOneOutRms, triangles?, samples?}` or `error`:
- `triangles` is a list of vertex-index triples, each triple sorted and the list sorted.
- `samples` is about 10 `{px, py, x, y}` mapped points.

Avoid 4 points exactly on one circle in the fixtures: Delaunay ties could triangulate differently in JS. Read it from tests through `#filePath`:

```swift
enum RepoPaths { static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent() }
```

**Tests** (a new `GeoreferenceTests` class):
- Mercator round trip within 1e-9° at several latitudes.
- Inside `#if canImport(MapKit)`, `project` matches `MKMapPoint(coord)` within 1e-6 relative, and `metersPerPoint` matches `MKMetersPerMapPointAtLatitude` within 0.1%.
- A synthetic 12°-rotated, 0.25 m/px map near `37.7694, -122.4862` recovers its transform, with rms < 0.05 m for both models.
- Similarity with 2 points works.
- Collinear throws `.degenerate`.
- Mirrored throws `.mirrored`.
- `pixel(for: coordinate(px, py))` round-trips within 1e-6 px, for all three models.
- **Piecewise:**
  - Every control point maps exactly (< 1e-6 m).
  - On a synthetic map that is affine plus a smooth bend (for example, x pushed by 30 m × sin(πy/h)), piecewise's leave-one-out RMS beats affine's.
  - The mesh covers the image: random pixels inside the image always hit a triangle.
  - Swapping two points throws `.folded`.
- **Leave-one-out:** with 3 points, affine returns `nil` for `leaveOneOutRmsMeters`. On exact synthetic data it is ≈ 0 for affine.
- Every case in the fixture file matches within 1e-6 relative.

**Verify:** `swift test` passes.

---

### Phase 2: Festival bundle model, loader, validator, PlaceRef, demo festival (M)

**Part A: `Sources/FestyCore/Festival.swift`**

These types mirror section 4: `FestivalManifest`, `FestivalOverlaySpec`, `FestivalKind` (with `enum Priority: String { required, high, low }`), `FestivalPOI`, `FestivalSet`.

```swift
public struct ResolvedPOI: Equatable, Sendable, Identifiable {
    public let poi: FestivalPOI; public let coordinate: CLLocationCoordinate2D   // add Equatable via lat/lng
    public let kind: FestivalKind; public var id: String { poi.id }
    public var surveyed: Bool { poi.lat != nil }
}

public struct Festival: Sendable {
    public let manifest: FestivalManifest
    public let directory: URL                      // bundle folder; icon/image paths resolve against it
    public let georef: Georeference
    public let pois: [String: ResolvedPOI]         // by poi id
    public var id: String { manifest.id }
    public static func load(from directory: URL) throws -> Festival   // decodes, fits, resolves; throws FestivalError
    public func kind(_ id: String) -> FestivalKind?
    public func ref(_ poiId: String) -> PlaceRef { .poi(eventId: id, poiId: poiId) }
    public func poi(for ref: PlaceRef) -> ResolvedPOI?
    public var bounds: (north: Double, south: Double, east: Double, west: Double)   // from overlay corners ∪ POIs
    public func nearest(kind: String, to c: CLLocationCoordinate2D, limit: Int = 1) -> [ResolvedPOI]
    public func arrivalRadius(for poi: ResolvedPOI) -> Double   // kind.arrivalRadius ?? Arrival.radiusMeters
    /// DEBUG aid: moves the whole festival so its centre sits at `center`, keeping metre offsets. Not persisted.
    public func relocated(to center: CLLocationCoordinate2D) throws -> Festival
}

public struct FestivalSummary: Equatable, Sendable, Identifiable { id, name, version, startsAt, endsAt, directory }
public enum FestivalCatalog {
    /// Every subfolder of `root` containing festival.json, sorted by startsAt. Unreadable bundles are skipped (and logged).
    public static func scan(_ root: URL) -> [FestivalSummary]
}
```

- **`relocated`.** For every control point and every surveyed POI: take the east/north metre offset from the old centre (`dN = Δlat·111_320`, `dE = Δlng·111_320·cos(lat₀)`), re-apply it at the new centre, then re-fit. Pixel-only POIs follow automatically.
- **Decoding.** Use `JSONDecoder` with plain keys.

**Part B: `Sources/FestyCore/FestivalValidator.swift`**

```swift
public struct FestivalIssue: Equatable, Sendable { public enum Severity: Sendable { case error, warning }; severity; message; path }
public enum FestivalValidator { public static func validate(directory: URL) -> [FestivalIssue] }
```

It implements every rule in section 4. Read image pixel size with `ImageIO` (`CGImageSourceCopyPropertiesAtIndex`, `kCGImagePropertyPixelWidth`/`Height`); ImageIO is available on macOS and iOS. `Festival.load` throws on the first **error**; the validator collects them all.

**Part C: `Sources/FestyCore/PlaceRef.swift`**

```swift
/// Anything the crew can go to, plan around or meet at. String form matches intents/$gid/$ref keys.
public enum PlaceRef: Hashable, Sendable {
    case pin(String)
    case poi(eventId: String, poiId: String)
    public init?(_ string: String)    // parses "pin:<id>" / "poi:<eid>:<pid>", ids must match ^[A-Za-z0-9_-]{1,40}$
    public var string: String
    public var pinId: String? { if case .pin(let id) = self { id } else { nil } }
}
```

- Re-implement `Pin.ref(_:)` as `PlaceRef.pin(id).string`, keeping the old API.
- Add `TimelineEntry.place: PlaceRef?`, parsed from `item.targetRef`. Keep `pinId` working.

**Part D: demo festival generator** (`tools/make-demo-festival.swift`, a single-file `#!/usr/bin/env swift` script using AppKit, run on the Mac)

- **Image.** Draw a 2400×1600 px stylized map:
  - a green field with paths
  - 3 stages as labelled blocks: "Lands End", "Twin Peaks", "Sutro"
  - 6 water icons (blue drop in a circle)
  - 4 toilet icons (grey "WC" square)
  - 2 medical icons (red cross)
  - 5 food icons (orange fork)
  - 2 entrances
  - a **legend box** in the bottom-right with one of each icon and its label
  - a compass "N ↑" and an asymmetric title in the top-left, so a flipped or mirrored render is obvious
- **Streets.** Around the field, draw a few named streets at the edges (for example "Kennedy Dr", "Middle Dr", "Chain of Lakes Dr", at their rough real places), like a real published site map. Their intersections are the control points, so the demo practises the real workflow.
- **Ground truth.** 0.25 m per pixel (600 × 400 m), rotated **12° clockwise**, centred on `37.7694, -122.4862`. Convert metres to lat/lng with `lat = lat₀ + dN/111_320` and `lng = lng₀ + dE/(111_320·cos lat₀)`.
- **Second bundle.** Also write `Festivals/demo-fest-bent/` (id `demo-fest-bent`, its own `map.png`, `icons/` and `festival.json`), plus truth positions in `Tests/Fixtures/demo-fest-bent-truth.json`. It is the same drawing, but the right third is squeezed by about 8% to mimic an artist's distortion, uses `model: "piecewise"` with 8 intersection points, and has truth positions so tests can show piecewise lands within 2 m where affine misses by more than 10 m.
- **Output.** Write `Festivals/demo-fest/`:
  - `map.png`
  - `icons/<kind>.png`, rendered from the same drawing code at 3× (96 px)
  - `festival.json` with 4 control points near the image corners and one at the main stage, `model: "affine"`, every POI with `px`/`py` only, except one medical POI given surveyed `lat`/`lng` 10 m off its true spot (this exercises surveyed handling)
  - dates spanning 3 days next August
- **Leave the legend out of the POI list.** The legend icons are not POIs. This also matters as the template-matching exclusion case in Phase 8.
- **Commit the generated folder.** It's small, and tests need it.

**Part E: tests** (new classes `FestivalBundleTests` and `PlaceRefTests`)
- **`testEveryBundledFestivalIsValid`.** Scan `RepoPaths.root/Festivals`; fail on any `.error`; print warnings. *This is how every future festival gets checked automatically.*
- Bent demo: every POI within 2 m of its truth position under piecewise; affine on the same points misses at least one by more than 10 m.
- Demo: rms < 0.5 m, 22 POIs, `nearest(kind: "water", to: <a known point>)` returns the expected id, and `relocated` keeps every POI-to-POI distance within 0.5 m.
- `PlaceRef` round-trips; rejects `"poi:a.b:c"`, `"pin:"`, a 41-character id and `"foo:x"`.
- Validator catches each error kind. Use small temp-directory bundles built in the test.

**Verify:** `swift tools/make-demo-festival.swift` regenerates the same output; `swift test` passes; commit.

---

### Phase 3: Move the map to MKMapView with no feature change (L, start in plan mode)

Replace the SwiftUI `Map` inside `CrewMapView` with a `UIViewRepresentable`. **Nothing else about the app changes in this phase.** Festival work starts in Phase 4.

**New files in `App/Map/`.** XcodeGen picks up subfolders of `App/`; run `xcodegen generate`.

1. **`MapSnapshot.swift`: value inputs, `Equatable`.**
   ```swift
   struct MapSnapshot: Equatable {
       struct Friend: Equatable { uid, lat, lng, name, colorHex, state: MarkerState, accuracy: Double? }
       struct Place: Equatable { ref: String; lat, lng; title; style: PlaceStyle; attending: Int; displayPriority: Float; anchor: Anchor }
       enum PlaceStyle: Equatable { case crewPin(symbol: String, meetup: Bool) /* Phase 5 adds .venue */ }
       var friends: [Friend]; var places: [Place]
       var route: [Coordinate]?            // me -> target
       var myHeading: Double?              // for the cone
   }
   ```
   Pitfall: `CLLocationCoordinate2D` isn't `Equatable`, so store `lat`/`lng` doubles (or a tiny `Coordinate` struct).

   `CrewMapView` builds the snapshot inside the existing `TimelineView(.periodic(by: 15))` from `model.pins`, `model.locations`, `model.profiles`, `model.people(for:)`, `MarkerState.of` and the route. The snapshot approach (rather than reading the `@Observable` model inside UIKit) makes updates explicit and diffable.
2. **`MapController.swift`: imperative camera commands** (replaces `MapCameraPosition`).
   ```swift
   @MainActor final class MapController {
       weak var mapView: MKMapView?
       func setFollow(headingUp: Bool)              // .followWithHeading / .follow
       func show(_ rect: MKMapRect, edgePadding: UIEdgeInsets)
       var cameraHeading: Double { mapView?.camera.heading ?? 0 }
   }
   ```
3. **`FestyMapView.swift`: the representable and its `Coordinator: NSObject, MKMapViewDelegate`.**
   - Inputs: `snapshot`, `controller`, `onSelectFriend(String)`, `onSelectPlace(String /*ref*/)`, `onLongPress(CLLocationCoordinate2D)`.
   - `makeUIView`:
     - `showsUserLocation = true`, `showsCompass = true`, `userTrackingMode = .follow`
     - register reuse ids
     - add a `UILongPressGestureRecognizer` (`minimumPressDuration = 0.6`); on `.began`, use `map.convert(point, toCoordinateFrom: map)`
     - put an `MKUserTrackingButton` in the bottom-left (it replaces `MapUserLocationButton`)
   - `updateUIView`: `context.coordinator.apply(snapshot, to: map)`.
   - **Diffing.** Keep dictionaries `friends: [uid: FriendAnnotation]` and `places: [ref: PlaceAnnotation]`. Add new ones, remove gone ones, update the others in place:
     - Annotation classes are `NSObject, MKAnnotation`, with `@objc dynamic var coordinate` so moves animate. Set it inside `UIView.animate(withDuration: 0.3)`.
     - When an item's display data changes, reconfigure its view: `map.view(for: annotation) as? HostedAnnotationView`.
   - **Accuracy circles.** Keep one `MKCircle` per live friend with an accuracy. Replace it only when the centre moves more than 1 m or the radius changes by more than 1 m. Render with `MKCircleRenderer`, filled with the friend colour at 0.15 alpha.
   - **Route.** Draw an `MKPolyline` with `MKPolylineRenderer`: blue, 4 pt line, round caps, `lineDashPattern = [8, 8]`.
   - **Selection.** In `mapView(_:didSelect annotation:)`, call the callback, then `deselectAnnotation(…, animated: false)`. Ignore `MKUserLocation`.
   - **Heading cone.** Use a `MeHeadingAnnotation` that tracks `map.userLocation.coordinate`. Its view hosts the existing `HeadingCone(angle: 0)` and is rotated with UIKit (`hostView.transform = CGAffineTransform(rotationAngle: (myHeading − map.camera.heading)·π/180)`). Re-apply the rotation in `mapViewDidChangeVisibleRegion` and whenever `myHeading` changes. Use `zPriority = .min` so it sits under the blue dot, and `isEnabled = false`.
4. **`HostedAnnotationView.swift`: SwiftUI content inside an `MKAnnotationView`.**
   ```swift
   final class HostedAnnotationView: MKAnnotationView {
       private var host: UIHostingController<AnyView>?
       enum Anchor { case center, bottom }
       func show<V: View>(_ content: V, anchor: Anchor) {
           if let host { host.rootView = AnyView(content) } else {
               let h = UIHostingController(rootView: AnyView(content)); h.view.backgroundColor = .clear
               addSubview(h.view); host = h
           }
           let size = host!.sizeThatFits(in: CGSize(width: 240, height: 240))
           frame.size = size; host!.view.frame = CGRect(origin: .zero, size: size)
           centerOffset = anchor == .bottom ? CGPoint(x: 0, y: -size.height / 2) : .zero
       }
       override func prepareForReuse() { super.prepareForReuse() /* keep host; content is replaced on next show */ }
   }
   ```
   - Friends use `FriendMarker` (centred), with `displayPriority = .required` and `zPriority = .max`.
   - Crew pins use `PinMarker` (bottom-anchored), with `.required`.
   - Move `FriendMarker` out of `CrewMapView.swift` into `App/Map/Markers.swift` so both files can use it, and make it non-private.
5. **Update `CrewMapView`.**
   - Remove `MapReader`/`Map`/`MapCameraPosition`, and replace them with `FestyMapView`.
   - The `headingUp` button calls `controller.setFollow(headingUp:)`.
   - `fitRoute()` calls `controller.show(rect, …)` with the same maths.
   - The long-press callback keeps the same "move pin" vs "new draft" logic.
   - All the overlays (top panel, buttons, bottom panel, sheets) stay as they are.

**Parity checklist.** Every item must be true before committing; check it on the simulator with `-mock -mockCrew`, using screenshots:
- [x] The blue dot shows and the tracking button works. (UNVERIFIED in the simulator: the compass appearing when the map is rotated; the simulator tool can't deliver a rotation gesture.)
- [x] The heading-up toggle switches the tracking button to heading mode and drops back when the map is panned. (UNVERIFIED: the map actually turning, and the cone direction; the simulator has no compass.) North-up restores it. (Real phone only: the cone points the way the phone faces in both modes.)
- [x] The 3 simulated friends show coloured initials, move smoothly every 2 s, and have accuracy circles. Tapping a friend opens `UserCardView`.
- [x] Pins show with the attending badge; tap opens the detail view. Long-press drops a draft at the right spot. "Move on map", then a long-press, moves the pin.
- [x] Navigating to a pin or friend shows the dashed route and zooms to fit both.
- [x] Marker fading still updates (wait or fake the clock; at least confirm the TimelineView rebuilds the snapshot).
- [x] No "Modifying state during view update" warnings in the console.

**Verify:** the app builds; `swift test` passes; the parity checklist passes; commit "Map: MKMapView engine (parity)".

---

### Phase 4: Festival overlay rendering, FestivalStore, layer controls (M)

1. **Bundle the festivals.** In `project.yml` under `targets.Festy.sources`, add
   ```yaml
   - path: Festivals
     type: folder        # folder reference: copied as Festivals/<id>/… into the app bundle
   ```
   Run `xcodegen generate`. Check at runtime that `Bundle.main.url(forResource: "Festivals", withExtension: nil)` resolves.
2. **`App/Festival/FestivalStore.swift`** (`@MainActor @Observable final class`):
   ```swift
   enum OverlayMode: String, CaseIterable { case festival, blend, off }   // opacity 1×default, 0.55, 0
   private(set) var catalog: [FestivalSummary]
   private(set) var active: LoadedFestival?          // nil when no festival
   var mode: OverlayMode                              // persisted in UserDefaults ("festivalOverlayMode")
   var hiddenKinds: Set<String>                       // persisted per festival id
   func activate(eventId: String?) async               // loads off the main actor; same id+version = no-op
   func relocateToMe(_ c: CLLocationCoordinate2D)      // DEBUG only: active = relocated copy
   ```
   - `LoadedFestival` holds the `festival: Festival`, `image: CGImage` and `icons: [String: UIImage]`. The icons dictionary is keyed by relative path and loaded on demand into an `NSCache`-backed helper.
   - **Decode the image once and fully:**
     ```swift
     CGImageSourceCreateImageAtIndex(src, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
     ```
   - `CrewModel` owns `let festivals = FestivalStore()`, like `finder`. **For now**, `enter(_ crew:)` calls `festivals.activate(eventId: crew.meta.eventId ?? (store is MockLocationStore ? "demo-fest" : nil))`. Phase 7 replaces that fallback.
3. **`App/Map/FestivalOverlay.swift`:**
   ```swift
   final class FestivalOverlay: NSObject, MKOverlay {
       let festivalKey: String                 // "\(id)@\(version)" (plus "-relocated" in debug) for diffing
       let georef: Georeference; let pixelSize: CGSize
       let coordinate: CLLocationCoordinate2D
       let boundingMapRect: MKMapRect   // union of the 4 mapped corners, and of every triangle's map vertices for piecewise
   }
   final class FestivalOverlayRenderer: MKOverlayRenderer {
       let image: CGImage
       override func draw(_ mapRect: MKMapRect, zoomScale: MKZoomScale, in ctx: CGContext) {
           let o = overlay as! FestivalOverlay
           let w = Double(image.width), h = Double(image.height)
           ctx.interpolationQuality = .high
           if o.georef.triangles.isEmpty {
               // One affine for the whole image (similarity / affine).
               drawImage(ctx, pixelToMap: o.georef.pixelToMap, clip: nil, w: w, h: h)
           } else {
               // Rubber sheet: each triangle is the image clipped to that triangle, drawn with its own affine.
               for t in o.georef.triangles where triangleRect(t).intersects(mapRect) {   // skip triangles off this tile
                   let clip = inflated(t.map.map { point(for: MKMapPoint(x: $0.x, y: $0.y)) }, by: 1.0 / zoomScale) // hides hairline seams
                   drawImage(ctx, pixelToMap: t.pixelToMap, clip: clip, w: w, h: h)
               }
           }
       }

       /// Builds pixel -> renderer space from three mapped image points, so we never assume the renderer's origin convention.
       private func drawImage(_ ctx: CGContext, pixelToMap: Affine2D, clip: [CGPoint]?, w: Double, h: Double) {
           func r(_ x: Double, _ y: Double) -> CGPoint { let m = pixelToMap.apply(x, y); return point(for: MKMapPoint(x: m.x, y: m.y)) }
           let p0 = r(0, 0), p1 = r(w, 0), p2 = r(0, h)
           ctx.saveGState()
           if let clip { ctx.addLines(between: clip); ctx.closePath(); ctx.clip() }   // clip in renderer space, before the transform
           ctx.concatenate(CGAffineTransform(a: (p1.x - p0.x) / w, b: (p1.y - p0.y) / w,
                                             c: (p2.x - p0.x) / h, d: (p2.y - p0.y) / h, tx: p0.x, ty: p0.y))
           ctx.translateBy(x: 0, y: h); ctx.scaleBy(x: 1, y: -1)   // CGContext draws images bottom-up
           ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
           ctx.restoreGState()
       }
       // triangleRect(t): MKMapRect bounding t.map. inflated(pts, by:): push each vertex away from the centroid by `by` points.
   }
   ```
   - The renderer must give **exactly** the same positions as `Georeference.mapPoint(px:py:)`, which is what places the venue pins. Add a debug assertion in DEBUG builds: for 5 random pixels, the renderer-space point from the triangle affine equals `point(for: georef.mapPoint(...))` within 0.01.
   - Add it with `map.addOverlay(overlay, level: .aboveLabels)`.
   - The opacity is `renderer.alpha` (default opacity × the mode's factor). After changing it, call `setNeedsDisplay()`.
   - Keep **one** renderer per overlay in the coordinator so the alpha can change without rebuilding.
   - Swap the overlay only when `festivalKey` changes.
4. **Base map styling while the overlay is visible:**
   ```swift
   map.preferredConfiguration = MKStandardMapConfiguration(elevationStyle: .flat, emphasisStyle: .muted)
   ```
   and `map.pointOfInterestFilter = .excludingAll`. Restore the defaults when the mode is `.off` or there's no festival.
5. **Snapshot additions.** Add `festival: FestivalLayer?` (`key`, `opacity`, `showMuted`). The coordinator gets the `LoadedFestival` (image and georef) through the snapshot as a reference. Keep `Equatable` cheap: compare `key` and `opacity` only.
6. **UI.**
   - Add a "map.fill" button to the `mapButtons` stack. It opens `FestivalLayersView` as a sheet with a `.medium` detent, containing:
     - the festival name and dates
     - a segmented control: Festival / Blend / Real map
     - "Show whole festival", which calls `controller.show(festival bounds rect)`
     - a `#if DEBUG` section with "Move festival to my location" (`relocateToMe`), "Reset", and a picker to switch to any festival in the catalog (for example `demo-fest-bent`)
   - Hide the button when there's no active festival.
   - The first time a festival activates, if my location is within 2 km of its bounds (or unknown), fit the festival bounds once.

**Verify:**
- [x] Screenshot with `-mock -mockCrew`: the demo map is drawn over Golden Gate Park, **upright** (the title reads correctly), **rotated 12° clockwise**, and the right size. The friends walk on top of it.
- [x] In Blend mode the picture is half see-through over Apple's map. (The literal check can't be made with the demo: its streets are stylised, rotated 12° as the plan specifies, so they can't lie on Apple's north-up grid. Placement is covered by the Phase 1/2 tests instead.)
- [x] With the DEBUG festival picker set to `demo-fest-bent` (piecewise), the image shows no visible seams or gaps between triangles at any zoom, and the drawn streets still sit on the real ones.
- [x] The Blend and Real map modes work; the Apple POIs and labels come back in Real map mode.
- [x] No console errors from the app (only simulator system noise); resident memory 137 MB (`ps`, Festival mode). (UNVERIFIED: pinch and rotate smoothness; the simulator tool can't send those gestures. Zooming by double-tap was smooth.)
- [x] DEBUG relocate moves the map to the simulated location (set a different one with `simctl location`).
- [x] Commit.

---

### Phase 5: Venue pins with festival icons (M)

1. **Snapshot.** Add `PlaceStyle.venue(iconPath: String?, symbol: String, tint: String?, meetupBadge: MeetupBadge?)`.
   - Build `places` from `festivals.active.festival.pois`, skipping hidden kinds. Use `ref = festival.ref(poi.id).string`.
   - `attending` is the number of people "going" or "here" from `model.intents[ref]`.
   - `displayPriority` comes from the kind priority: required 1000, high 750, low 250.
2. **`VenueMarker`** (a SwiftUI view in `Markers.swift`).
   - It matches `PinMarker`'s look: a 34 pt rounded rect with a white 2 pt border and a shadow.
   - Inside is the **festival icon** image (`resizable().scaledToFit()`, 2 pt inset).
   - If there's no icon, it falls back to `Image(systemName: kind.symbol ?? "mappin")` on the `tint` colour.
   - It keeps the green attending badge, top-right.
   - It shows a title label **only for `required` kinds (stages)**, to keep clutter down.
   - `meetupBadge` is a small orange flag on the top-left, used in Phase 6.
3. **Annotation views.** Use `collisionMode = .rectangle` and set the `displayPriority` from the snapshot. MapKit then hides low-priority icons when they'd overlap at low zoom. Stages are never hidden.
4. **Tapping a venue pin** calls `onSelectPlace(ref)`. Until Phase 6, open a placeholder sheet with the name and kind.
5. **Kinds in `FestivalLayersView`.** List each kind with its icon, name and count, plus an eye toggle that updates `hiddenKinds`.

**Verify:**
- [x] Screenshot: the demo icons sit exactly on the drawn icons (both are within 1 px of the same `px`/`py`). The surveyed medical POI sits about 10 m off, as designed.
- [x] Zooming out hides the low-priority icons; the stages stay.
- [x] Hiding a kind removes its icons (checked with Toilets rather than Water).
- [x] Commit.

---

### Phase 6: Make venue pins fully interactive (L, start in plan mode)

Goal: everything a crew pin can do, a venue pin can do, through `PlaceRef`.

1. **FestyCore `Arrival`.** Generalise it:
   ```swift
   public struct ArrivalTarget: Sendable { public let ref: String; public let coordinate: CLLocationCoordinate2D; public let radius: Double }
   public static func arrivedRefs(fix:accuracy:targets:[ArrivalTarget], myIntents:[String: Intent]) -> [String]
   ```
   - Keep a convenience overload taking `pins:` (radius `radiusMeters`) so existing callers and tests still compile.
   - Add a test: a stage with a 75 m radius counts arrival at 60 m; water with 20 m doesn't at 25 m.
2. **`CrewModel` refactor** (the biggest change; keep behaviour identical for crew pins):
   - `enum NavTarget { case friend(String), place(PlaceRef) }`. Update `navState`, the deleted-pin check (`.place(.pin(id))`), `PinViews` and `UserCardView`.
   - `struct PlaceInfo { ref: PlaceRef; title: String; coordinate: CLLocationCoordinate2D; kindName: String?; venue: ResolvedPOI?; pin: Pin? }`, with `func place(_ ref: PlaceRef) -> PlaceInfo?` resolving crew pins from `pins` and venue pins from `festivals.active`.
   - `myStatus(for: PlaceRef)`, `setMyStatus(_:for: PlaceRef)` and `people(for: PlaceRef)` replace the `pinId` versions. Update the callers.
   - `checkArrival`: the targets are crew pins (25 m) **plus only the venue pins I marked going** (radius from `festival.arrivalRadius`). Don't loop over every POI on every fix.
   - `savePlan(…, place: PlaceRef?, …)` sets `targetRef = place?.string`. Planning to be at a venue pin sets "going" on it, the same rule as for crew pins.
   - `dropPin(…, anchor: PlaceRef?)` sets `anchorRef` and copies the anchor's coordinate. Both stores already persist `anchorRef`.
3. **`PlaceDetailView`** (rename and generalise `PinDetailView`; it takes a `ref: PlaceRef`).
   - **For a venue pin:**
     - Header: the festival icon (large), the kind name and the note.
     - "Navigate here".
     - "Are you going?" (the same three buttons) and "Who's going".
     - **"Make a meetup here"**, which opens `NewPinView` prefilled with kind `.meetup`, title "Meet at \(name)", `anchor: ref` and the meet time +30 min.
     - **"Meetups here"**: crew pins whose `anchorRef == ref.string`, each tappable.
     - No edit, move or delete.
   - **For a crew pin:** unchanged.
   - If a crew pin has a venue `anchorRef`, show "at <venue name>".
4. **Map rendering of anchored meetups.** A meetup crew pin whose `anchorRef` resolves to a visible venue pin is **not drawn separately**. That venue's `meetupBadge` shows instead (count, plus the soonest `meetAt` in its accessibility label). If the anchor doesn't resolve (another festival, or a hidden kind), draw the pin normally at its own lat/lng.
5. **Schedule.**
   - The `PlanEditorView` "Where" picker gets sections: "Crew pins", then one section per festival kind, stages first. It's backed by `PlaceRef`.
   - The `ScheduleView` and `UserCardView` rows show the place label with the festival icon when it's a venue (add a small `PlaceLabel(ref:)` view).
6. **Nearest.** Each kind row in `FestivalLayersView` gets a "Nearest" button: `festival.nearest(kind:to: myCoordinate)`, then `model.navigate(to: .place(ref))`, then dismiss.
7. **Crew pins can use festival icons.**
   - In `NewPinView`'s icon grid, add a "Festival" section with each kind icon. Store `Pin.icon = "fest:<kindId>"`; that's 40 chars or fewer, so it already passes the rules.
   - `PinMarker` renders a `fest:` icon with the active festival's kind image, falling back to `mappin`.

**Tests (core):** `PlaceRef` with `TimelineEntry.place`, the `Arrival` targets, and `Festival.nearest`.

**Verify** on the simulator with `-mock -mockCrew`, using screenshots plus a short manual pass on a phone if possible:
- [x] Tap the "Lands End" stage, then Going: the badge shows 1, and the detail lists "you".
- [x] "Make a meetup here", then Drop: the orange flag badge appears on the stage icon, and the meetup is listed in the stage detail and in the crew pins.
- [x] "Navigate here" draws the route and opens the nav card (checked via Nearest Toilets, which uses the same `.place` navigation; the venue detail's own button was not tapped separately).
- [x] Nearest Toilets navigates to the right one.
- [x] A plan at "Sutro" shows in the schedule with the stage icon.
- [x] Arrival: set the sim location 50 m from Lands End after marking Going, and the status flips to Here (75 m radius).
- [x] Crew pins behave exactly as before (re-run the Phase 3 checklist items for pins).
- [x] Commit.

---

### Phase 7: Link crews to festivals, and the backend (M)

1. **`LocationStore.createCrew(name:uid:expiresAt:eventId:)`.** The new `eventId: String?` parameter defaults to nil in a protocol-extension overload so older call sites compile.
   - Mock: store it in the meta.
   - Firebase: write `meta.eventId` only when it isn't nil.
2. **`OnboardingView` "Start a crew".** Add a "Festival" picker: "No festival" plus `festivals.catalog`, current and upcoming first, past ones hidden. If a festival is chosen, `expiresAt = festival.endsAt + 2 days`; otherwise keep `FestyConfig.crewTTLms`.
3. **Activation order.** In `CrewModel.enter`:
   1. `crew.meta.eventId`
   2. else a per-crew local choice (`UserDefaults` key `festivalOverride.<gid>`, set from a "Festival map" picker in `FestivalLayersView`; this covers crews made before this feature)
   3. else `"demo-fest"` only when the store is the mock
   4. else none

   Remove the Phase 4 temporary fallback.
4. **Rules.**
   - In `database.rules.json`, tighten `groups/$gid/meta/eventId` to `newData.isString() && newData.val().matches(/^[A-Za-z0-9_-]{1,40}$/)`.
   - Add rules tests: the owner creates a crew with a valid `eventId` (succeeds); one with `"bad.id"` fails; and an intent on `poi:demo-fest:main-stage` by a member succeeds (this proves the existing `$ref` regex works end to end).
5. **Schema doc.** Update `festy_schema.md` → "Festival data":
   - Venue data ships as **bundles** (link to this plan's section 4).
   - `events/$eid/meta` will later only advertise `{name, startsAt, endsAt, timeZone, bundleVersion, bundleURL}` (Phase 9).
   - POIs, zones and sets live in the bundle, not in RTDB.
   - Add a note at the top: "Sync this change to the claude.ai schema doc."

**Verify:** `swift test` passes; `cd rules && npm test` passes; the app builds. Creating a crew with "Demo Fest" on the mock shows the overlay, and with "No festival" it doesn't. Commit.

---

### Phase 8: Festival Studio, the authoring tool (L, independent; can start after Phase 2)

A local web app for taking a new festival map to a validated bundle in about 30 minutes.

**Files.** Plain ES modules, no build step:
- `tools/festival-studio/index.html`
- `studio.js`
- `georef.js` (pure maths)
- `validate.js` (pure)
- `detect.js` (OpenCV glue)
- `streets.js` (Overpass fetch, street lines, intersections for snapping)
- `georef.test.mjs`, `validate.test.mjs`
- `README.md`

**Run:** `cd tools/festival-studio && python3 -m http.server 8765`, then open http://localhost:8765 in Chrome. Localhost is a secure context, which the folder-write API needs.

**Libraries (CDN only):**
- Leaflet 1.9.4 from cdnjs
- pdf.js from cdnjs: festivals often publish the site map as a PDF, so a PDF is rendered at a chosen DPI (default: long edge 6000 px) into the working image
- JSZip from cdnjs (the zip fallback)
- No image-placement plugin. Studio draws the overlay with its own `MeshImageLayer` (below), using the same triangle-by-triangle algorithm as the app's renderer, so the preview is exactly what the app will show.
- OpenCV.js from `https://docs.opencv.org/4.9.0/opencv.js` (the originally planned `4.10.0` path returns 404; `4.9.0` was checked on 2026-10-05, and `4.x` redirects to 4.13.0), **lazy-loaded** the first time detection runs (it's about 9 MB)

**Layout.** Two Leaflet maps side by side, with a tabbed side panel.
- **Image pane:** `L.CRS.Simple` with an `L.imageOverlay(img, [[-h, 0], [0, w]])`, `minZoom -4`. Pitfall: in CRS.Simple, `lat = -py` and `lng = px`, so convert carefully in one helper pair, `toPx(latlng)` and `toLatLng(px, py)`.
- **Ground pane:** Esri World Imagery tiles (`https://server.arcgisonline.com/ArcGIS/rest/services/World_Imagery/MapServer/tile/{z}/{y}/{x}`, with attribution "Tiles © Esri"), with an OSM toggle. There's an address and lat,lng search box: a lat,lng is parsed directly, and anything else is shown as "enter coordinates".
- **Real streets (`streets.js`).** Fetch OpenStreetMap roads around the site from Overpass: POST to `https://overpass-api.de/api/interpreter` with `[out:json][timeout:25];way["highway"](S,W,N,E);out geom;`, using the current ground view plus 300 m. Cache the result per bbox in memory. From it, build:
  - **street lines**, drawn on the ground pane (thin yellow) and, once a fit exists, **on the image pane** by mapping every node through `georef.pixel(for:)`. This is the **street check**: the real streets laid over the festival's printed streets.
  - **intersections**: OSM nodes shared by 2 or more named or service ways. In "Add point" mode, a ground click **snaps** to the nearest intersection within 15 screen px, and the marker shows a small "⊕ snapped" label. Hold Alt to place freely.
- **`MeshImageLayer`** (a custom `L.Layer` with its own `<canvas>` in the overlay pane). On `move`, `zoom` and `viewreset` it redraws: for each triangle (or the single global affine), compute the container points of the mapped vertices, `ctx.save()`, clip to the triangle inflated by 0.5 px, `ctx.setTransform` (pixel → container affine from the three vertex pairs), `drawImage`, `ctx.restore()`. There is an opacity slider and a "flicker" button that toggles the overlay on and off every 0.5 s to spot misalignment.

**Tabs:**
1. **Meta.** id (auto-slug from the name), name, IANA timezone (a select with common zones), start and end dates in the festival's timezone, converted to ms. `version` auto-increments on each export.
2. **Control points.**
   - "Add point" mode: click the image, then click the ground. This creates numbered markers in both panes; both are draggable.
   - A table shows id, note, **leave-one-out error** in metres (amber > 10, red > 20), whether the point snapped, and delete. Clicking a row flies both panes to that point.
   - A model selector offers similarity, affine and piecewise, with a live readout of **leave-one-out RMS for all three side by side**, so the choice is obvious. The recommended model is highlighted: the simplest one within 2 m of the best.
   - Once the model's minimum point count is reached, the ground pane shows the image through `MeshImageLayer`, updating live as you drag. Piecewise fold errors show as a red banner naming the points involved.
   - **Street check toggle** on the image pane (see `streets.js`). Its legend says "Yellow = real streets. They should sit on the printed streets."
   - **Error heat:** an optional faint overlay on the image pane, shading each triangle by the leave-one-out error of its vertices, so you can see where to add points.
   - Tip text: "Start with 4 street intersections around the outside of the site. Add 1–2 in the middle. If the yellow streets drift anywhere, add an intersection there. Switch to piecewise when affine can't get under 8 m."
3. **Kinds and legend.**
   - "Crop legend icon" mode: drag a rectangle on the image to create a kind. You set its name, id, SF Symbol fallback (a text field with common suggestions), tint (sampled from the crop centre), priority and arrival radius.
   - The crop exports as `icons/<kind>.png`, upscaled with smoothing to at least 96 px.
   - Mark the legend area with a rectangle so detection ignores it.
4. **POIs.**
   - **Auto-detect per kind.** Run OpenCV `matchTemplate(TM_CCOEFF_NORMED)` with the kind's crop on the RGB image at scales `[0.8, 0.9, 1.0, 1.1, 1.25]`, then non-max suppression (minimum distance = 0.6 × template size).
     - Drop matches inside the legend rectangle.
     - The threshold slider defaults to 0.80.
     - Candidates show as hollow markers. Click to toggle, or "Accept all".
     - Accepted ones become POIs: `id = <kind>-<n>`, `name = "<Kind name> <n>"`, editable.
   - **Manual add.** Click the image, then choose a kind, name and optional per-POI icon crop (a drag rectangle). Use this for stages and named spots.
   - **"Surveyed position".** Optionally right-click a POI's ground marker to drag it to the true spot; that sets `lat`/`lng`.
   - The list is filterable by kind and editable inline. Clicking a row flies both panes to it.
5. **Validate and export.**
   - Run `validate.js`, which implements the same rules as section 4, with the same messages as Swift where practical.
   - **Export:**
     - Downscale the image to a 4096 px long edge if needed, **rescaling every px/py and control point**.
     - Write JPEG at 0.85 quality (or PNG if the source is PNG and under 8 MB).
     - Write `festival.json` (stable key order) and `icons/*.png` through `window.showDirectoryPicker()` into `Festivals/<id>/`, with a JSZip download as the fallback.
   - **"Open bundle folder"** reloads an existing bundle for editing. This round trip is required.
   - Autosave the working state to `localStorage` (with try/catch). Skip the image if it's too big, and show "re-add image" on reload.

**`georef.js`** ports Phase 1 line for line (`project`, `unproject`, `metersPerPoint`, `fit` for all three models including Bowyer–Watson and leave-one-out, `mapPoint`, `pixel`, `apply`, `invert`, `corners`). `georef.test.mjs` loads `Tests/Fixtures/georef-cases.json` and asserts the same numbers, so Swift and JS can't drift. Run it with `node --test "tools/festival-studio/*.test.mjs"` (quoted glob; a bare directory fails on current Node).

**Verify:**
- [x] (8a) `node --test "tools/festival-studio/*.test.mjs"` passes, covering the georef parity and validator cases.
- [ ] **Acceptance test with the demo**, run by the user and noted in the Progress log:
  1. Load only `Festivals/demo-fest/map.png` in a fresh Studio session.
  2. Place 4–5 control points on the demo's drawn street intersections, using snapping. The leave-one-out RMS should be under 5 m, and the street check lines should sit on the drawn streets.
  2b. Repeat with `Festivals/demo-fest-bent/map.png`: affine can't get under 8 m; piecewise with 8 intersection points gets every POI within 2 m of `Tests/Fixtures/demo-fest-bent-truth.json`.
  3. Crop the legend icons.
  4. Auto-detect: water, toilets, medical and food are found **with no misses and no false positives** at the default threshold, with the legend excluded.
  5. Add the 3 stages manually.
  6. Export to `Festivals/demo-fest-studio/`. `swift test` passes, and in the app it overlays close to `demo-fest`.
- [ ] Commit, and delete `demo-fest-studio` afterwards (or keep it as a fixture; your choice).


## Progress log (archived: entries before 2026-10-14)

2026-10-04 · Phase 0 · DONE · git initialised (baseline commit bb9a1c6, then Phase 0); `.gitignore` gained `build/`; `CLAUDE.md` written (43 lines); `-mock` and `-mockCrew` launch flags work (headless recipe verified: screenshot shows "Demo crew" with Ava, Milo and Zoe, no taps); `swift test` 46 passing; app builds. Deviations: (1) the recipe writes its screenshot to `build/festy.png` (gitignored) instead of `/tmp/festy.png`; (2) `FestyApp`'s `AppDelegate` callbacks and `.onOpenURL` now skip `Auth.auth()` when Firebase was never started, because `-mock` skips `FirebaseApp.configure()` and those calls would otherwise crash; (3) the baseline commit was made with the Phase 0 edits set aside, so it holds the pre-Phase-0 code exactly. Not checked: the `-mock` path on a real phone (not needed).
2026-10-05 · Phase 1 · DONE · `Sources/FestyCore/Georeference.swift` (WebMercator, Affine2D, similarity/affine/piecewise fit, Bowyer–Watson mesh, fold check, leave-one-out); `GeoreferenceTests` (17 tests) and shared fixture `Tests/Fixtures/georef-cases.json` (6 cases; regenerate only with `FESTY_REGEN_FIXTURES=1`); `swift test` 63 passing; app builds. Deviations: (1) the plan's check that `metersPerPoint` matches `MKMetersPerMapPointAtLatitude` within 0.1% is wrong: Apple's function differs from real ground distance by 0.7% at the equator and 0.3% at 38°, so the test compares against CoreLocation ground distance within 0.3% instead (the plan's formula is kept; it is the closer one); (2) the mesh drops zero-area triangles (three points on one pixel line) instead of failing as folded; (3) piecewise throws `.degenerate` if two control points share a pixel; (4) the fixture's triangle indices are control points by array index, then the corners TL,TR,BR,BL (stated in the fixture's `note` for the JS port).
2026-10-05 · Phase 2 · DONE · `Festival.swift` (manifest types, `Festival.load`, `relocated`, `FestivalCatalog`), `FestivalValidator.swift` (every §4 rule, errors and warnings), `PlaceRef.swift` (+ `Pin.ref` and `TimelineEntry.place`), `tools/make-demo-festival.swift` (deterministic: two runs give identical files), bundles `Festivals/demo-fest` (affine, 5 points, 22 POIs, one surveyed medical POI 10 m north) and `Festivals/demo-fest-bent` (piecewise, 8 street intersections) with `Tests/Fixtures/demo-fest-bent-truth.json`; new test classes `FestivalBundleTests`, `PlaceRefTests`, `FestivalValidatorTests`; `swift test` 81 passing; app builds. Deviations: (1) the bent map squeezes the right third by 20%, not 8%: at 8% a single affine on the same points misses by only 5 m, so the "affine misses by more than 10 m" check could not hold; at 20% it misses by ~13 m while piecewise lands within 2 m; (2) the bent map's 8 points are a 4×2 grid of street intersections (columns x=160, 880, 1600, 2240) so the squeeze's kink sits on a control column and the rubber sheet is exact; (3) `relocated` uses WGS84 metres-per-degree at each latitude instead of the flat 111,320 m/° (the flat figure moved venues 0.6 m apart over 480 m between San Francisco and London, failing the 0.5 m check); (4) `PlaceRef` is stricter than the old `pinId` (ids must match the rules charset), and `Festival.load` also checks that paths stay inside the bundle folder; (5) bent demo prints 3 expected warnings (leave-one-out error on its corner points, because the map is deliberately distorted); (6) bundles are not yet added to the app target (Phase 4); demo dates are fixed (6-8 Aug 2027) so regeneration is reproducible.
2026-10-05 · Phase 3 · DONE · `MKMapView` engine behind `CrewMapView` (new `App/Map/`: `MapSnapshot`, `MapController`, `FestyMapView` with `Coordinator`, `HostedAnnotationView`, `Markers`); `PinMarker` now takes values (`Pin` convenience init kept); `swift test` 81 passing; app builds. Parity checked on the iPhone 16 simulator with `-mock -mockCrew`: blue dot and tracking button; heading toggle follows the tracking mode (and un-highlights on a manual pan); friends tappable (opens `UserCardView`) and moving; accuracy circles created and rendered (checked by temporary log, hidden under the 34 pt markers at 8 m); pin drop by long-press lands under the finger, pin tap opens detail, Move on map plus long-press moves it; navigating draws the dashed route and zooms to fit; log has no "Modifying state during view update" warnings. UNVERIFIED: compass appearing on rotation, map turning in heading-up mode, and the facing cone's direction (simulator has no compass and the tool can't send a rotate gesture), so check these on a real phone. Deviations: (1) the compass and tracking buttons are SwiftUI-hosted `MKCompassButton`/`MKUserTrackingButton` in the existing right-hand button stack (with the map's own compass off) so they sit clear of the top panels and the navigation card; (2) the camera follows the tracking mode in both directions (`onTrackingMode`), which also fixes the old toggle drifting out of sync after a pan; (3) `fitRoute` now passes edge insets (top 140, bottom 220) so both ends clear the panels; (4) the map's first zoom is MapKit's default `.follow` zoom.
2026-10-05 · Phase 4 · DONE · festivals bundled as a folder reference in `project.yml`; `App/Festival/` (`FestivalStore`, `LoadedFestival`, `FestivalLayersView`, `Festival+Map`), `App/Map/FestivalOverlay.swift` (overlay and renderer: one affine, or one clipped affine per triangle with ~1 pt clip growth); snapshot `festival` layer; muted base map and no Apple POIs while the picture shows; map button and layers sheet (Festival / Blend / Real map, Show whole festival, DEBUG picker, relocate, reset); `CrewModel` activates `crew.meta.eventId`, or `demo-fest` on the mock store; first activation frames the festival unless I'm over 2 km away. Checked on the iPhone 16 simulator: demo map upright, rotated 12° clockwise, right size, friends on top; Blend and Real map modes (labels and POIs return); `demo-fest-bent` shows no seams or gaps at high zoom, and the legend stays crisp; DEBUG relocate moved it to a spoofed location (North Beach) and framed it; `swift test` 81 passing. UNVERIFIED: pinch and rotate smoothness (tool can't send them); the Blend street-match check can't be met with the demo's stylised streets (see its box). Deviations: (1) `LoadedFestival` has no `icons` dictionary yet; icons arrive with the venue pins in Phase 5; (2) the DEBUG placement assertion compares the drawing transform with `Georeference.mapPoint` as written, which is close to tautological (both come from the same `Georeference`); the real guard is the Phase 1/2 tests; (3) the overlay is inserted at index 0 of the above-labels level so the route and accuracy circles stay on top; (4) `MapController.show` retries until the map has a size; (5) "Show whole festival" and the first-activation fit use edge insets (top 140, bottom 220), so the framing is width-limited on a portrait phone; (6) the demo festival is set to show in Festival mode at the picture's own 0.9 opacity.
2026-10-05 · Phase 5 · DONE · venue pins from the active festival (`MapSnapshot.PlaceStyle.venue`, `VenueMarker` in `Markers.swift`, built in `CrewMapView.venuePlaces()`): the kind's icon file (or the POI's override) in a 34 pt tile, SF Symbol fallback on the kind tint, green attending badge from `model.intents[ref]`, title only for stages; priority required 1000 / high 750 / low 250 with `collisionMode = .rectangle`; tap opens a placeholder `VenueSheet`; `FestivalLayersView` lists each kind with icon, count and an eye toggle (saved per festival in `FestivalStore.hiddenKinds`); `LoadedFestival.icon(_:)` loads and caches icons. Checked on the iPhone 16 simulator: icons are the real bundle PNGs; at high zoom the marker for a hidden-then-shown Toilets pin sits exactly on the drawn WC icon; crowded low-priority icons step aside at festival zoom while stages stay; hiding Toilets removes them; venues stay (with icons) in Real map mode; `swift test` 81 passing. The surveyed medical POI's 10 m offset is covered by `FestivalBundleTests.testSurveyedPositionWinsOverDrawnPosition` rather than a screenshot. Deviations: (1) `meetupBadge` is a `Bool` (always false until Phase 6), not a `MeetupBadge?`; (2) the stage label is drawn as an overlay below the tile so the icon, not the label, sits on the coordinate; (3) `MapSnapshot.venueSource` carries the loaded festival for icon files so venues keep their icons when the picture is hidden (Real map); (4) tapping a venue in Real map mode works the same; (5) zoom-out behaviour was checked by comparing the festival-fit and zoomed-in views, since the simulator tool can't pinch.
2026-10-05 · Phase 6 · DONE · venues behave like crew pins through `PlaceRef`: `ArrivalTarget` + `arrivedRefs(targets:)` (pins overload kept), `Pin.festivalKindId`/`symbolName`, kind-id cap in the validator; `CrewModel` now uses `NavTarget.place`, `PlaceInfo`/`place(_:)`, `myStatus/setMyStatus/people(for: PlaceRef)`, `savePlan(place:)`, `dropPin(anchor:)`, arrival targets = crew pins plus venues I marked going (radius from the kind); `PlaceDetailView` replaces `PinDetailView` and `VenueSheet` (venue: icon, kind, navigate, going/maybe, who's going, "Make a meetup here", "Meetups here"; crew pin: unchanged, plus "At <venue>"); anchored meetups are hidden from the map and shown as a flag badge (count, soonest time in the accessibility label) on a visible venue, otherwise drawn normally; plan "Where" picker with crew pins and a section per kind; `PlaceLabel` with the festival icon in the schedule and user card; "Nearest" per kind; crew pins can wear festival icons (`fest:<kind>`). `swift test` 85 passing; app builds. Checked on the iPhone 16 simulator (`-mock -mockCrew`): Lands End going (badge 1, "Friend (you)" listed); Make a meetup here prefilled and dropped, orange flag on the stage, listed under Meetups here, and with Stages hidden the meetup draws at its own spot; Nearest Toilets drew the route and nav card (Toilets 1, 90 ft NE); arrival flipped Lands End to "You're here" at about 50 m (75 m radius); a plan at Sutro appears in the schedule with the stage icon; a crew pin with the festival water icon draws that icon; crew-pin drop, detail and going still work; no SwiftUI state warnings in the log. UNVERIFIED: the user card's plan row with the venue icon (same `PlaceLabel`, not opened), editing/moving/deleting a crew pin after the refactor (code path unchanged but not re-driven in this session), and the 20 m water radius not arriving at 25 m (covered by `VenueArrivalTests` only). Deviations: (1) kind ids are capped at 35 characters, not 40, so `fest:<id>` fits the 40-character pin icon rule; (2) the venue badge takes `meetups` and `soonest` rather than a `MeetupBadge`; (3) `PinMarker` was reworked to share a tile with festival-icon pins; (4) `SelectedPin` and `SelectedVenue` became one `SelectedPlace`; (5) a stale saved "hidden kinds" list in the simulator hid venues until reset, which is a test-environment effect.
2026-10-05 · Phase 7 · DONE · crews link to festivals: `LocationStore.createCrew(name:uid:expiresAt:eventId:)` (the three-argument form stays as a convenience in a protocol extension); the mock keeps `eventId`, Firebase writes `meta.eventId` only when set; onboarding "Start a crew" has a Festival picker (No festival, plus festivals that haven't ended); a festival crew expires at the festival's end + 2 days, otherwise the 3-day default; `CrewModel.festivalId(for:)` activation order is `meta.eventId`, then this phone's choice (`festivalOverride.<gid>`, where "none" means an explicit no festival), then `demo-fest` on the mock store only, then none (the Phase 4 temporary fallback is gone); the map sheet has a "Festival map" picker for crews made without one (a crew made for a festival shows "Chosen when the crew was made."); the map button now shows whenever any festival is bundled; `database.rules.json` validates `meta.eventId` as `^[A-Za-z0-9_-]{1,40}$`; `festy_schema.md` "Festival data" rewritten for bundles with a sync-to-claude.ai note. `swift test` 86 passing; `cd rules && npm test` 30 passing (2 new: a festival-linked crew with good and bad ids, and a member's going on a `poi:` venue ref); app builds. Checked on the simulator with `-mock` (no `-mockCrew`): onboarding shows the Festival picker; a crew created with Demo Fest shows the overlay and venues; a crew created with No festival shows the plain Apple map; choosing Demo Fest in that crew's map sheet brings the overlay in. UNVERIFIED: the Firebase path (real `meta.eventId` write and read-back) was not run against the live database, and the tightened rule has NOT been deployed (`firebase deploy --only database` is still to do); the festival-crew expiry was not asserted separately. Deviations: (1) the rules test for a malformed venue ref uses `poi:demo-fest` (missing the poi id) because the Firebase client refuses a "." in a key before the rules can judge it, so `bad.id` is tested only for `eventId`; (2) the festival picker lists the bent demo as well as Demo Fest, since both are bundled; (3) the map button also shows for a crew with no festival so its picker is reachable.
2026-10-05 · Phase 8 · PARTIAL (step 8a of 8a/8b/8c) · `tools/festival-studio/georef.js` (port of `Georeference.swift`), `validate.js` (port of `FestivalValidator.swift`, plus `imageSizeFromBytes` for PNG/JPEG), `georef.test.mjs` (the shared `georef-cases.json` fixture, including the triangle sets, plus round trips, error kinds, leave-one-out), `validate.test.mjs` (both demos clean, one mutation per error kind), `README.md`; `.gitignore` now excludes `Festivals/coachella-*/` and `tools/festival-studio/local/` where the user's two Coachella 2026 maps live (full map 1080×1350, venue map 399×501); `CLAUDE.md` has the test command. `node --test "tools/festival-studio/*.test.mjs"` 26 passing; JS and Swift produce identical triangulations on the fixture. Decisions made with the user: the full map is the first overlay (the venue map is a later second layer, which needs an `overlays` format change); the maps are private and uncommitted; only these resolutions exist, so the venue map can't be icon-detected and stages are placed by hand; Phase 8 is built in three steps. Deviation: the plan's `node --test tools/festival-studio/` fails on current Node (a bare directory is read as a module path), so the command is the quoted glob. Not yet done: 8b (placement UI) and 8c (icons, detection, export, the Coachella bundle, demo acceptance run).
2026-10-05 · Phase 8 · PARTIAL (step 8b of 8a/8b/8c) · placement UI in `tools/festival-studio/`: `index.html`, `studio.js` (two Leaflet panes: image in `L.CRS.Simple` with `toPx`/`toLatLng` as the only lat = -py place, ground on Esri World Imagery with an OSM toggle and a lat,lng box; tabs Meta and Control points; add by clicking image then ground; draggable markers; table with leave-one-out error, amber over 10 m and red over 20 m, and a snapped flag; similarity/affine/piecewise side by side with the recommended one marked; fold/mirror/degenerate banner; localStorage autosave in try/catch), `mesh-layer.js` + `mesh-plan.js` (`MeshImageLayer` live preview with opacity and flicker, and the street-check lines layer), `streets.js` (Overpass fetch, one debounced request per bbox change, cached, back-off after a failure; intersections; 15 px snapping, Alt places freely; credit shown), `meta.js` (slug, timezone, lat,lng parsing), `studio.test.mjs`. The control-point ground source is one function, `groundPosition()`, returning `{lat, lng, snapped, note}`, so a reference-image source can slot in later. Checked in Chrome (Cursor browser) against the demos: Esri tiles loaded; Overpass answered from the browser (726 streets, 142 intersections; one transient 504 that Retry cleared); real clicks on the image then the ground created a point; snapping and Alt verified through `groundPosition`; street check and mesh preview drawn; bent demo, 8 points with ±1 m ground noise, piecewise puts all 22 POIs within 0.69 m of `demo-fest-bent-truth.json` (affine 13.3 m, similarity 13.7 m), and demo-fest with 5 points gives leave-one-out 0.9 m (similarity) and 1.5 m (affine); a deliberately wrong point turned the LOO cells red and showed the piecewise fold banner naming the points; autosave restore and the "re-add image" path work. `node --test` 44 passing. Deviations: (1) on the bent demo the 8 outer-ring points give leave-one-out of about 16 m for every model even though interior POIs are within 0.7 m, because leaving out a ring point is extrapolation; judge piecewise by the truth file, not that figure; (2) the localStorage image is only kept when the file is under 1.5 MB; (3) the street layers stay off below zoom 15. UNVERIFIED: snapping on the demos' stylised streets (they don't match OSM; exercised with manual ground clicks as the brief says), Alt held during a real click and marker drag with a real mouse, the 8765 root (tested from a repo-root server on 8766 so the page could fetch the demo PNGs), Safari/Firefox, and the amber state in real use. 8c still to do.
2026-10-05 · Phase 8 · PARTIAL (step 8c-1 of 8c-1/8c-2/8c-3) · Kinds and POIs tabs and icon detection in `tools/festival-studio/`: `kinds.js` (crop a legend icon by dragging a box, mark the legend area, id/name/SF Symbol datalist/tint/priority/arrival radius, per-kind card, tint = the icon's dominant colour), `pois.js` (hand-add by clicking the image, ids from the name or `<kind>-<n>`, filter, inline edit, fly-to, per-POI icon crop, surveyed position by right-click and drag on the ground dot), `detect.js` (OpenCV.js 4.9.0 lazy-loaded; `matchTemplate` TM_CCOEFF_NORMED at 0.8/0.9/1.0/1.1/1.25, non-max suppression at 0.6 × template size, legend exclusion, threshold slider 0.80 that filters stored candidates without re-running, click to accept or un-accept, Accept all, optional same-size detection image), `studio.js` now has a one-mode-at-a-time `setMode`, a small event bus and a `ctx` object for the tab modules; state, `sanitize` and autosave cover kinds, legend, POIs. Tests: `detect.test.mjs` (NMS, legend, numbering, plus a real OpenCV match run in a child process when `local/opencv-4.9.0.js` exists; that file is git-ignored) and `kinds.test.mjs`; `node --test` 54 passing. Checked in Chrome on `Festivals/demo-fest/map.png`: six legend kinds cropped, their tints came out as the bundled ones (#7B61FF, #2D9CDB, #6B7280, #EB5757, #F2994A, #27AE60); Detect all at 0.80 found water 6, toilets 4, medical 2, food 5 and entrances 2 with the legend excluded, no misses and no false positives, each within 1.4 px of the demo's POI positions; Accept all made 19 POIs; the 3 stages were added by hand; kinds, POIs, legend and per-POI icon crop survive a reload; a right-click survey set lat/lng. Deviations: (1) the tint is the dominant colour of the crop's middle (white and black ignored), not the single centre pixel, because the centre of most legend icons is a white glyph; (2) the drag-a-box gestures were driven by firing Leaflet mouse events (the browser tool can only click), not by a real drag; (3) the first OpenCV load took about two minutes on this connection (the detection itself is under a second per kind), and the status says so. UNVERIFIED: a real mouse drag for the crop boxes, Safari/Firefox, detection on a different map style than the demo. 8c-2 (Validate/Export, Open bundle folder) and 8c-3 (DEBUG toggle, Coachella, acceptance run) still to do.
2026-10-05 · Phase 8 · PARTIAL (step 8c-2 of 8c-1/8c-2/8c-3) · Validate and export, and "Open bundle folder": `bundle.js` (pure: `buildManifest` in the plan's stable key order with POIs sorted by kind then id, `exportScale`/`exportSize` for the 4096 px rule with every px/py rescaled, `stateFromManifest` for opening, `preflight` for what only Studio knows, `validateState` runs `validate.js` against the planned file list, `issueTarget`), `export.js` (the Export tab: validator errors and warnings with click-to-show, opacity slider for the bundle's `defaultOpacity`; image kept as PNG for a PNG source under 8 MB, otherwise JPEG at 0.85, or the original JPEG bytes when unscaled and under 3 MB; icon crops upscaled with smoothing to a 96 px long side; `showDirectoryPicker` into `<picked>/<id>/` or `<id>/` when the bundle folder itself is picked; JSZip 3.10.1 from cdnjs as the fallback; export blocked while errors remain; version +1 after each export; Open bundle folder via a directory input, with `openEntries` underneath). `bundle.test.mjs` adds 9 tests (open -> export round trip of both demos with the same key order, validity, sorting, rescale, preflight, issue targets, image format); `node --test` 63 passing; `swift test` 86 passing. Checked in Chrome: Studio's export of the demo-fest session as a zip (JSZip loaded from cdnjs) has `festival.json`, `map.png`, `icons/*.png` at 96×96 and a per-POI icon, the same `startsAt`/`endsAt` as the bundled demo; opening the real `Festivals/demo-fest` and `demo-fest-bent` files and exporting again gives a manifest identical except `version` (1 -> 2), with the icons and the map image byte-identical; errors disable both export buttons and `buildBundle` throws. Deviations: (1) an unscaled JPEG source under 3 MB keeps its bytes rather than being re-encoded at 0.85 (no generation loss); (2) zip import is not offered; (3) icons that came from an opened bundle are kept in memory only, so after a page reload they are dropped and the validator no longer promises them (re-open the bundle to restore them). UNVERIFIED: "Export to folder…" and the "Open bundle folder…" file dialog (native pickers the test browser can't drive; the same code paths below them were exercised through `openEntries` and the zip), Safari/Firefox.
2026-10-05 · Phase 8 · DONE (step 8c-3 of 8c-1/8c-2/8c-3, closes Phase 8) · (1) DEBUG-only "Show past festivals" toggle in `App/OnboardingView.swift` (`@AppStorage("debug.showPastFestivals")`, a Debug section under the form; when on, the picker lists the whole catalog), and under `#if DEBUG` `CrewModel.createCrew` clamps a past expiry to now + `crewTTLms` so a past festival doesn't make an already-expired join code. (2) The private `Festivals/coachella-2026/` bundle (git-ignored, NOT committed): `map.jpg` (the 1080×1350 full map, original bytes), 10 legend kind icons, 10 control points, kinds Stage + 10 legend kinds, 47 POIs (10 stages placed by hand: Coachella Stage, Yuma, Sonora, Gobi, Mojave, Sahara, Do LaB, Quasar, Rose Garden, Beer Barn; 37 detected: restrooms 18, water refill 10, charging 5, ADA hub 2, general store 2). Control points are OSM street intersections (Madison/Monroe × Avenues 50/51/52, Clinton × Ave 51/Ave 52/Polo, Lundberg × Ave 50, Polo × Richard Rd) with pixel positions measured from the road centrelines on the image. The model is piecewise. Dates are an ASSUMPTION for Weekend 1: starts 2026-04-10 11:00, ends 2026-04-13 01:00, America/Los_Angeles; Natan has not confirmed the hours. `swift test` validates the bundle (86 pass, no errors); the app builds. Deviations: (1) the plan's leave-one-out aim of under 5 m was NOT reached: it is 15.5 m (similarity), 16.6 m (affine), 16.4 m (piecewise). The map is schematic: Clinton St and Lundberg Ln sit about 11 and 13 px (roughly 20 m) away from where a straight scale from Madison/Monroe puts them, and Polo Rd is about 7 m off the Ave 51/52 midpoint, so no single linear model fits; piecewise is chosen because it is exact at every control point and follows the map's own distortion between them, and the studio shows warnings (not errors) for cp2 and cp8. Treat positions on the Coachella overlay as accurate to roughly 15 to 20 m. (2) Detection used the legend icons at the bundled scales; the map icons are about 0.7× the legend's size, so shower, ice, info kiosk, sunscreen and blue light phone found nothing at 0.80 and have no POIs (their kinds and icons are still in the bundle); restrooms and water found 18 and 10 and are untouched by hand, so expect misses. (3) Studio-made demo acceptance: no separate `demo-fest-studio/` was exported; the from-scratch demo session in 8c-1/8c-2 and the Coachella bundle (made entirely in Studio and accepted by `swift test`) stand in for it. UNVERIFIED: the overlay of the Coachella bundle drawn on the iOS simulator (the onboarding screen was checked with `-debug.showPastFestivals YES`: the Debug toggle shows as on; choosing a festival needs taps the headless run cannot make); the toggle's effect on the picker contents; a real phone; native "Export to folder…" / "Open bundle folder…" dialogs; Safari/Firefox; the hand-placed stage positions (checked by eye against the map, not against the ground).
2026-10-05 · Phase 8 · FIX · drag-a-box (Kinds crop, legend, per-POI icon) did not work with a real mouse: `startRectDraw` turns Leaflet map dragging off but never cancelled the browser's native image drag, which swallows the mousemoves. It now calls `preventDefault` on mousedown, the image layer has `user-drag: none`, and releasing the button outside the pane finishes the box instead of leaving it stuck. Checked with synthetic DOM mouse events (mousedown default-prevented, box from a release outside the pane matched the expected 25×27 crop); UNVERIFIED with a physical mouse (the test browser can't drag), so tell us if it still fails. Note: the layout is `1fr 1fr 380px`, so below about 900 px of window width the two map panes become too small to use.
2026-10-05 · Phase 8 · FIX · POIs tab had no list of detection results: matches were only hollow boxes on the image, and the POI table showed only accepted POIs. Added a "Candidates to review" list (kind, position, score; click a row to centre and highlight it on the image; Accept / ✓ Added toggles the POI; Reject hides it and Accept all skips it). Checked in Chrome: restrooms + water gave 28 rows, accept, reject and Accept all updated the counts and POI total. Candidates are not saved across a reload (run Detect again).
2026-10-05 · Phase 8 · SIM CHECK (Claude Code, iPhone 16 simulator) · new DEBUG-only launch argument `-mockFestival <id>` (used with `-mock -mockCrew`; `CrewModel.mockFestivalArgument`) gives the mock crew a festival, since `-mockCrew` alone makes a crew with none. VERIFIED: (1) **Coachella overlay in the app** (`-mockFestival coachella-2026`, location 33.6805,-116.2380): in Blend mode Apple's streets sit on the printed ones for Madison St, Monroe St, Avenue 50, Polo Rd, Avenue 52, Clinton St, Richard Rd and Lundberg Ln, within roughly 5 to 10 screen px at the zoomed-in view (about 0.5 m per px, estimated, not measured); no folds or seams; legend icons (restroom, water refill, ADA hub) and the stage microphone pins draw. (2) **Onboarding picker**: toggle off lists only the two Demo Fest 2027 bundles; toggle on also lists `Coachella 2026` and `coachella_demo_123`. (3) **Map-sheet picker** for a festival crew shows `Coachella 2026`, `Apr 10, 2026 – Apr 13, 2026`, the Festival / Blend / Real map control and 'Chosen when the crew was made'. FINDINGS, not fixed: the street check only proves the control points, since the control points ARE the streets; inside the grounds there are no streets to compare, so the ~16 m leave-one-out figure there is unmeasured on the ground. The 10 stage pins were placed by eye and some are visibly off (the Yuma pin is about 65 px, roughly 30 m, west of the printed YUMA tent); at the whole-festival zoom the stage pins pile up and their labels overlap. `coachella-demo-123` (exported by Natan from Studio, 9 control points including landmarks, 106 POIs of restroom/shower/water-refill/ada/changing-station, no stages) also renders and aligns on the roads; its kind `changing-station` wears the charging-station lightning icon, so the id is probably a typo for charging. Simulator notes: Apple's tiles take 10 to 15 s to load after launch (the first screenshot shows a blank grid), the in-app screenshot tool lags one action (use `xcrun simctl io <udid> screenshot` after a `sleep 2`), and a tap on another control while a Picker popup is open only dismisses the popup. Still UNVERIFIED: Coachella dates and hours (Weekend 1 assumed, 2026-04-10 11:00 to 2026-04-13 01:00 Los Angeles), native Export/Open folder dialogs, Safari and Firefox, a physical-mouse drag-a-box, and a real-phone look.
2026-10-05 · Phase 8 · DATA · merged three interior landmark control points from Natan's own export `coachella-demo-123` into the private `Festivals/coachella-2026/` (git-ignored, so not in this commit): `cp11` ferris wheel, `cp12` rainbow tower, `cp13` main entrance (pixel and ground positions copied as exported); bundle `version` 2, 13 control points, still piecewise. Leave-one-out RMS (piecewise) 16.4 m to 13.9 m (similarity 15.5 to 13.3, affine 16.6 to 14.0); the worst single point is still about 23 m, so the schematic map's limit stays. As an independent check, the old 10-point fit put the three landmarks 6.4 m (rainbow tower), 10.8 m (ferris wheel) and 13.1 m (main entrance) from where Natan placed them on satellite imagery, so the overlay inside the grounds was off by roughly 6 to 13 m before this merge. Not merged: the `coachella-demo-123` point Madison × Avenue 52 (79, 1237.6): with it the piecewise fit **folds** (`cp1`, `cp3`, `cp11` are almost collinear on the left edge), though similarity and affine accept it. The other `coachella-demo-123` points duplicate points already in `coachella-2026`. `swift test` 86 pass (it validates the bundle), Studio tests 63 pass, simulator render and road alignment re-checked. Backup of the previous manifest is in the session scratchpad only. The stage pins are still hand-placed.
2026-10-05 · Scheduler · STEP 1 of 2 DONE (lineup grid, set card, search-to-add; no phase number, it is the Phase 9 "Lineup" bullet pulled forward) · **Data and tooling:** `FestivalSet` gained optional `genre`, `blurb`, `image`; both validators (`FestivalValidator.swift`, `validate.js`) now check duplicate set ids, `endAt > startAt`, artist 1 to 80 characters, genre at most 40, blurb at most 280, image path and file, plus warnings for a set outside the festival dates or not at a stage-kind POI; `tools/make-demo-festival.swift` now writes 57 sample sets (3 stages, 3 days, cross-stage overlaps, sets past midnight); Studio has a **Lineup tab** (`lineup.js`, `lineup-tab.js`, `lineup.test.mjs`: CSV import with quotes, three separators, header or fixed columns, festival-local times, time-only ends that roll past midnight, a stage-name mapping step, generated ids, CSV round trip, replace or add) and keeps sets through open and export (artist photos are warned about, not written); `database.rules.json` tightens `setId` to `^[A-Za-z0-9_-]{1,40}$` on both plan nodes (31 rules tests; **not deployed**); `festy_schema.md` documents the set fields and how a set plan is stored. **Core (`Sources/FestyCore/Lineup.swift`):** festival days run from 06:00 local, `OverlapPacker`, `LineupLayout`, `Festival.search` (artist or stage, accent and case insensitive, artist matches first), `current`/`upcoming`/`overlapping`, `planItem(for:)` and `set(forPlan:)`. **App (`App/Schedule/`, `xcodegen generate` run):** `ScheduleHubView` (Lineup | List, + button) replaces the old sheet; `LineupGridView` (stages down the side and time across, flippable, sticky headers with `visualEffect`, day chips, now-line, a + that becomes a check); `SetCardView` (Add to schedule first, genre and blurb and photo when given, when and where, Show on map, Navigate, which crew members have it, sets at the same time with a clash warning); `AddToScheduleSheet` (search by artist or stage, add or remove several, Custom plan row); `FestivalClock` (festival time zone); a stage's "Now and next" in `PlaceDetailView`; `CrewModel` `addSet`/`removeSet`/`toggleSet`/`isOnMySchedule`/`crewHaving`, `savePlan` keeps `setId` and no longer creates a going intent for set plans, and a DEBUG `-mockNow` clock. **Verified in the simulator (iPhone 16, demo-fest, `-mockNow 2027-08-06T20:15`):** the grid in both orientations with the now-line and live outlines; add and remove from a block's +, the card and the search sheet (a stage name lists its sets; the 00:30 set sits under Friday); the clash warning; the List tab shows the added sets; Show on map closes the schedule and opens the stage; "Now and next" on the stage. **Tests:** `swift test` 104 pass, Studio 78 pass, rules 31 pass. **UNVERIFIED:** scroll feel and sticky headers on a real phone; a crew of several people (the mock crew has no plans yet; step 2 seeds them); set photos (no sample photo was used); the "times are in Pacific Time" note (the Mac is in that zone); real Firebase writes of `setId`; Studio's native CSV file picker. **Step 2 (to do):** `CrewPalette` (distinct colour per person), `DayColumnsView` for Me and Crew (time down the side, one column per person, overlapping blocks side by side, hide or show people), mock-store plan seeding for the three friends, the Me | Crew | Lineup segments, and the user card's "Open full schedule" opening that person's column.
2026-10-05 · Scheduler · STEP 2 of 2 DONE · **Core (`Sources/FestyCore/Schedule.swift`):** `CrewPalette` (11 colours, taken in uid order so every phone agrees, a person keeps their profile colour unless someone before them has it, then the first free one), `ScheduleResolver` (a plan from the lineup draws the live set title and times, else its own copy; a plan with no end gets 30 minutes), `DayLayout` (side-by-side lanes inside one column, a short plan is judged at 30 minutes so it can't hide the next), `ScheduleDays` (lineup days plus every planned day, today when empty, the day to open on, the hour-aligned window), `LineupDay.containing`, and `MockLocationStore.seedMemberPlans`/`seedCrewPlans`. **App (`App/Schedule/`):** `StickyScrollGrid` (the two-way scroll with pinned headers, now shared by the lineup grid and the day view) and `DayChips`; `DayColumnsView` (hours down the side, one column per person with a coloured header, overlapping blocks side by side, a red now-line, scrolls to now or to the first block, lineup sets solid and hand-typed plans a lighter wash with a colour edge); `ScheduleHubView` is now **Me | Crew | Lineup | List** (the Crew tab has a Crew column for shared plans, then everyone, with chips to hide or show people); `PersonScheduleView` opens from a friend's card ("Open full schedule"), read-only but their sets open a card that can add the same set to mine; `PlanInfoView` for someone else's hand-typed plan; `CrewModel+Schedule.swift` (people, names, colours, columns, blocks). The user card's "next 24 hours" now uses the schedule clock and festival time zone, and says the day when it isn't today. `-mockCrew` seeds Ava, Milo and Zoe with sets from the lineup (about a quarter each, offset so they overlap), a plain "Dinner at the van" for Milo and a shared "Meet at the entrance". **Verified in the simulator (demo-fest, `-mockNow 2027-08-06T20:15`):** Me (empty hint; then two overlapping sets side by side, with stage and times); Crew (Crew, You, Ava red, Milo teal, Zoe yellow with dark text; sticky column headers and hour gutter; plain plans styled differently; horizontal scroll); Ava's own schedule from her card; her set opening a card that lists her in Crew with her colour and the sets at the same time; the card's next 24 hours. **Tests:** `swift test` 116 pass, Studio 78, rules 31. **UNVERIFIED:** a real phone (scroll feel, pinned headers); more than four columns or very crowded days; tapping a hand-typed plan to edit it (the path is unchanged code); hiding and showing people with the chips (built, not tapped); the Me tab on a festival day with no sets; portrait versus landscape; real Firebase writes.
2026-10-06 · Map · ZOOM BUTTONS · a + and − pill at the bottom left of the crew map (`CrewMapView.zoomButtons`, `MapController.zoom(in:)`), as an alternative to pinching: each tap halves or doubles the camera height over the same spot, keeping heading and tilt, clamped between 60 m and 3,000 km. While the map follows me MapKit ignores `setCamera` and resuming follow resets the zoom, so in follow mode the camera zoom range is squeezed to the new height for a second and then restored (follow stays on, pinching stays free). Verified on an iPhone 16e simulator: + zooms in about 2x, − twice zooms out about 4x, and with follow on one + still zooms with the follow button staying lit. UNVERIFIED: a real phone, heading-up mode with the zoom, and very rapid repeated taps. The pill sits above the navigation card when one is showing.

## Check closure (2026-12-03)

| Check (file:line) | State | Evidence or reason |
|---|---|---|
| docs/plan-archive.md:347 compass appearing on map rotation (simulator cannot rotate) | WAIVED (Natan 2026-12-03, not validated in real life) | rotation gesture on phone not run |
| docs/plan-archive.md:348 heading-up map turning and cone direction | WAIVED (Natan 2026-12-03, not validated in real life) | compass heading on phone not run |
| docs/plan-archive.md:449 pinch and rotate smoothness | WAIVED (Natan 2026-12-03, not validated in real life) | pinch/rotate gestures not run |
