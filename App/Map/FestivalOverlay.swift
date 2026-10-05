import MapKit
import FestyCore

/// The festival's picture, placed on the ground by its georeference.
final class FestivalOverlay: NSObject, MKOverlay {
    /// "\(id)@\(version)": the map swaps the overlay only when this changes.
    let festivalKey: String
    let georef: Georeference
    let pixelSize: CGSize
    let coordinate: CLLocationCoordinate2D
    let boundingMapRect: MKMapRect

    init(festival: Festival, key: String) {
        festivalKey = key
        georef = festival.georef
        pixelSize = CGSize(width: festival.imageSize.width, height: festival.imageSize.height)
        coordinate = festival.center
        // The four mapped corners, and (for a rubber sheet) every triangle vertex, since the mesh can bulge past them.
        var points = festival.corners.map { MKMapPoint($0) }
        for t in festival.georef.triangles { points += t.map.map { MKMapPoint(x: $0.x, y: $0.y) } }
        let xs = points.map(\.x), ys = points.map(\.y)
        boundingMapRect = MKMapRect(x: xs.min() ?? 0, y: ys.min() ?? 0,
                                    width: (xs.max() ?? 0) - (xs.min() ?? 0), height: (ys.max() ?? 0) - (ys.min() ?? 0))
    }
}

/// Draws the picture through the georeference: one affine for similarity/affine fits, or one clipped affine per triangle
/// for a rubber sheet. It uses the same transforms as `Georeference.mapPoint`, so venue pins land on what is drawn.
final class FestivalOverlayRenderer: MKOverlayRenderer {
    private let image: CGImage
    private let festivalOverlay: FestivalOverlay
    #if DEBUG
    private var checkedPlacement = false
    #endif

    init(overlay: FestivalOverlay, image: CGImage) {
        self.image = image
        self.festivalOverlay = overlay
        super.init(overlay: overlay)
    }

    override func draw(_ mapRect: MKMapRect, zoomScale: MKZoomScale, in ctx: CGContext) {
        let o = festivalOverlay
        let w = Double(image.width), h = Double(image.height)
        ctx.interpolationQuality = .high
        #if DEBUG
        assertPlacementMatchesGeoreference()
        #endif
        if o.georef.triangles.isEmpty {
            drawImage(ctx, pixelToMap: o.georef.pixelToMap, clip: nil, w: w, h: h)
        } else {
            for t in o.georef.triangles where triangleRect(t).intersects(mapRect) {
                // Grow each triangle by about a screen point so neighbours overlap instead of leaving hairline seams.
                let clip = inflated(t.map.map { point(for: MKMapPoint(x: $0.x, y: $0.y)) }, by: 1.0 / zoomScale)
                drawImage(ctx, pixelToMap: t.pixelToMap, clip: clip, w: w, h: h)
            }
        }
    }

    /// Builds pixel -> renderer space from three mapped image points, so no assumption is made about the renderer's origin.
    private func drawImage(_ ctx: CGContext, pixelToMap: Affine2D, clip: [CGPoint]?, w: Double, h: Double) {
        func r(_ x: Double, _ y: Double) -> CGPoint {
            let m = pixelToMap.apply(x, y)
            return point(for: MKMapPoint(x: m.x, y: m.y))
        }
        let p0 = r(0, 0), p1 = r(w, 0), p2 = r(0, h)
        ctx.saveGState()
        if let clip { ctx.addLines(between: clip); ctx.closePath(); ctx.clip() }   // clip in renderer space, before the transform
        ctx.concatenate(CGAffineTransform(a: (p1.x - p0.x) / w, b: (p1.y - p0.y) / w,
                                          c: (p2.x - p0.x) / h, d: (p2.y - p0.y) / h, tx: p0.x, ty: p0.y))
        ctx.translateBy(x: 0, y: h)
        ctx.scaleBy(x: 1, y: -1)                                                    // CGContext draws images bottom-up
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        ctx.restoreGState()
    }

    private func triangleRect(_ t: GeoTriangle) -> MKMapRect {
        let xs = t.map.map(\.x), ys = t.map.map(\.y)
        return MKMapRect(x: xs.min()!, y: ys.min()!, width: xs.max()! - xs.min()!, height: ys.max()! - ys.min()!)
    }

    /// Pushes each vertex away from the centroid by `amount`.
    private func inflated(_ pts: [CGPoint], by amount: Double) -> [CGPoint] {
        let c = CGPoint(x: pts.map(\.x).reduce(0, +) / Double(pts.count), y: pts.map(\.y).reduce(0, +) / Double(pts.count))
        return pts.map { p in
            let dx = p.x - c.x, dy = p.y - c.y, d = max(hypot(dx, dy), 1e-9)
            return CGPoint(x: p.x + dx / d * amount, y: p.y + dy / d * amount)
        }
    }

    #if DEBUG
    /// For a few pixels, the renderer-space point from the transform used to draw must equal the one the venue pins use.
    private func assertPlacementMatchesGeoreference() {
        guard !checkedPlacement else { return }
        checkedPlacement = true
        let o = festivalOverlay
        var rng = SystemRandomNumberGenerator()
        for _ in 0..<5 {
            let px = Double.random(in: 0...o.pixelSize.width, using: &rng), py = Double.random(in: 0...o.pixelSize.height, using: &rng)
            let triangle = o.georef.triangles.first { t in
                // Same barycentric rule as Georeference.mapPoint, restated through its public result.
                let a = t.mapToPixel.apply(o.georef.mapPoint(px: px, py: py).x, o.georef.mapPoint(px: px, py: py).y)
                return abs(a.x - px) < 1e-6 && abs(a.y - py) < 1e-6
            }
            let drawn = (triangle?.pixelToMap ?? o.georef.pixelToMap).apply(px, py)
            let expected = o.georef.mapPoint(px: px, py: py)
            let a = point(for: MKMapPoint(x: drawn.x, y: drawn.y)), b = point(for: MKMapPoint(x: expected.x, y: expected.y))
            assert(hypot(a.x - b.x, a.y - b.y) < 0.01, "festival overlay is drawn away from where Georeference places pixel (\(px), \(py))")
        }
    }
    #endif
}
