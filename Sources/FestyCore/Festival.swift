import Foundation
import CoreLocation

// MARK: - Bundle format (see plan.md section 4; festival.json decodes straight into these)

public struct FestivalOverlaySpec: Codable, Equatable, Sendable {
    public var image: String
    public var pixelWidth: Int
    public var pixelHeight: Int
    public var model: GeoModel
    public var defaultOpacity: Double?
    public var controlPoints: [ControlPoint]
    /// Studio-only: a same-size image with the icons left in, used for auto-detection. The app never loads it.
    public var detectImage: String?

    public init(image: String, pixelWidth: Int, pixelHeight: Int, model: GeoModel, defaultOpacity: Double? = nil,
                controlPoints: [ControlPoint], detectImage: String? = nil) {
        self.image = image; self.pixelWidth = pixelWidth; self.pixelHeight = pixelHeight; self.model = model
        self.defaultOpacity = defaultOpacity; self.controlPoints = controlPoints; self.detectImage = detectImage
    }
}

public struct FestivalKind: Codable, Equatable, Sendable, Identifiable {
    public enum Priority: String, Codable, Sendable { case required, high, low }

    public var id: String
    public var name: String
    /// Icon file cut from the festival map, relative to the bundle folder.
    public var icon: String?
    /// SF Symbol shown when there is no icon file.
    public var symbol: String?
    public var tint: String?
    public var priority: Priority
    /// Metres; the app's default arrival radius applies when absent.
    public var arrivalRadius: Double?

    public init(id: String, name: String, icon: String? = nil, symbol: String? = nil, tint: String? = nil,
                priority: Priority = .low, arrivalRadius: Double? = nil) {
        self.id = id; self.name = name; self.icon = icon; self.symbol = symbol; self.tint = tint
        self.priority = priority; self.arrivalRadius = arrivalRadius
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        icon = try c.decodeIfPresent(String.self, forKey: .icon)
        symbol = try c.decodeIfPresent(String.self, forKey: .symbol)
        tint = try c.decodeIfPresent(String.self, forKey: .tint)
        priority = try c.decodeIfPresent(Priority.self, forKey: .priority) ?? .low
        arrivalRadius = try c.decodeIfPresent(Double.self, forKey: .arrivalRadius)
    }
}

public struct FestivalPOI: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var kind: String
    public var name: String
    public var px: Double?
    public var py: Double?
    /// A surveyed position wins over the one drawn on the map.
    public var lat: Double?
    public var lng: Double?
    public var icon: String?
    public var note: String?

    public init(id: String, kind: String, name: String, px: Double? = nil, py: Double? = nil,
                lat: Double? = nil, lng: Double? = nil, icon: String? = nil, note: String? = nil) {
        self.id = id; self.kind = kind; self.name = name; self.px = px; self.py = py
        self.lat = lat; self.lng = lng; self.icon = icon; self.note = note
    }
}

public struct FestivalSet: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var artist: String
    public var poiId: String
    public var startAt: Int64
    public var endAt: Int64
    /// Optional artist-card extras. `image` is a path inside the bundle folder.
    public var genre: String?
    public var blurb: String?
    public var image: String?

    public init(id: String, artist: String, poiId: String, startAt: Int64, endAt: Int64,
                genre: String? = nil, blurb: String? = nil, image: String? = nil) {
        self.id = id; self.artist = artist; self.poiId = poiId; self.startAt = startAt; self.endAt = endAt
        self.genre = genre; self.blurb = blurb; self.image = image
    }
}

public struct FestivalManifest: Codable, Equatable, Sendable {
    public static let supportedSchemaVersion = 1

    public var schemaVersion: Int
    public var id: String
    public var version: Int
    public var name: String
    public var timeZone: String
    public var startsAt: Int64
    public var endsAt: Int64
    public var overlay: FestivalOverlaySpec
    public var kinds: [FestivalKind]
    public var pois: [FestivalPOI]
    public var sets: [FestivalSet]

    public init(schemaVersion: Int = supportedSchemaVersion, id: String, version: Int, name: String, timeZone: String,
                startsAt: Int64, endsAt: Int64, overlay: FestivalOverlaySpec, kinds: [FestivalKind],
                pois: [FestivalPOI], sets: [FestivalSet] = []) {
        self.schemaVersion = schemaVersion; self.id = id; self.version = version; self.name = name
        self.timeZone = timeZone; self.startsAt = startsAt; self.endsAt = endsAt; self.overlay = overlay
        self.kinds = kinds; self.pois = pois; self.sets = sets
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try c.decode(Int.self, forKey: .schemaVersion)
        id = try c.decode(String.self, forKey: .id)
        version = try c.decode(Int.self, forKey: .version)
        name = try c.decode(String.self, forKey: .name)
        timeZone = try c.decode(String.self, forKey: .timeZone)
        startsAt = try c.decode(Int64.self, forKey: .startsAt)
        endsAt = try c.decode(Int64.self, forKey: .endsAt)
        overlay = try c.decode(FestivalOverlaySpec.self, forKey: .overlay)
        kinds = try c.decode([FestivalKind].self, forKey: .kinds)
        pois = try c.decode([FestivalPOI].self, forKey: .pois)
        sets = try c.decodeIfPresent([FestivalSet].self, forKey: .sets) ?? []
    }

    public static let fileName = "festival.json"

    /// Reads `festival.json` from a bundle folder.
    public static func read(from directory: URL) throws -> FestivalManifest {
        let url = directory.appendingPathComponent(fileName)
        let data: Data
        do { data = try Data(contentsOf: url) } catch { throw FestivalError.unreadable("\(fileName): \(error.localizedDescription)") }
        do { return try JSONDecoder().decode(FestivalManifest.self, from: data) } catch {
            throw FestivalError.malformed(Self.describe(error))
        }
    }

    private static func describe(_ error: Error) -> String {
        guard let e = error as? DecodingError else { return error.localizedDescription }
        func at(_ c: DecodingError.Context) -> String {
            let path = c.codingPath.map { $0.intValue.map { "[\($0)]" } ?? ".\($0.stringValue)" }.joined()
            return path.hasPrefix(".") ? String(path.dropFirst()) : (path.isEmpty ? "the top level" : path)
        }
        switch e {
        case .keyNotFound(let key, let c): return "missing \"\(key.stringValue)\" at \(at(c))"
        case .typeMismatch(_, let c), .valueNotFound(_, let c), .dataCorrupted(let c): return "\(c.debugDescription) at \(at(c))"
        @unknown default: return "\(e)"
        }
    }
}

public enum FestivalError: Error, Equatable, Sendable, LocalizedError {
    case unreadable(String)
    case malformed(String)
    case invalid(FestivalIssue)

    public var errorDescription: String? {
        switch self {
        case .unreadable(let m): "Can't read the festival: \(m)"
        case .malformed(let m): "festival.json is malformed: \(m)"
        case .invalid(let issue): "\(issue.path): \(issue.message)"
        }
    }
}

// MARK: - Loaded festival

public struct ResolvedPOI: Equatable, Sendable, Identifiable {
    public let poi: FestivalPOI
    public let coordinate: CLLocationCoordinate2D
    public let kind: FestivalKind
    public var id: String { poi.id }
    public var surveyed: Bool { poi.lat != nil }

    public static func == (l: ResolvedPOI, r: ResolvedPOI) -> Bool {
        l.poi == r.poi && l.kind == r.kind
            && l.coordinate.latitude == r.coordinate.latitude && l.coordinate.longitude == r.coordinate.longitude
    }
}

public struct Festival: Sendable {
    public let manifest: FestivalManifest
    /// Bundle folder; icon and image paths resolve against it.
    public let directory: URL
    public let georef: Georeference
    /// By POI id.
    public let pois: [String: ResolvedPOI]
    public var id: String { manifest.id }

    private init(manifest: FestivalManifest, directory: URL, georef: Georeference) {
        self.manifest = manifest; self.directory = directory; self.georef = georef
        let kinds = Dictionary(manifest.kinds.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var resolved: [String: ResolvedPOI] = [:]
        for poi in manifest.pois {
            guard let kind = kinds[poi.kind] else { continue }
            let coordinate: CLLocationCoordinate2D
            if let lat = poi.lat, let lng = poi.lng {
                coordinate = CLLocationCoordinate2D(latitude: lat, longitude: lng)
            } else {
                coordinate = georef.coordinate(px: poi.px ?? 0, py: poi.py ?? 0)
            }
            resolved[poi.id] = ResolvedPOI(poi: poi, coordinate: coordinate, kind: kind)
        }
        self.pois = resolved
    }

    /// Decodes, validates, fits and resolves. Throws the first validation error; `FestivalValidator` lists them all.
    public static func load(from directory: URL) throws -> Festival {
        let manifest = try FestivalManifest.read(from: directory)
        let (issues, georef) = FestivalValidator.check(manifest, directory: directory)
        if let first = issues.first(where: { $0.severity == .error }) { throw FestivalError.invalid(first) }
        guard let georef else { throw FestivalError.malformed("overlay can't be fitted") }
        return Festival(manifest: manifest, directory: directory, georef: georef)
    }

    public func kind(_ id: String) -> FestivalKind? { manifest.kinds.first { $0.id == id } }

    public func ref(_ poiId: String) -> PlaceRef { .poi(eventId: id, poiId: poiId) }

    public func poi(for ref: PlaceRef) -> ResolvedPOI? {
        guard case .poi(let eventId, let poiId) = ref, eventId == id else { return nil }
        return pois[poiId]
    }

    /// Image width and height in pixels.
    public var imageSize: (width: Double, height: Double) {
        (Double(manifest.overlay.pixelWidth), Double(manifest.overlay.pixelHeight))
    }

    /// The image corners on the ground: top-left, top-right, bottom-right, bottom-left.
    public var corners: [CLLocationCoordinate2D] {
        georef.corners(width: imageSize.width, height: imageSize.height)
    }

    /// Overlay corners plus every venue.
    public var bounds: (north: Double, south: Double, east: Double, west: Double) {
        let all = corners + pois.values.map(\.coordinate)
        return (all.map(\.latitude).max() ?? 0, all.map(\.latitude).min() ?? 0,
                all.map(\.longitude).max() ?? 0, all.map(\.longitude).min() ?? 0)
    }

    /// The venues of one kind nearest to a point, closest first.
    public func nearest(kind: String, to c: CLLocationCoordinate2D, limit: Int = 1) -> [ResolvedPOI] {
        let here = CLLocation(latitude: c.latitude, longitude: c.longitude)
        let ranked = pois.values.filter { $0.poi.kind == kind }.map { poi in
            (poi, here.distance(from: CLLocation(latitude: poi.coordinate.latitude, longitude: poi.coordinate.longitude)))
        }
        return ranked.sorted { ($0.1, $0.0.id) < ($1.1, $1.0.id) }.prefix(limit).map(\.0)
    }

    public func arrivalRadius(for poi: ResolvedPOI) -> Double { poi.kind.arrivalRadius ?? Arrival.radiusMeters }

    /// The ground point under the middle of the picture.
    public var center: CLLocationCoordinate2D {
        georef.coordinate(px: imageSize.width / 2, py: imageSize.height / 2)
    }

    /// DEBUG aid: moves the whole festival so its centre sits at `center`, keeping metre offsets. Not persisted.
    public func relocated(to newCenter: CLLocationCoordinate2D) throws -> Festival {
        let old = self.center
        /// Metres per degree on the WGS84 ellipsoid (the same ground the distance maths measures), so offsets keep their length at any latitude.
        func metersPerDegree(_ lat: Double) -> (north: Double, east: Double) {
            let p = lat * .pi / 180
            return (111_132.92 - 559.82 * cos(2 * p) + 1.175 * cos(4 * p),
                    111_412.84 * cos(p) - 93.5 * cos(3 * p) + 0.118 * cos(5 * p))
        }
        let from = metersPerDegree(old.latitude), to = metersPerDegree(newCenter.latitude)
        func move(_ lat: Double, _ lng: Double) -> (lat: Double, lng: Double) {
            let dN = (lat - old.latitude) * from.north
            let dE = (lng - old.longitude) * from.east
            return (newCenter.latitude + dN / to.north, newCenter.longitude + dE / to.east)
        }
        var m = manifest
        m.overlay.controlPoints = m.overlay.controlPoints.map { p in
            var q = p
            let r = move(p.lat, p.lng)
            q.lat = r.lat; q.lng = r.lng
            return q
        }
        m.pois = m.pois.map { p in
            guard let lat = p.lat, let lng = p.lng else { return p }
            var q = p
            let r = move(lat, lng)
            q.lat = r.lat; q.lng = r.lng
            return q
        }
        let georef = try Georeference.fit(m.overlay.controlPoints, model: m.overlay.model, imageSize: imageSize)
        return Festival(manifest: m, directory: directory, georef: georef)
    }
}

public struct FestivalSummary: Equatable, Sendable, Identifiable {
    public let id: String
    public let name: String
    public let version: Int
    public let startsAt: Int64
    public let endsAt: Int64
    public let directory: URL
}

public enum FestivalCatalog {
    /// Every subfolder of `root` containing festival.json, sorted by start. Unreadable bundles are skipped (and logged).
    public static func scan(_ root: URL) -> [FestivalSummary] {
        let folders = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        var found: [FestivalSummary] = []
        for folder in folders where FileManager.default.fileExists(atPath: folder.appendingPathComponent(FestivalManifest.fileName).path) {
            do {
                let m = try FestivalManifest.read(from: folder)
                found.append(FestivalSummary(id: m.id, name: m.name, version: m.version, startsAt: m.startsAt, endsAt: m.endsAt, directory: folder))
            } catch {
                NSLog("Festy: skipping festival bundle %@: %@", folder.lastPathComponent, error.localizedDescription)
            }
        }
        return found.sorted { ($0.startsAt, $0.id) < ($1.startsAt, $1.id) }
    }
}
