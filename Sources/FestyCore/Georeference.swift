import Foundation
import CoreLocation

/// Web Mercator in MapKit's MKMapPoint units: the world is 2^28 points square, x east, y south.
public struct MapPoint: Equatable, Sendable {
    public var x: Double
    public var y: Double
    public init(x: Double, y: Double) { self.x = x; self.y = y }
}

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

    public init(a: Double, b: Double, c: Double, d: Double, tx: Double, ty: Double) {
        self.a = a; self.b = b; self.c = c; self.d = d; self.tx = tx; self.ty = ty
    }

    public func apply(_ x: Double, _ y: Double) -> (x: Double, y: Double) {
        (a * x + c * y + tx, b * x + d * y + ty)
    }

    public var determinant: Double { a * d - b * c }

    public func inverted() -> Affine2D? {
        let det = determinant
        guard abs(det) >= 1e-12 else { return nil }
        let ia = d / det, ib = -b / det, ic = -c / det, id = a / det
        return Affine2D(a: ia, b: ib, c: ic, d: id,
                        tx: -(ia * tx + ic * ty), ty: -(ib * tx + id * ty))
    }

    /// The exact affine taking three source points to three destination points (nil if the source is degenerate).
    public static func mapping(from s: [(x: Double, y: Double)], to d: [(x: Double, y: Double)]) -> Affine2D? {
        guard s.count == 3, d.count == 3 else { return nil }
        // Work in offsets from the first vertex: map points are ~1e8 and the differences are what matter.
        let du1 = s[1].x - s[0].x, dv1 = s[1].y - s[0].y
        let du2 = s[2].x - s[0].x, dv2 = s[2].y - s[0].y
        let det = du1 * dv2 - du2 * dv1
        guard abs(det) > 1e-12 else { return nil }
        let dx1 = d[1].x - d[0].x, dy1 = d[1].y - d[0].y
        let dx2 = d[2].x - d[0].x, dy2 = d[2].y - d[0].y
        let a = (dx1 * dv2 - dx2 * dv1) / det
        let c = (du1 * dx2 - du2 * dx1) / det
        let b = (dy1 * dv2 - dy2 * dv1) / det
        let dd = (du1 * dy2 - du2 * dy1) / det
        return Affine2D(a: a, b: b, c: c, d: dd,
                        tx: d[0].x - a * s[0].x - c * s[0].y,
                        ty: d[0].y - b * s[0].x - dd * s[0].y)
    }
}

public enum GeoModel: String, Codable, Sendable { case similarity, affine, piecewise }

public struct ControlPoint: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var px: Double
    public var py: Double
    public var lat: Double
    public var lng: Double
    public var note: String?

    public init(id: String, px: Double, py: Double, lat: Double, lng: Double, note: String? = nil) {
        self.id = id; self.px = px; self.py = py; self.lat = lat; self.lng = lng; self.note = note
    }
}

public enum GeoreferenceError: Error, Equatable, Sendable {
    case notEnoughPoints(needed: Int, got: Int)
    case degenerate
    case mirrored
    case folded(controlPointIds: [String])
}

/// One triangle of the rubber sheet: pixel triangle -> map triangle, as an exact affine.
public struct GeoTriangle: Equatable, Sendable {
    public let pixel: [(x: Double, y: Double)]     // 3 vertices
    public let map: [MapPoint]                     // the same 3 vertices on the ground
    public let pixelToMap: Affine2D
    public let mapToPixel: Affine2D

    public init(pixel: [(x: Double, y: Double)], map: [MapPoint], pixelToMap: Affine2D, mapToPixel: Affine2D) {
        self.pixel = pixel; self.map = map; self.pixelToMap = pixelToMap; self.mapToPixel = mapToPixel
    }

    public static func == (l: GeoTriangle, r: GeoTriangle) -> Bool {
        l.map == r.map && l.pixelToMap == r.pixelToMap && l.mapToPixel == r.mapToPixel
            && l.pixel.count == r.pixel.count
            && zip(l.pixel, r.pixel).allSatisfy { $0.x == $1.x && $0.y == $1.y }
    }
}

public struct Georeference: Equatable, Sendable {
    public let model: GeoModel
    /// Global least-squares fit: used by every model, and outside the mesh for piecewise.
    public let pixelToMap: Affine2D
    public let mapToPixel: Affine2D
    /// Empty unless model == .piecewise.
    public let triangles: [GeoTriangle]
    /// Fit error at each control point, in metres (always ~0 for piecewise).
    public let residualsMeters: [String: Double]
    /// Honest accuracy: for each point, re-fit without it and measure how far off it lands.
    /// A point is missing when too few points remain to fit.
    public let leaveOneOutMeters: [String: Double]
    public let leaveOneOutRmsMeters: Double?

    public static let minimumPoints: [GeoModel: Int] = [.similarity: 2, .affine: 3, .piecewise: 6]

    public static func fit(_ points: [ControlPoint], model: GeoModel,
                           imageSize: (width: Double, height: Double)) throws -> Georeference {
        let core = try fitCore(points, model: model, imageSize: imageSize)

        var residuals: [String: Double] = [:]
        for p in points {
            residuals[p.id] = errorMeters(core.mapPoint(px: p.px, py: p.py), p)
        }

        var loo: [String: Double] = [:]
        for (i, p) in points.enumerated() {
            var rest = points
            rest.remove(at: i)
            // A rubber sheet needs 6 points; with fewer left, fall back to a plain affine for this prediction.
            let m: GeoModel = (model == .piecewise && rest.count < 6) ? .affine : model
            guard rest.count >= minimumPoints[m]!,
                  let sub = try? fitCore(rest, model: m, imageSize: imageSize) else { continue }
            loo[p.id] = errorMeters(sub.mapPoint(px: p.px, py: p.py), p)
        }
        let looRms = loo.isEmpty ? nil : sqrt(loo.values.map { $0 * $0 }.reduce(0, +) / Double(loo.count))

        return Georeference(model: model, pixelToMap: core.pixelToMap, mapToPixel: core.mapToPixel,
                            triangles: core.triangles, residualsMeters: residuals,
                            leaveOneOutMeters: loo, leaveOneOutRmsMeters: looRms)
    }

    /// The triangle containing the pixel, else the global affine.
    public func mapPoint(px: Double, py: Double) -> MapPoint {
        for t in triangles where Self.contains(t.pixel.map { ($0.x, $0.y) }, px, py) {
            let r = t.pixelToMap.apply(px, py)
            return MapPoint(x: r.x, y: r.y)
        }
        let r = pixelToMap.apply(px, py)
        return MapPoint(x: r.x, y: r.y)
    }

    public func coordinate(px: Double, py: Double) -> CLLocationCoordinate2D {
        WebMercator.unproject(mapPoint(px: px, py: py))
    }

    /// The triangle containing the map point, else the global inverse.
    public func pixel(for c: CLLocationCoordinate2D) -> (x: Double, y: Double) {
        let p = WebMercator.project(c)
        for t in triangles where Self.contains(t.map.map { ($0.x, $0.y) }, p.x, p.y) {
            return t.mapToPixel.apply(p.x, p.y)
        }
        return mapToPixel.apply(p.x, p.y)
    }

    /// Image corners on the ground: top-left, top-right, bottom-right, bottom-left.
    public func corners(width: Double, height: Double) -> [CLLocationCoordinate2D] {
        [(0, 0), (width, 0), (width, height), (0, height)].map { coordinate(px: $0.0, py: $0.1) }
    }

    // MARK: - Fitting

    private struct Core {
        let pixelToMap: Affine2D
        let mapToPixel: Affine2D
        let triangles: [GeoTriangle]

        func mapPoint(px: Double, py: Double) -> MapPoint {
            for t in triangles where Georeference.contains(t.pixel.map { ($0.x, $0.y) }, px, py) {
                let r = t.pixelToMap.apply(px, py)
                return MapPoint(x: r.x, y: r.y)
            }
            let r = pixelToMap.apply(px, py)
            return MapPoint(x: r.x, y: r.y)
        }
    }

    private static func errorMeters(_ predicted: MapPoint, _ p: ControlPoint) -> Double {
        let actual = WebMercator.project(CLLocationCoordinate2D(latitude: p.lat, longitude: p.lng))
        return hypot(predicted.x - actual.x, predicted.y - actual.y) * WebMercator.metersPerPoint(atLatitude: p.lat)
    }

    private static func fitCore(_ points: [ControlPoint], model: GeoModel,
                                imageSize: (width: Double, height: Double)) throws -> Core {
        let needed = minimumPoints[model]!
        guard points.count >= needed else { throw GeoreferenceError.notEnoughPoints(needed: needed, got: points.count) }

        let global = try fitGlobal(points, similarity: model == .similarity)
        guard let inverse = global.inverted() else { throw GeoreferenceError.degenerate }
        guard model == .piecewise else { return Core(pixelToMap: global, mapToPixel: inverse, triangles: []) }

        return Core(pixelToMap: global, mapToPixel: inverse,
                    triangles: try rubberSheet(points, global: global, imageSize: imageSize))
    }

    /// Least-squares affine (or similarity) from pixels to map points, on mean-centred sums.
    private static func fitGlobal(_ points: [ControlPoint], similarity: Bool) throws -> Affine2D {
        let n = Double(points.count)
        let us = points.map(\.px), vs = points.map(\.py)
        let maps = points.map { WebMercator.project(CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lng)) }
        let ub = us.reduce(0, +) / n, vb = vs.reduce(0, +) / n
        let xb = maps.map(\.x).reduce(0, +) / n, yb = maps.map(\.y).reduce(0, +) / n

        var suu = 0.0, suv = 0.0, svv = 0.0, sux = 0.0, svx = 0.0, suy = 0.0, svy = 0.0
        for i in points.indices {
            let u = us[i] - ub, v = vs[i] - vb, x = maps[i].x - xb, y = maps[i].y - yb
            suu += u * u; suv += u * v; svv += v * v
            sux += u * x; svx += v * x; suy += u * y; svy += v * y
        }

        let a, b, c, d: Double
        if similarity {
            let s2 = suu + svv
            guard s2 > 1e-12 else { throw GeoreferenceError.degenerate }
            a = (sux + svy) / s2
            b = (suy - svx) / s2
            c = -b
            d = a
        } else {
            let det = suu * svv - suv * suv
            guard det > 1e-9 * (suu + svv) * (suu + svv) else { throw GeoreferenceError.degenerate }
            a = (svv * sux - suv * svx) / det
            c = (suu * svx - suv * sux) / det
            b = (svv * suy - suv * svy) / det
            d = (suu * svy - suv * suy) / det
        }
        let fit = Affine2D(a: a, b: b, c: c, d: d, tx: xb - a * ub - c * vb, ty: yb - b * ub - d * vb)
        // Pixel y and Mercator y both point down, so a real map never mirrors.
        guard fit.determinant >= 0 else { throw GeoreferenceError.mirrored }
        return fit
    }

    // MARK: - Rubber sheet

    private struct Vertex {
        let pixel: (x: Double, y: Double)
        let map: MapPoint
        let id: String?          // nil for the image corners added to cover the whole picture
    }

    private static func rubberSheet(_ points: [ControlPoint], global: Affine2D,
                                    imageSize: (width: Double, height: Double)) throws -> [GeoTriangle] {
        var verts = points.map {
            Vertex(pixel: ($0.px, $0.py),
                   map: WebMercator.project(CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lng)), id: $0.id)
        }
        // Two points on the same pixel would make the mesh meaningless.
        for i in verts.indices { for j in verts.indices where j > i {
            if hypot(verts[i].pixel.x - verts[j].pixel.x, verts[i].pixel.y - verts[j].pixel.y) < 1e-6 {
                throw GeoreferenceError.degenerate
            }
        } }
        let (w, h) = imageSize
        for corner in [(0.0, 0.0), (w, 0.0), (w, h), (0.0, h)] {
            if verts.contains(where: { hypot($0.pixel.x - corner.0, $0.pixel.y - corner.1) < 1 }) { continue }
            let m = global.apply(corner.0, corner.1)
            verts.append(Vertex(pixel: corner, map: MapPoint(x: m.x, y: m.y), id: nil))
        }

        var result: [GeoTriangle] = []
        for tri in delaunay(verts.map { $0.pixel }) {
            let vs = tri.map { verts[$0] }
            let pixel = vs.map { $0.pixel }
            let map = vs.map { $0.map }
            let pixelArea = area(pixel.map { ($0.x, $0.y) })
            // A sliver of three points on one pixel line covers nothing.
            if abs(pixelArea) < 1e-9 { continue }
            // Both spaces are y-down, so a faithful triangle keeps its orientation. A flip means the image folds over itself.
            let flipped = pixelArea * area(map.map { ($0.x, $0.y) }) <= 0
            if flipped { throw GeoreferenceError.folded(controlPointIds: vs.compactMap(\.id)) }
            guard let forward = Affine2D.mapping(from: pixel, to: map.map { ($0.x, $0.y) }),
                  let back = Affine2D.mapping(from: map.map { ($0.x, $0.y) }, to: pixel) else {
                throw GeoreferenceError.degenerate
            }
            result.append(GeoTriangle(pixel: pixel, map: map, pixelToMap: forward, mapToPixel: back))
        }
        return result
    }

    /// Twice the signed area.
    private static func area(_ t: [(Double, Double)]) -> Double {
        (t[1].0 - t[0].0) * (t[2].1 - t[0].1) - (t[2].0 - t[0].0) * (t[1].1 - t[0].1)
    }

    /// Barycentric containment test (ε = 1e-9), relative to the last vertex so large map coordinates keep their precision.
    private static func contains(_ t: [(Double, Double)], _ qx: Double, _ qy: Double) -> Bool {
        let den = (t[1].1 - t[2].1) * (t[0].0 - t[2].0) + (t[2].0 - t[1].0) * (t[0].1 - t[2].1)
        guard den != 0 else { return false }
        let l0 = ((t[1].1 - t[2].1) * (qx - t[2].0) + (t[2].0 - t[1].0) * (qy - t[2].1)) / den
        let l1 = ((t[2].1 - t[0].1) * (qx - t[2].0) + (t[0].0 - t[2].0) * (qy - t[2].1)) / den
        let l2 = 1 - l0 - l1
        let eps = 1e-9
        return l0 >= -eps && l1 >= -eps && l2 >= -eps
    }

    /// Bowyer–Watson Delaunay triangulation, O(n²): fine for the few dozen control points a map has.
    /// Returns vertex-index triples.
    private static func delaunay(_ pts: [(x: Double, y: Double)]) -> [[Int]] {
        let n = pts.count
        let minX = pts.map(\.x).min()!, maxX = pts.map(\.x).max()!
        let minY = pts.map(\.y).min()!, maxY = pts.map(\.y).max()!
        let span = max(maxX - minX, maxY - minY, 1) * 100
        let cx = (minX + maxX) / 2, cy = (minY + maxY) / 2
        var all = pts
        all.append((cx - span, cy - span))
        all.append((cx + span, cy - span))
        all.append((cx, cy + span))

        func inCircle(_ t: [Int], _ p: (x: Double, y: Double)) -> Bool {
            let a = all[t[0]], b = all[t[1]], c = all[t[2]]
            let ax = a.x - p.x, ay = a.y - p.y, bx = b.x - p.x, by = b.y - p.y, cx = c.x - p.x, cy = c.y - p.y
            let det = (ax * ax + ay * ay) * (bx * cy - cx * by)
                    - (bx * bx + by * by) * (ax * cy - cx * ay)
                    + (cx * cx + cy * cy) * (ax * by - bx * ay)
            let orient = (b.x - a.x) * (c.y - a.y) - (c.x - a.x) * (b.y - a.y)
            return det * (orient > 0 ? 1 : -1) > 0
        }

        var tris: [[Int]] = [[n, n + 1, n + 2]]
        for i in 0..<n {
            let bad = tris.filter { inCircle($0, all[i]) }
            var edgeCount: [[Int]: Int] = [:]
            for t in bad {
                for e in [[t[0], t[1]], [t[1], t[2]], [t[2], t[0]]] { edgeCount[e.sorted(), default: 0] += 1 }
            }
            tris.removeAll { t in bad.contains(where: { $0 == t }) }
            for edge in edgeCount.keys.sorted(by: { ($0[0], $0[1]) < ($1[0], $1[1]) }) where edgeCount[edge] == 1 {
                tris.append([edge[0], edge[1], i])
            }
        }
        return tris.filter { $0.allSatisfy { $0 < n } }
    }
}
