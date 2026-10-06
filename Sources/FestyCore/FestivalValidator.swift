import Foundation
import CoreLocation
import ImageIO

public struct FestivalIssue: Equatable, Sendable {
    public enum Severity: Sendable { case error, warning }
    public let severity: Severity
    public let message: String
    /// Where in the bundle, for example "pois[3].kind" or "overlay.image".
    public let path: String

    public init(_ severity: Severity, _ path: String, _ message: String) {
        self.severity = severity; self.path = path; self.message = message
    }
}

/// Checks a festival bundle against every rule in plan.md section 4. `swift test` runs it over `Festivals/`.
public enum FestivalValidator {
    /// Every issue found. Errors fail the build; warnings are advice.
    public static func validate(directory: URL) -> [FestivalIssue] {
        let manifest: FestivalManifest
        do { manifest = try FestivalManifest.read(from: directory) } catch {
            return [FestivalIssue(.error, FestivalManifest.fileName, error.localizedDescription)]
        }
        return check(manifest, directory: directory).issues
    }

    /// Validation plus the fitted overlay (nil when it can't be fitted), so `Festival.load` doesn't fit twice.
    static func check(_ m: FestivalManifest, directory: URL) -> (issues: [FestivalIssue], georef: Georeference?) {
        var issues: [FestivalIssue] = []
        func error(_ path: String, _ message: String) { issues.append(FestivalIssue(.error, path, message)) }
        func warn(_ path: String, _ message: String) { issues.append(FestivalIssue(.warning, path, message)) }

        if m.schemaVersion != FestivalManifest.supportedSchemaVersion {
            error("schemaVersion", "unsupported schemaVersion \(m.schemaVersion) (this app reads \(FestivalManifest.supportedSchemaVersion))")
        }

        // IDs
        func checkId(_ id: String, _ path: String) {
            if !PlaceRef.isValidId(id) { error(path, "\"\(id)\" is not a valid id (1-40 letters, digits, _ or -)") }
        }
        checkId(m.id, "id")
        for (i, k) in m.kinds.enumerated() {
            checkId(k.id, "kinds[\(i)].id")
            // A crew pin can wear the kind's icon as "fest:<id>", and pin icons are capped at 40 characters.
            if k.id.count > 35 { error("kinds[\(i)].id", "kind ids can be at most 35 characters (pins store \"fest:<id>\")") }
        }
        for (i, p) in m.pois.enumerated() { checkId(p.id, "pois[\(i)].id") }
        for (i, p) in m.overlay.controlPoints.enumerated() { checkId(p.id, "overlay.controlPoints[\(i)].id") }
        for (i, s) in m.sets.enumerated() { checkId(s.id, "sets[\(i)].id") }

        // Duplicates
        func duplicates(_ ids: [String], _ what: String, _ path: String) {
            var seen = Set<String>()
            for (i, id) in ids.enumerated() where !seen.insert(id).inserted { error("\(path)[\(i)].id", "duplicate \(what) id \"\(id)\"") }
        }
        duplicates(m.kinds.map(\.id), "kind", "kinds")
        duplicates(m.pois.map(\.id), "POI", "pois")
        duplicates(m.overlay.controlPoints.map(\.id), "control point", "overlay.controlPoints")

        // Times
        if m.startsAt >= m.endsAt { error("startsAt", "startsAt must be before endsAt") }
        if TimeZone(identifier: m.timeZone) == nil { error("timeZone", "\"\(m.timeZone)\" is not an IANA time zone") }

        // Image
        let o = m.overlay
        let w = Double(o.pixelWidth), h = Double(o.pixelHeight)
        if o.pixelWidth <= 0 || o.pixelHeight <= 0 { error("overlay.pixelWidth", "pixelWidth and pixelHeight must be positive") }
        checkFile(o.image, "overlay.image", directory, error: error)
        if let size = imagePixelSize(directory.appendingPathComponent(o.image)) {
            if size.width != o.pixelWidth || size.height != o.pixelHeight {
                error("overlay.image", "image is \(size.width)×\(size.height) px but pixelWidth/pixelHeight say \(o.pixelWidth)×\(o.pixelHeight)")
            }
            if max(size.width, size.height) > 4096 { warn("overlay.image", "long edge is \(max(size.width, size.height)) px; maps over 4096 px use a lot of memory") }
        } else if FileManager.default.fileExists(atPath: directory.appendingPathComponent(o.image).path) {
            error("overlay.image", "can't read \(o.image) as an image")
        }

        // Kinds
        let kindIds = Set(m.kinds.map(\.id))
        for (i, k) in m.kinds.enumerated() {
            if let icon = k.icon { checkFile(icon, "kinds[\(i)].icon", directory, error: error) }
            if let r = k.arrivalRadius, r <= 0 { error("kinds[\(i)].arrivalRadius", "arrivalRadius must be positive") }
        }

        // POIs
        for (i, p) in m.pois.enumerated() {
            let path = "pois[\(i)]"
            if !kindIds.contains(p.kind) { error("\(path).kind", "unknown kind \"\(p.kind)\"") }
            if let icon = p.icon { checkFile(icon, "\(path).icon", directory, error: error) }
            let hasPixel = p.px != nil && p.py != nil, hasGeo = p.lat != nil && p.lng != nil
            if !hasPixel && !hasGeo { error(path, "\"\(p.id)\" has no position (needs px+py or lat+lng)") }
            if hasPixel, let px = p.px, let py = p.py, !(0...w).contains(px) || !(0...h).contains(py) {
                error("\(path).px", "\"\(p.id)\" is at pixel (\(px), \(py)), outside the \(o.pixelWidth)×\(o.pixelHeight) image")
            }
            if let lat = p.lat, let lng = p.lng, !(-90...90).contains(lat) || !(-180...180).contains(lng) {
                error("\(path).lat", "\"\(p.id)\" has lat/lng out of range")
            }
        }

        // Sets
        let poiKinds = Dictionary(m.pois.map { ($0.id, $0.kind) }, uniquingKeysWith: { first, _ in first })
        for (i, s) in m.sets.enumerated() {
            let path = "sets[\(i)]"
            if let kind = poiKinds[s.poiId] {
                if kind != "stage" { warn("\(path).poiId", "set \"\(s.id)\" is at \"\(s.poiId)\", which is not a stage") }
            } else {
                error("\(path).poiId", "set \"\(s.id)\" points at missing POI \"\(s.poiId)\"")
            }
            let artist = s.artist.trimmingCharacters(in: .whitespacesAndNewlines)
            if artist.isEmpty { error("\(path).artist", "set \"\(s.id)\" has no artist name") }
            // The artist becomes the title of a schedule entry, and plan titles are capped at 80 characters.
            if artist.count > 80 { error("\(path).artist", "artist names can be at most 80 characters (they become the plan title)") }
            if s.endAt <= s.startAt { error("\(path).endAt", "set \"\(s.id)\" must end after it starts") }
            else if s.startAt < m.startsAt || s.endAt > m.endsAt {
                warn("\(path).startAt", "set \"\(s.id)\" is outside the festival dates")
            }
            if let genre = s.genre, genre.count > 40 { error("\(path).genre", "genre can be at most 40 characters") }
            if let blurb = s.blurb, blurb.count > 280 { error("\(path).blurb", "blurb can be at most 280 characters") }
            if let image = s.image { checkFile(image, "\(path).image", directory, error: error) }
        }
        duplicates(m.sets.map(\.id), "set", "sets")

        // Georeference
        let georef = fit(m, report: error)
        if let g = georef {
            if let rms = g.leaveOneOutRmsMeters {
                if rms > 10 { warn("overlay.controlPoints", String(format: "leave-one-out RMS is %.1f m (over 10 m): check for a misplaced point", rms)) }
                if o.model != .piecewise, rms > 8, o.controlPoints.count >= 6 {
                    warn("overlay.model", String(format: "leave-one-out RMS is %.1f m with %d points: try \"piecewise\"", rms, o.controlPoints.count))
                }
            }
            for (i, p) in o.controlPoints.enumerated() {
                if let e = g.leaveOneOutMeters[p.id], e > 20 {
                    warn("overlay.controlPoints[\(i)]", String(format: "\"%@\" is %.0f m off when left out (over 20 m): bad click or distorted map", p.id, e))
                }
            }
            for (i, p) in m.pois.enumerated() {
                guard let px = p.px, let py = p.py, let lat = p.lat, let lng = p.lng else { continue }
                let drawn = g.coordinate(px: px, py: py)
                let d = CLLocation(latitude: lat, longitude: lng).distance(from: CLLocation(latitude: drawn.latitude, longitude: drawn.longitude))
                if d > 25 { warn("pois[\(i)]", String(format: "surveyed position of \"%@\" is %.0f m from where the map draws it: add control points nearby", p.id, d)) }
            }
            let c = g.corners(width: w, height: h)
            let diagonal = CLLocation(latitude: c[0].latitude, longitude: c[0].longitude)
                .distance(from: CLLocation(latitude: c[2].latitude, longitude: c[2].longitude))
            if diagonal > 5000 { warn("overlay", String(format: "the overlay is %.1f km across: probably the wrong scale", diagonal / 1000)) }
        }
        return (issues, georef)
    }

    private static func fit(_ m: FestivalManifest, report: (String, String) -> Void) -> Georeference? {
        let o = m.overlay
        guard o.pixelWidth > 0, o.pixelHeight > 0 else { return nil }
        let needed = Georeference.minimumPoints[o.model] ?? 3
        guard o.controlPoints.count >= needed else {
            report("overlay.controlPoints", "model \"\(o.model.rawValue)\" needs at least \(needed) control points, found \(o.controlPoints.count)")
            return nil
        }
        for (i, p) in o.controlPoints.enumerated() where !(-90...90).contains(p.lat) || !(-180...180).contains(p.lng) {
            report("overlay.controlPoints[\(i)]", "\"\(p.id)\" has lat/lng out of range")
            return nil
        }
        do {
            return try Georeference.fit(o.controlPoints, model: o.model, imageSize: (Double(o.pixelWidth), Double(o.pixelHeight)))
        } catch GeoreferenceError.degenerate {
            report("overlay.controlPoints", "the control points lie on one line (or share a pixel): spread them around the map")
        } catch GeoreferenceError.mirrored {
            report("overlay.controlPoints", "the fit is mirrored: two points are probably swapped, or east and west are reversed")
        } catch GeoreferenceError.folded(let ids) {
            report("overlay.controlPoints", "the map folds over itself near \(ids.joined(separator: ", ")): two points are probably swapped or badly placed")
        } catch let failure {
            report("overlay.controlPoints", "can't fit the overlay: \(failure)")
        }
        return nil
    }

    /// Paths must stay inside the bundle folder and point at a real file.
    private static func checkFile(_ relative: String, _ path: String, _ directory: URL, error: (String, String) -> Void) {
        if relative.hasPrefix("/") || relative.split(separator: "/").contains("..") {
            error(path, "\"\(relative)\" must be a path inside the bundle folder")
        } else if !FileManager.default.fileExists(atPath: directory.appendingPathComponent(relative).path) {
            error(path, "file \"\(relative)\" is missing")
        }
    }

    static func imagePixelSize(_ url: URL) -> (width: Int, height: Int)? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int, let h = props[kCGImagePropertyPixelHeight] as? Int else { return nil }
        return (w, h)
    }
}
