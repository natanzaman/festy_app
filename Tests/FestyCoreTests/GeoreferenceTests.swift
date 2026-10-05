import XCTest
import CoreLocation
#if canImport(MapKit)
import MapKit
#endif
@testable import FestyCore

enum RepoPaths {
    static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    static let georefFixture = root.appendingPathComponent("Tests/Fixtures/georef-cases.json")
}

/// A known map to fit against: pixels -> map points by rotation, scale and shift, plus an optional smooth bend.
struct SyntheticMap {
    var origin = CLLocationCoordinate2D(latitude: 37.7694, longitude: -122.4862)
    var metersPerPixel = 0.25
    var rotationDegrees = 12.0
    var bendMeters = 0.0
    var size = (width: 2400.0, height: 1600.0)

    func mapPoint(_ u: Double, _ v: Double) -> MapPoint {
        let mpp = WebMercator.metersPerPoint(atLatitude: origin.latitude)
        let s = metersPerPixel / mpp
        let t = rotationDegrees * .pi / 180
        let o = WebMercator.project(origin)
        let bend = bendMeters / mpp * sin(.pi * v / size.height)
        return MapPoint(x: o.x + s * (cos(t) * u - sin(t) * v) + bend, y: o.y + s * (sin(t) * u + cos(t) * v))
    }

    func point(_ id: String, _ u: Double, _ v: Double) -> ControlPoint {
        let c = WebMercator.unproject(mapPoint(u, v))
        return ControlPoint(id: id, px: u, py: v, lat: c.latitude, lng: c.longitude)
    }

    /// Eight irregular points around the edge plus the middle (no four on one circle).
    func eightPoints() -> [ControlPoint] {
        [(120, 95), (1190, 60), (2310, 140), (2280, 820), (2330, 1490), (1150, 1530), (95, 1440), (260, 780), (1330, 690)]
            .enumerated().map { point("p\($0.offset)", $0.element.0, $0.element.1) }
    }
}

final class GeoreferenceTests: XCTestCase {
    func testMercatorRoundTrip() {
        for lat in [-70.0, -33.9, 0, 37.7694, 51.5, 69.0] {
            let c = CLLocationCoordinate2D(latitude: lat, longitude: lat * 2.5)
            let back = WebMercator.unproject(WebMercator.project(c))
            XCTAssertEqual(back.latitude, c.latitude, accuracy: 1e-9)
            XCTAssertEqual(back.longitude, c.longitude, accuracy: 1e-9)
        }
    }

    #if canImport(MapKit)
    func testMercatorMatchesMapKit() {
        for lat in [-60.0, 0, 37.7694, 60] {
            let c = CLLocationCoordinate2D(latitude: lat, longitude: -122.4862)
            let mine = WebMercator.project(c), apple = MKMapPoint(c)
            XCTAssertEqual(mine.x, apple.x, accuracy: abs(apple.x) * 1e-6)
            XCTAssertEqual(mine.y, apple.y, accuracy: abs(apple.y) * 1e-6)
        }
    }
    #endif

    /// Checked against real ground distance (CoreLocation), not MKMetersPerMapPointAtLatitude: Apple's function is
    /// off from the ellipsoid by 0.3% at 38° and 0.7% at the equator, while this formula stays within 0.3% to 60°.
    func testMetersPerPointMatchesGroundDistance() {
        for lat in [0.0, 20, 37.7694, 50, 60] {
            let ground = CLLocation(latitude: lat, longitude: 0).distance(from: CLLocation(latitude: lat, longitude: 1))
                / (WebMercator.worldSize / 360)
            XCTAssertEqual(WebMercator.metersPerPoint(atLatitude: lat), ground, accuracy: ground * 0.003, "lat \(lat)")
        }
    }

    func testRecoversSyntheticMap() throws {
        let map = SyntheticMap()
        let pts = map.eightPoints()
        for model in [GeoModel.affine, .similarity, .piecewise] {
            let g = try Georeference.fit(pts, model: model, imageSize: map.size)
            let rms = sqrt(g.residualsMeters.values.map { $0 * $0 }.reduce(0, +) / Double(pts.count))
            XCTAssertLessThan(rms, 0.05, "\(model)")
            let probe = g.mapPoint(px: 700, py: 1100), truth = map.mapPoint(700, 1100)
            XCTAssertEqual(hypot(probe.x - truth.x, probe.y - truth.y) * WebMercator.metersPerPoint(atLatitude: 37.77), 0, accuracy: 0.05, "\(model)")
        }
    }

    func testSimilarityWithTwoPoints() throws {
        let map = SyntheticMap()
        let g = try Georeference.fit([map.point("a", 100, 100), map.point("b", 2000, 1300)], model: .similarity, imageSize: map.size)
        let probe = g.mapPoint(px: 1000, py: 400), truth = map.mapPoint(1000, 400)
        XCTAssertEqual(hypot(probe.x - truth.x, probe.y - truth.y) * 0.118, 0, accuracy: 0.05)
        XCTAssertNil(g.leaveOneOutRmsMeters, "one point left can't fit a similarity")
    }

    func testNotEnoughPoints() {
        let map = SyntheticMap()
        let two = [map.point("a", 0, 0), map.point("b", 100, 100)]
        XCTAssertThrowsError(try Georeference.fit(two, model: .affine, imageSize: map.size)) {
            XCTAssertEqual($0 as? GeoreferenceError, .notEnoughPoints(needed: 3, got: 2))
        }
        XCTAssertThrowsError(try Georeference.fit(Array(map.eightPoints().prefix(5)), model: .piecewise, imageSize: map.size)) {
            XCTAssertEqual($0 as? GeoreferenceError, .notEnoughPoints(needed: 6, got: 5))
        }
    }

    func testCollinearIsDegenerate() {
        let map = SyntheticMap()
        let line = [map.point("a", 0, 0), map.point("b", 500, 500), map.point("c", 1000, 1000)]
        for model in [GeoModel.affine, .piecewise] {
            let pts = model == .piecewise ? line + line.map { ControlPoint(id: $0.id + "x", px: $0.px + 250, py: $0.py + 250, lat: $0.lat, lng: $0.lng) } : line
            XCTAssertThrowsError(try Georeference.fit(pts, model: model, imageSize: map.size)) {
                XCTAssertEqual($0 as? GeoreferenceError, .degenerate, "\(model)")
            }
        }
    }

    func testMirroredThrows() {
        // Flip east-west: pixel x grows to the west, so the fit has a negative determinant.
        var map = SyntheticMap()
        map.rotationDegrees = 0
        let pts = [map.point("a", 0, 0), map.point("b", 1000, 0), map.point("c", 0, 800)].map { p -> ControlPoint in
            var q = p
            let o = map.origin.longitude
            q.lng = o - (p.lng - o)
            return q
        }
        XCTAssertThrowsError(try Georeference.fit(pts, model: .affine, imageSize: map.size)) {
            XCTAssertEqual($0 as? GeoreferenceError, .mirrored)
        }
    }

    func testPixelCoordinateRoundTrip() throws {
        var map = SyntheticMap()
        map.bendMeters = 20
        let pts = map.eightPoints()
        for model in [GeoModel.similarity, .affine, .piecewise] {
            let g = try Georeference.fit(pts, model: model, imageSize: map.size)
            for (u, v) in [(10.0, 10.0), (700, 1100), (1200, 800), (2390, 1590), (1900, 300)] {
                let back = g.pixel(for: g.coordinate(px: u, py: v))
                XCTAssertEqual(back.x, u, accuracy: 1e-6, "\(model)")
                XCTAssertEqual(back.y, v, accuracy: 1e-6, "\(model)")
            }
        }
    }

    // MARK: Piecewise

    func testPiecewiseHitsEveryControlPoint() throws {
        var map = SyntheticMap()
        map.bendMeters = 30
        let pts = map.eightPoints()
        let g = try Georeference.fit(pts, model: .piecewise, imageSize: map.size)
        for p in pts {
            XCTAssertLessThan(g.residualsMeters[p.id]!, 1e-6)
            let c = g.coordinate(px: p.px, py: p.py)
            XCTAssertEqual(c.latitude, p.lat, accuracy: 1e-10)
            XCTAssertEqual(c.longitude, p.lng, accuracy: 1e-10)
        }
    }

    func testPiecewiseBeatsAffineOnBentMap() throws {
        var map = SyntheticMap()
        map.bendMeters = 30
        let pts = map.eightPoints()
        let affine = try Georeference.fit(pts, model: .affine, imageSize: map.size)
        let piece = try Georeference.fit(pts, model: .piecewise, imageSize: map.size)
        XCTAssertLessThan(piece.leaveOneOutRmsMeters!, affine.leaveOneOutRmsMeters!)
        // And away from the control points: the bend is rebuilt, the affine leaves it as error.
        func err(_ g: Georeference, _ u: Double, _ v: Double) -> Double {
            let m = g.mapPoint(px: u, py: v), t = map.mapPoint(u, v)
            return hypot(m.x - t.x, m.y - t.y) * 0.118
        }
        let probes: [(Double, Double)] = [(700, 800), (1700, 400), (1700, 1100), (500, 1200)]
        XCTAssertLessThan(probes.map { err(piece, $0.0, $0.1) }.reduce(0, +), probes.map { err(affine, $0.0, $0.1) }.reduce(0, +))
    }

    func testPiecewiseMeshCoversImage() throws {
        let map = SyntheticMap()
        let g = try Georeference.fit(map.eightPoints(), model: .piecewise, imageSize: map.size)
        XCTAssertFalse(g.triangles.isEmpty)
        var rng = SeededGenerator(seed: 7)
        for _ in 0..<2000 {
            let u = Double.random(in: 0...map.size.width, using: &rng), v = Double.random(in: 0...map.size.height, using: &rng)
            let hit = g.triangles.contains { t in
                // Same containment as the lookup, restated so the test fails if the mesh has a hole.
                let (a, b, c) = (t.pixel[0], t.pixel[1], t.pixel[2])
                let den = (b.y - c.y) * (a.x - c.x) + (c.x - b.x) * (a.y - c.y)
                let l0 = ((b.y - c.y) * (u - c.x) + (c.x - b.x) * (v - c.y)) / den
                let l1 = ((c.y - a.y) * (u - c.x) + (a.x - c.x) * (v - c.y)) / den
                return l0 >= -1e-9 && l1 >= -1e-9 && 1 - l0 - l1 >= -1e-9
            }
            XCTAssertTrue(hit, "pixel (\(u), \(v)) fell outside the mesh")
        }
    }

    func testSwappedPointsFold() {
        let map = SyntheticMap()
        var pts = map.eightPoints()
        // Swap where two neighbouring points sit on the ground.
        let (a, b) = (pts[1], pts[7])
        pts[1].lat = b.lat; pts[1].lng = b.lng
        pts[7].lat = a.lat; pts[7].lng = a.lng
        XCTAssertThrowsError(try Georeference.fit(pts, model: .piecewise, imageSize: map.size)) {
            guard case .folded(let ids)? = $0 as? GeoreferenceError else { return XCTFail("\($0)") }
            XCTAssertFalse(ids.isEmpty)
        }
    }

    // MARK: Leave-one-out

    func testLeaveOneOut() throws {
        let map = SyntheticMap()
        let three = try Georeference.fit(Array(map.eightPoints().prefix(3)), model: .affine, imageSize: map.size)
        XCTAssertNil(three.leaveOneOutRmsMeters)
        XCTAssertTrue(three.leaveOneOutMeters.isEmpty)

        let exact = try Georeference.fit(map.eightPoints(), model: .affine, imageSize: map.size)
        XCTAssertEqual(exact.leaveOneOutRmsMeters!, 0, accuracy: 0.01)
        XCTAssertEqual(exact.leaveOneOutMeters.count, 9)
    }

    func testLeaveOneOutSeesAClickError() throws {
        let map = SyntheticMap()
        var pts = map.eightPoints()
        pts[3].lat += 0.0001   // ~11 m north
        let g = try Georeference.fit(pts, model: .affine, imageSize: map.size)
        let worst = g.leaveOneOutMeters.max { $0.value < $1.value }!
        XCTAssertEqual(worst.key, "p3")
        XCTAssertGreaterThan(worst.value, 8)
    }

    func testAffineMapping() {
        let t = Affine2D.mapping(from: [(0, 0), (1, 0), (0, 1)], to: [(10, 20), (12, 20), (10, 23)])!
        XCTAssertEqual(t.apply(1, 1).x, 12, accuracy: 1e-12)
        XCTAssertEqual(t.apply(1, 1).y, 23, accuracy: 1e-12)
        XCTAssertNil(Affine2D.mapping(from: [(0, 0), (1, 1), (2, 2)], to: [(0, 0), (1, 0), (0, 1)]))
        let inv = t.inverted()!
        XCTAssertEqual(inv.apply(12, 23).x, 1, accuracy: 1e-12)
    }

    // MARK: Shared fixture (the JS port in Studio checks the same file)

    struct FixtureFile: Codable { var note: String; var cases: [FixtureCase] }
    struct FixtureCase: Codable {
        var name: String
        var model: GeoModel
        var imageSize: Size
        var points: [ControlPoint]
        var expected: Expected?
        var error: String?
        struct Size: Codable { var width: Double; var height: Double }
    }
    struct Expected: Codable {
        var a, b, c, d, tx, ty, rms: Double
        var leaveOneOutRms: Double?
        var triangles: [[Int]]?
        var samples: [Sample]?
    }
    struct Sample: Codable { var px, py, x, y: Double }

    private static let fixtureNote = "Frozen expected values from the Swift implementation (Georeference.swift); the Studio JS port must match. "
        + "Compare a,b,c,d,rms,leaveOneOutRms to 1e-6 relative (floor 1); tx,ty,samples x/y to 1e-4 map points. "
        + "triangles are sorted vertex-index triples: control points by array index, then the image corners TL,TR,BR,BL. "
        + "Regenerate only on purpose: FESTY_REGEN_FIXTURES=1 swift test --filter GeoreferenceTests/testFixtureCases"

    private static func fixtureInputs() -> [FixtureCase] {
        func box(_ name: String, _ model: GeoModel, _ pts: [ControlPoint], _ size: (width: Double, height: Double)) -> FixtureCase {
            FixtureCase(name: name, model: model, imageSize: .init(width: size.width, height: size.height), points: pts)
        }
        var stretched = SyntheticMap(); stretched.rotationDegrees = -25; stretched.metersPerPixel = 0.4
        // Affine with a different scale on each axis and a shear: only the affine model can recover this.
        func sheared(_ u: Double, _ v: Double, _ id: String) -> ControlPoint {
            let o = WebMercator.project(stretched.origin)
            let c = WebMercator.unproject(MapPoint(x: o.x + 1.9 * u + 0.35 * v, y: o.y + 0.2 * u + 1.4 * v))
            return ControlPoint(id: id, px: u, py: v, lat: c.latitude, lng: c.longitude)
        }
        let exact3 = [sheared(100, 80, "a"), sheared(1800, 150, "b"), sheared(900, 1200, "c")]

        let base = SyntheticMap()
        let noise: [(Double, Double)] = [(3e-6, -2e-6), (-4e-6, 5e-6), (2e-6, 3e-6), (-1e-6, -4e-6), (5e-6, 1e-6), (-3e-6, 2e-6)]
        let noisy6 = base.eightPoints().prefix(6).enumerated().map { i, p -> ControlPoint in
            var q = p; q.lat += noise[i].0; q.lng += noise[i].1; return q
        }
        let sim2 = [base.point("a", 150, 120), base.point("b", 2200, 1450)]
        let line3 = [base.point("a", 0, 0), base.point("b", 400, 400), base.point("c", 800, 800)]

        var bent = SyntheticMap(); bent.bendMeters = 30
        let bent8 = Array(bent.eightPoints().prefix(8))
        var swapped = bent8
        let (p1, p7) = (swapped[1], swapped[7])
        swapped[1].lat = p7.lat; swapped[1].lng = p7.lng; swapped[7].lat = p1.lat; swapped[7].lng = p1.lng

        let sz = base.size
        return [
            box("exact-affine-3", .affine, exact3, (2000, 1300)),
            box("noisy-affine-6", .affine, noisy6, sz),
            box("similarity-2", .similarity, sim2, sz),
            box("collinear", .affine, line3, sz),
            box("piecewise-bent-8", .piecewise, bent8, sz),
            box("piecewise-swapped", .piecewise, swapped, sz),
        ]
    }

    private static func solve(_ input: FixtureCase) -> FixtureCase {
        var out = input
        do {
            let g = try Georeference.fit(input.points, model: input.model, imageSize: (input.imageSize.width, input.imageSize.height))
            let rms = sqrt(g.residualsMeters.values.map { $0 * $0 }.reduce(0, +) / Double(input.points.count))
            var e = Expected(a: g.pixelToMap.a, b: g.pixelToMap.b, c: g.pixelToMap.c, d: g.pixelToMap.d,
                             tx: g.pixelToMap.tx, ty: g.pixelToMap.ty, rms: rms, leaveOneOutRms: g.leaveOneOutRmsMeters)
            let w = input.imageSize.width, h = input.imageSize.height
            let samples = [(0.0, 0.0), (w, h), (w / 2, h / 2), (w * 0.1, h * 0.9), (w * 0.9, h * 0.1), (w * 0.33, h * 0.4),
                           (w * 0.6, h * 0.7), (w * 0.75, h * 0.2), (w * 0.2, h * 0.55), (w * 0.5, h * 0.05)]
            e.samples = samples.map { s in let m = g.mapPoint(px: s.0, py: s.1); return Sample(px: s.0, py: s.1, x: m.x, y: m.y) }
            if input.model == .piecewise {
                // Name each vertex by its index: control points first, then the corners TL, TR, BR, BL.
                var verts: [(Double, Double)] = input.points.map { ($0.px, $0.py) }
                verts += [(0, 0), (w, 0), (w, h), (0, h)]
                let tris = g.triangles.map { t in
                    t.pixel.map { v in verts.firstIndex { $0.0 == v.x && $0.1 == v.y }! }.sorted()
                }.sorted { $0.lexicographicallyPrecedes($1) }
                e.triangles = tris
            }
            out.expected = e
        } catch GeoreferenceError.degenerate { out.error = "degenerate"
        } catch GeoreferenceError.mirrored { out.error = "mirrored"
        } catch GeoreferenceError.folded { out.error = "folded"
        } catch GeoreferenceError.notEnoughPoints { out.error = "notEnoughPoints"
        } catch { out.error = "\(error)" }
        return out
    }

    func testFixtureCases() throws {
        if ProcessInfo.processInfo.environment["FESTY_REGEN_FIXTURES"] == "1" {
            let file = FixtureFile(note: Self.fixtureNote, cases: Self.fixtureInputs().map(Self.solve))
            let enc = JSONEncoder()
            enc.outputFormatting = [.prettyPrinted, .sortedKeys]
            try FileManager.default.createDirectory(at: RepoPaths.georefFixture.deletingLastPathComponent(), withIntermediateDirectories: true)
            try enc.encode(file).write(to: RepoPaths.georefFixture)
            print("Wrote \(RepoPaths.georefFixture.path)")
        }
        let file = try JSONDecoder().decode(FixtureFile.self, from: Data(contentsOf: RepoPaths.georefFixture))
        XCTAssertGreaterThanOrEqual(file.cases.count, 6)

        func close(_ x: Double, _ e: Double, rel: Double = 1e-6, abs tol: Double? = nil, _ what: String) {
            let allowed = tol ?? rel * max(1, Swift.abs(e))
            XCTAssertLessThanOrEqual(Swift.abs(x - e), allowed, what)
        }
        for c in file.cases {
            let got = Self.solve(c)
            XCTAssertEqual(got.error, c.error, c.name)
            guard let e = c.expected, let g = got.expected else { continue }
            close(g.a, e.a, "\(c.name) a"); close(g.b, e.b, "\(c.name) b")
            close(g.c, e.c, "\(c.name) c"); close(g.d, e.d, "\(c.name) d")
            close(g.tx, e.tx, abs: 1e-4, "\(c.name) tx"); close(g.ty, e.ty, abs: 1e-4, "\(c.name) ty")
            close(g.rms, e.rms, "\(c.name) rms")
            XCTAssertEqual(g.leaveOneOutRms == nil, e.leaveOneOutRms == nil, "\(c.name) loo presence")
            if let x = g.leaveOneOutRms, let y = e.leaveOneOutRms { close(x, y, "\(c.name) loo") }
            XCTAssertEqual(g.triangles, e.triangles, "\(c.name) triangles")
            for (s, t) in zip(g.samples ?? [], e.samples ?? []) {
                close(s.x, t.x, abs: 1e-4, "\(c.name) sample x"); close(s.y, t.y, abs: 1e-4, "\(c.name) sample y")
            }
        }
        // The fixture must actually exercise each outcome.
        XCTAssertEqual(Set(file.cases.compactMap(\.error)), ["degenerate", "folded"])
        XCTAssertTrue(file.cases.contains { $0.model == .piecewise && $0.expected?.triangles?.isEmpty == false })
    }
}

/// Deterministic randomness so a failing pixel can be reproduced.
struct SeededGenerator: RandomNumberGenerator {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
}
