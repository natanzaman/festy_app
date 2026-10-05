import XCTest
import CoreLocation
@testable import FestyCore

extension RepoPaths {
    static var festivals: URL { root.appendingPathComponent("Festivals") }
    static var demo: URL { festivals.appendingPathComponent("demo-fest") }
    static var bent: URL { festivals.appendingPathComponent("demo-fest-bent") }
}

private func meters(_ a: CLLocationCoordinate2D, _ b: CLLocationCoordinate2D) -> Double {
    CLLocation(latitude: a.latitude, longitude: a.longitude).distance(from: CLLocation(latitude: b.latitude, longitude: b.longitude))
}

final class FestivalBundleTests: XCTestCase {
    /// How every future festival gets checked: drop it in Festivals/ and run `swift test`.
    func testEveryBundledFestivalIsValid() throws {
        let folders = FestivalCatalog.scan(RepoPaths.festivals)
        XCTAssertGreaterThanOrEqual(folders.count, 2)
        for f in folders {
            let issues = FestivalValidator.validate(directory: f.directory)
            for w in issues where w.severity == .warning { print("warning [\(f.id)] \(w.path): \(w.message)") }
            let errors = issues.filter { $0.severity == .error }
            XCTAssertTrue(errors.isEmpty, "\(f.id): " + errors.map { "\($0.path): \($0.message)" }.joined(separator: "; "))
            XCTAssertNoThrow(try Festival.load(from: f.directory), f.id)
        }
    }

    func testCatalogIsSortedAndSkipsBrokenBundles() throws {
        let tmp = try Scratch.make()
        try FileManager.default.copyItem(at: RepoPaths.demo, to: tmp.appendingPathComponent("a"))
        try FileManager.default.createDirectory(at: tmp.appendingPathComponent("broken"), withIntermediateDirectories: true)
        try Data("{ nope".utf8).write(to: tmp.appendingPathComponent("broken/festival.json"))
        let found = FestivalCatalog.scan(tmp)
        XCTAssertEqual(found.map(\.id), ["demo-fest"])
        XCTAssertEqual(found.first?.version, 1)
    }

    func testDemoFestival() throws {
        let f = try Festival.load(from: RepoPaths.demo)
        XCTAssertEqual(f.pois.count, 22)
        let rms = sqrt(f.georef.residualsMeters.values.map { $0 * $0 }.reduce(0, +) / Double(f.georef.residualsMeters.count))
        XCTAssertLessThan(rms, 0.5)

        // A point 1 m from Water 4 is nearest to it.
        let water4 = f.pois["water-4"]!.coordinate
        let probe = CLLocationCoordinate2D(latitude: water4.latitude + 1.0 / 111_320, longitude: water4.longitude)
        XCTAssertEqual(f.nearest(kind: "water", to: probe).first?.id, "water-4")
        XCTAssertEqual(f.nearest(kind: "water", to: probe, limit: 3).count, 3)
        XCTAssertTrue(f.nearest(kind: "nothing", to: probe).isEmpty)

        // Refs round-trip, and another festival's refs don't resolve here.
        let ref = f.ref("main-stage")
        XCTAssertEqual(ref.string, "poi:demo-fest:main-stage")
        XCTAssertEqual(f.poi(for: ref)?.poi.name, "Lands End")
        XCTAssertNil(f.poi(for: .poi(eventId: "other", poiId: "main-stage")))
        XCTAssertNil(f.poi(for: .pin("main-stage")))

        XCTAssertEqual(f.arrivalRadius(for: f.pois["main-stage"]!), 75)
        XCTAssertEqual(f.kind("water")?.priority, .low)
        let b = f.bounds
        XCTAssertGreaterThan(b.north, b.south)
        XCTAssertGreaterThan(b.east, b.west)
        for p in f.pois.values {
            XCTAssertTrue(p.coordinate.latitude <= b.north && p.coordinate.latitude >= b.south && p.coordinate.longitude <= b.east && p.coordinate.longitude >= b.west)
        }
    }

    func testSurveyedPositionWinsOverDrawnPosition() throws {
        let f = try Festival.load(from: RepoPaths.demo)
        let medic = f.pois["medic-hq"]!
        XCTAssertTrue(medic.surveyed)
        XCTAssertEqual(medic.coordinate.latitude, medic.poi.lat!)
        let drawn = f.georef.coordinate(px: medic.poi.px!, py: medic.poi.py!)
        XCTAssertEqual(meters(medic.coordinate, drawn), 10, accuracy: 0.6)
        XCTAssertFalse(f.pois["water-1"]!.surveyed)
    }

    func testRelocatedKeepsDistancesBetweenVenues() throws {
        let f = try Festival.load(from: RepoPaths.demo)
        let moved = try f.relocated(to: CLLocationCoordinate2D(latitude: 51.5, longitude: -0.14))
        XCTAssertEqual(meters(moved.center, CLLocationCoordinate2D(latitude: 51.5, longitude: -0.14)), 0, accuracy: 1)
        let ids = f.pois.keys.sorted()
        for (i, a) in ids.enumerated() { for b in ids[(i + 1)...] {
            let before = meters(f.pois[a]!.coordinate, f.pois[b]!.coordinate)
            let after = meters(moved.pois[a]!.coordinate, moved.pois[b]!.coordinate)
            XCTAssertEqual(before, after, accuracy: 0.5, "\(a) to \(b)")
        } }
    }

    func testBentMapPiecewiseLandsWithinTwoMetres() throws {
        struct Truth: Decodable { var pois: [String: Coord]; struct Coord: Decodable { var lat, lng: Double } }
        let truth = try JSONDecoder().decode(Truth.self, from: Data(contentsOf: RepoPaths.root.appendingPathComponent("Tests/Fixtures/demo-fest-bent-truth.json")))
        let f = try Festival.load(from: RepoPaths.bent)
        XCTAssertEqual(f.manifest.overlay.model, .piecewise)
        XCTAssertEqual(f.pois.count, truth.pois.count)
        for (id, t) in truth.pois {
            let miss = meters(f.pois[id]!.coordinate, CLLocationCoordinate2D(latitude: t.lat, longitude: t.lng))
            XCTAssertLessThan(miss, 2, "\(id) is \(miss) m off")
        }
        // The same eight points under a plain affine miss by far more: the squeeze can't be undone by one transform.
        let o = f.manifest.overlay
        let affine = try Georeference.fit(o.controlPoints, model: .affine, imageSize: f.imageSize)
        let worst = truth.pois.map { id, t -> Double in
            let p = f.pois[id]!.poi
            return meters(affine.coordinate(px: p.px!, py: p.py!), CLLocationCoordinate2D(latitude: t.lat, longitude: t.lng))
        }.max()!
        XCTAssertGreaterThan(worst, 10, "affine only misses by \(worst) m")
        // And the validator agrees it is the better model.
        let issues = FestivalValidator.validate(directory: RepoPaths.bent)
        XCTAssertTrue(issues.filter { $0.severity == .error }.isEmpty)
    }
}

final class PlaceRefTests: XCTestCase {
    func testRoundTrips() {
        for s in ["pin:abc", "pin:-Nx_9", "poi:demo-fest:main-stage", "poi:a:b"] {
            XCTAssertEqual(PlaceRef(s)?.string, s)
        }
        XCTAssertEqual(PlaceRef("pin:abc"), .pin("abc"))
        XCTAssertEqual(PlaceRef("poi:e:p"), .poi(eventId: "e", poiId: "p"))
        XCTAssertEqual(PlaceRef.pin("x").pinId, "x")
        XCTAssertNil(PlaceRef.poi(eventId: "e", poiId: "p").pinId)
        XCTAssertEqual(Pin.ref("k1"), "pin:k1")
    }

    func testRejectsBadRefs() {
        let long = String(repeating: "a", count: 41)
        for s in ["poi:a.b:c", "pin:", "foo:x", "", "pin", "poi:a", "poi:a:", "poi::b", "pin:\(long)", "poi:\(long):b", "poi:a:\(long)",
                  "pin:a:b", "poi:a:b:c", "pin:a b", "pin:a/b", "PIN:a", "pin:é"] {
            XCTAssertNil(PlaceRef(s), s)
        }
        XCTAssertNotNil(PlaceRef("pin:" + String(repeating: "a", count: 40)))
    }

    func testTimelineEntryPlace() {
        func entry(_ ref: String?) -> TimelineEntry {
            TimelineEntry(itemId: "i", owner: .crew, item: PlanItem(title: "t", startAt: 1, targetRef: ref, createdBy: "u"))
        }
        XCTAssertEqual(entry("pin:abc").place, .pin("abc"))
        XCTAssertEqual(entry("pin:abc").pinId, "abc")
        XCTAssertEqual(entry("poi:e:p").place, .poi(eventId: "e", poiId: "p"))
        XCTAssertNil(entry("poi:e:p").pinId)
        XCTAssertNil(entry(nil).place)
        XCTAssertNil(entry("garbage").place)
    }
}

final class FestivalValidatorTests: XCTestCase {
    /// Copies the demo bundle, lets the test edit its manifest, and validates the result.
    private func issues(from source: URL = RepoPaths.demo, _ edit: (inout FestivalManifest) -> Void) throws -> [FestivalIssue] {
        let dir = try Scratch.make().appendingPathComponent("bundle")
        try FileManager.default.copyItem(at: source, to: dir)
        var m = try FestivalManifest.read(from: dir)
        edit(&m)
        try JSONEncoder().encode(m).write(to: dir.appendingPathComponent("festival.json"))
        return FestivalValidator.validate(directory: dir)
    }

    private func errors(from source: URL = RepoPaths.demo, _ edit: (inout FestivalManifest) -> Void) throws -> [FestivalIssue] {
        try issues(from: source, edit).filter { $0.severity == .error }
    }

    private func assertError(_ list: [FestivalIssue], path: String, _ file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(list.contains { $0.path.hasPrefix(path) }, "expected an error at \(path), got \(list.map(\.path))", file: file, line: line)
    }

    func testBundledDemosHaveNoErrors() throws {
        XCTAssertTrue(try errors { _ in }.isEmpty)
        XCTAssertTrue(try errors(from: RepoPaths.bent) { _ in }.isEmpty)
    }

    func testMissingOrMalformedManifest() throws {
        let tmp = try Scratch.make()
        XCTAssertEqual(FestivalValidator.validate(directory: tmp).first?.severity, .error)
        try Data("{\"schemaVersion\": 1}".utf8).write(to: tmp.appendingPathComponent("festival.json"))
        let list = FestivalValidator.validate(directory: tmp)
        XCTAssertEqual(list.count, 1)
        XCTAssertThrowsError(try Festival.load(from: tmp))
    }

    func testIdentityAndTimeRules() throws {
        assertError(try errors { $0.schemaVersion = 2 }, path: "schemaVersion")
        assertError(try errors { $0.id = "bad id!" }, path: "id")
        assertError(try errors { $0.kinds[0].id = String(repeating: "k", count: 41) }, path: "kinds[0].id")
        assertError(try errors { $0.startsAt = $0.endsAt }, path: "startsAt")
        assertError(try errors { $0.timeZone = "Mars/Olympus" }, path: "timeZone")
    }

    func testKindIdsMustFitInAFestivalPinIcon() throws {
        assertError(try errors { $0.kinds[0].id = String(repeating: "k", count: 36) }, path: "kinds[0].id")
        XCTAssertFalse(try errors { $0.kinds[0].id = String(repeating: "k", count: 35); for i in $0.pois.indices where $0.pois[i].kind == "stage" { $0.pois[i].kind = String(repeating: "k", count: 35) } }
            .contains { $0.path == "kinds[0].id" })
    }

    func testDuplicatesAndReferences() throws {
        assertError(try errors { $0.kinds.append($0.kinds[0]) }, path: "kinds[6]")
        assertError(try errors { $0.pois.append($0.pois[0]) }, path: "pois[22]")
        assertError(try errors { $0.overlay.controlPoints.append($0.overlay.controlPoints[0]) }, path: "overlay.controlPoints[5]")
        assertError(try errors { $0.pois[0].kind = "nope" }, path: "pois[0].kind")
        assertError(try errors { $0.sets = [FestivalSet(id: "s1", artist: "A", poiId: "ghost", startAt: 1, endAt: 2)] }, path: "sets[0].poiId")
        XCTAssertTrue(try errors { $0.sets = [FestivalSet(id: "s1", artist: "A", poiId: "main-stage", startAt: 1, endAt: 2)] }.isEmpty)
    }

    func testFilesAndImage() throws {
        assertError(try errors { $0.overlay.image = "gone.png" }, path: "overlay.image")
        assertError(try errors { $0.kinds[0].icon = "icons/missing.png" }, path: "kinds[0].icon")
        assertError(try errors { $0.pois[0].icon = "icons/missing.png" }, path: "pois[0].icon")
        assertError(try errors { $0.overlay.image = "../outside.png" }, path: "overlay.image")
        assertError(try errors { $0.overlay.pixelWidth = 2000 }, path: "overlay.image")
        assertError(try errors { $0.overlay.pixelHeight = 0 }, path: "overlay.pixelWidth")
    }

    func testPoiPositions() throws {
        assertError(try errors { $0.pois[0].px = nil; $0.pois[0].py = nil; $0.pois[0].lat = nil; $0.pois[0].lng = nil }, path: "pois[0]")
        assertError(try errors { $0.pois[0].px = 2500 }, path: "pois[0].px")
        assertError(try errors { $0.pois[0].py = -1 }, path: "pois[0].px")
        assertError(try errors { $0.pois[0].lat = 95; $0.pois[0].lng = 0 }, path: "pois[0].lat")
        // lat/lng alone is a valid position.
        XCTAssertTrue(try errors { $0.pois[0].px = nil; $0.pois[0].py = nil; $0.pois[0].lat = 37.77; $0.pois[0].lng = -122.48 }.isEmpty)
    }

    func testFitErrors() throws {
        assertError(try errors { $0.overlay.controlPoints = Array($0.overlay.controlPoints.prefix(2)) }, path: "overlay.controlPoints")
        assertError(try errors { $0.overlay.model = .piecewise }, path: "overlay.controlPoints")  // demo has 5, piecewise needs 6
        assertError(try errors {
            // Three points on a pixel line.
            $0.overlay.controlPoints = Array($0.overlay.controlPoints.prefix(3)).enumerated().map { i, p in
                var q = p; q.px = Double(i) * 500; q.py = Double(i) * 500; return q
            }
        }, path: "overlay.controlPoints")
        assertError(try errors {
            // East and west reversed.
            $0.overlay.controlPoints = $0.overlay.controlPoints.map { var q = $0; q.lng = -122.4862 - (q.lng + 122.4862); return q }
        }, path: "overlay.controlPoints")
        let folded = try errors(from: RepoPaths.bent) {
            let a = $0.overlay.controlPoints[1], b = $0.overlay.controlPoints[5]
            $0.overlay.controlPoints[1].lat = b.lat; $0.overlay.controlPoints[1].lng = b.lng
            $0.overlay.controlPoints[5].lat = a.lat; $0.overlay.controlPoints[5].lng = a.lng
        }
        assertError(folded, path: "overlay.controlPoints")
        XCTAssertTrue(folded.first!.message.contains("folds"))
        XCTAssertThrowsError(try Festival.load(from: {
            let dir = try Scratch.make().appendingPathComponent("b")
            try FileManager.default.copyItem(at: RepoPaths.demo, to: dir)
            var m = try FestivalManifest.read(from: dir); m.schemaVersion = 9
            try JSONEncoder().encode(m).write(to: dir.appendingPathComponent("festival.json"))
            return dir
        }())) { XCTAssertTrue($0 is FestivalError) }
    }

    func testWarningsDoNotFail() throws {
        let far = try issues {
            // A surveyed position 100 m from where the map draws the venue.
            let f = $0.pois.firstIndex { $0.id == "water-1" }!
            $0.pois[f].lat = 37.7694 + 0.0009; $0.pois[f].lng = -122.4862
        }
        XCTAssertTrue(far.contains { $0.severity == .warning && $0.path.hasPrefix("pois[") })
        XCTAssertTrue(far.filter { $0.severity == .error }.isEmpty)

        let badClick = try issues { $0.overlay.controlPoints[4].lat += 0.0004 }   // the stage point, ~45 m off
        XCTAssertTrue(badClick.contains { $0.severity == .warning && $0.path.hasPrefix("overlay.controlPoints") })
    }

    func testPriorityAndSetsDecodeWithDefaults() throws {
        let json = """
        {"schemaVersion":1,"id":"x","version":1,"name":"X","timeZone":"UTC","startsAt":1,"endsAt":2,
         "overlay":{"image":"map.png","pixelWidth":10,"pixelHeight":10,"model":"similarity","controlPoints":[]},
         "kinds":[{"id":"k","name":"K"}],"pois":[]}
        """
        let m = try JSONDecoder().decode(FestivalManifest.self, from: Data(json.utf8))
        XCTAssertEqual(m.kinds[0].priority, .low)
        XCTAssertNil(m.kinds[0].arrivalRadius)
        XCTAssertTrue(m.sets.isEmpty)
    }
}

enum Scratch {
    static func make() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("festy-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }
}
