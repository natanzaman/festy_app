#!/usr/bin/env swift
// Generates the two demo festival bundles (Festivals/demo-fest, Festivals/demo-fest-bent) and the truth file the
// tests check them against. Deterministic: running it again reproduces the same files.
//
//   swift tools/make-demo-festival.swift
//
// The drawing is a stylised 2400x1600 park map with street intersections around the field, so the demo practises the
// real workflow: control points are street intersections, POIs are placed by pixel only.
import AppKit

// MARK: - Ground truth: 0.25 m per pixel, rotated 12 degrees clockwise, centred on Golden Gate Park

let width = 2400, height = 1600
let center = (lat: 37.7694, lng: -122.4862)
let metersPerPixel = 0.25
let rotation = 12.0 * Double.pi / 180

/// Drawing pixel -> ground. Uses the plan's flat conversion (111,320 m per degree), which Mercator agrees with to a few cm here.
func truth(_ px: Double, _ py: Double) -> (lat: Double, lng: Double) {
    let du = px - Double(width) / 2, dv = py - Double(height) / 2
    let east = metersPerPixel * (du * cos(rotation) - dv * sin(rotation))
    let north = -metersPerPixel * (du * sin(rotation) + dv * cos(rotation))
    return (center.lat + north / 111_320, center.lng + east / (111_320 * cos(center.lat * .pi / 180)))
}

// MARK: - Layout

struct Kind {
    let id: String, name: String, symbol: String, tint: String, priority: String, arrivalRadius: Double
}
let kinds = [
    Kind(id: "stage", name: "Stages", symbol: "music.mic", tint: "#7B61FF", priority: "required", arrivalRadius: 75),
    Kind(id: "water", name: "Water", symbol: "drop.fill", tint: "#2D9CDB", priority: "low", arrivalRadius: 20),
    Kind(id: "toilet", name: "Toilets", symbol: "figure.dress.line.vertical.figure", tint: "#6B7280", priority: "low", arrivalRadius: 20),
    Kind(id: "medical", name: "Medical", symbol: "cross.case.fill", tint: "#EB5757", priority: "high", arrivalRadius: 25),
    Kind(id: "food", name: "Food", symbol: "fork.knife", tint: "#F2994A", priority: "low", arrivalRadius: 20),
    Kind(id: "entrance", name: "Entrances", symbol: "door.left.hand.open", tint: "#27AE60", priority: "high", arrivalRadius: 30),
]

struct Spot { let id: String, kind: String, name: String, x: Double, y: Double }
let spots: [Spot] = [
    Spot(id: "main-stage", kind: "stage", name: "Lands End", x: 1210, y: 640),
    Spot(id: "twin-peaks", kind: "stage", name: "Twin Peaks", x: 560, y: 520),
    Spot(id: "sutro", kind: "stage", name: "Sutro", x: 1760, y: 500),
    Spot(id: "water-1", kind: "water", name: "Water 1", x: 830, y: 1102),
    Spot(id: "water-2", kind: "water", name: "Water 2", x: 420, y: 860),
    Spot(id: "water-3", kind: "water", name: "Water 3", x: 1560, y: 300),
    Spot(id: "water-4", kind: "water", name: "Water 4", x: 2050, y: 780),
    Spot(id: "water-5", kind: "water", name: "Water 5", x: 1250, y: 1250),
    Spot(id: "water-6", kind: "water", name: "Water 6", x: 700, y: 330),
    Spot(id: "toilet-1", kind: "toilet", name: "Toilets 1", x: 980, y: 900),
    Spot(id: "toilet-2", kind: "toilet", name: "Toilets 2", x: 1500, y: 880),
    Spot(id: "toilet-3", kind: "toilet", name: "Toilets 3", x: 300, y: 1250),
    Spot(id: "toilet-4", kind: "toilet", name: "Toilets 4", x: 2080, y: 1050),
    Spot(id: "medic-hq", kind: "medical", name: "Medical HQ", x: 300, y: 410),
    Spot(id: "medic-2", kind: "medical", name: "First Aid East", x: 1700, y: 1050),
    Spot(id: "food-1", kind: "food", name: "Taco Row", x: 900, y: 700),
    Spot(id: "food-2", kind: "food", name: "Noodle Bar", x: 1450, y: 1180),
    Spot(id: "food-3", kind: "food", name: "Pizza Corner", x: 620, y: 1000),
    Spot(id: "food-4", kind: "food", name: "Smoke House", x: 1900, y: 850),
    Spot(id: "food-5", kind: "food", name: "Sweet Stand", x: 1180, y: 380),
    Spot(id: "gate-west", kind: "entrance", name: "West Gate", x: 235, y: 790),
    Spot(id: "gate-east", kind: "entrance", name: "East Gate", x: 2165, y: 790),
]

let iconSize = 32.0                       // on the map; the icon files are the same drawing at 3x
let streetX: [(x: Double, name: String)] = [(160, "Chain of Lakes Dr"), (880, "Stow Lake Dr"), (1600, "Metson Rd"), (2240, "Crossover Dr")]
let streetY: [(y: Double, name: String)] = [(140, "Kennedy Dr"), (1440, "Middle Dr")]
let streetWidth = 40.0

// MARK: - Drawing

func color(_ hex: String) -> NSColor {
    let v = UInt32(hex.dropFirst(), radix: 16)!
    return NSColor(srgbRed: CGFloat((v >> 16) & 255) / 255, green: CGFloat((v >> 8) & 255) / 255, blue: CGFloat(v & 255) / 255, alpha: 1)
}

func text(_ s: String, at p: CGPoint, size: CGFloat, bold: Bool = true, color c: NSColor = .black, centered: Bool = false) {
    let font = bold ? NSFont.boldSystemFont(ofSize: size) : NSFont.systemFont(ofSize: size)
    let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: c]
    let str = s as NSString
    let sz = str.size(withAttributes: attrs)
    str.draw(at: centered ? CGPoint(x: p.x - sz.width / 2, y: p.y - sz.height / 2) : p, withAttributes: attrs)
}

/// One icon, drawn inside `r` (a square). Everything scales with `r`, so the 96 px icon file is the 32 px map icon at 3x.
func drawIcon(_ kind: String, in r: CGRect) {
    let k = kinds.first { $0.id == kind }!
    let tint = color(k.tint), white = NSColor.white
    let s = r.width
    func p(_ fx: CGFloat, _ fy: CGFloat) -> CGPoint { CGPoint(x: r.minX + fx * s, y: r.minY + fy * s) }
    func line(_ a: CGPoint, _ b: CGPoint, _ w: CGFloat, _ c: NSColor) {
        let path = NSBezierPath(); path.move(to: a); path.line(to: b); path.lineWidth = w * s; path.lineCapStyle = .round
        c.setStroke(); path.stroke()
    }
    switch kind {
    case "water":
        tint.setFill(); NSBezierPath(ovalIn: r.insetBy(dx: 0.04 * s, dy: 0.04 * s)).fill()
        let drop = NSBezierPath()
        drop.move(to: p(0.5, 0.18))
        drop.curve(to: p(0.5, 0.80), controlPoint1: p(0.82, 0.50), controlPoint2: p(0.78, 0.80))
        drop.curve(to: p(0.5, 0.18), controlPoint1: p(0.22, 0.80), controlPoint2: p(0.18, 0.50))
        white.setFill(); drop.fill()
    case "toilet":
        tint.setFill(); NSBezierPath(roundedRect: r.insetBy(dx: 0.04 * s, dy: 0.04 * s), xRadius: 0.16 * s, yRadius: 0.16 * s).fill()
        text("WC", at: p(0.5, 0.5), size: 0.42 * s, color: white, centered: true)
    case "medical":
        white.setFill(); NSBezierPath(roundedRect: r.insetBy(dx: 0.04 * s, dy: 0.04 * s), xRadius: 0.16 * s, yRadius: 0.16 * s).fill()
        tint.setStroke(); let b = NSBezierPath(roundedRect: r.insetBy(dx: 0.06 * s, dy: 0.06 * s), xRadius: 0.15 * s, yRadius: 0.15 * s)
        b.lineWidth = 0.06 * s; b.stroke()
        line(p(0.5, 0.24), p(0.5, 0.76), 0.2, tint); line(p(0.24, 0.5), p(0.76, 0.5), 0.2, tint)
    case "food":
        tint.setFill(); NSBezierPath(ovalIn: r.insetBy(dx: 0.04 * s, dy: 0.04 * s)).fill()
        for fx in [0.38, 0.5, 0.62] as [CGFloat] { line(p(fx, 0.2), p(fx, 0.46), 0.05, white) }
        line(p(0.38, 0.46), p(0.62, 0.46), 0.05, white)
        line(p(0.5, 0.46), p(0.5, 0.82), 0.09, white)
    case "stage":
        tint.setFill(); NSBezierPath(ovalIn: r.insetBy(dx: 0.04 * s, dy: 0.04 * s)).fill()
        white.setFill(); NSBezierPath(roundedRect: CGRect(x: r.minX + 0.4 * s, y: r.minY + 0.18 * s, width: 0.2 * s, height: 0.34 * s), xRadius: 0.1 * s, yRadius: 0.1 * s).fill()
        let arc = NSBezierPath(); arc.appendArc(withCenter: p(0.5, 0.45), radius: 0.17 * s, startAngle: 0, endAngle: 180, clockwise: false)
        arc.lineWidth = 0.05 * s; white.setStroke(); arc.stroke()
        line(p(0.5, 0.62), p(0.5, 0.8), 0.05, white); line(p(0.38, 0.8), p(0.62, 0.8), 0.05, white)
    case "entrance":
        tint.setFill(); NSBezierPath(roundedRect: r.insetBy(dx: 0.04 * s, dy: 0.04 * s), xRadius: 0.16 * s, yRadius: 0.16 * s).fill()
        line(p(0.72, 0.22), p(0.72, 0.78), 0.07, white)
        line(p(0.2, 0.5), p(0.58, 0.5), 0.08, white); line(p(0.46, 0.36), p(0.6, 0.5), 0.08, white); line(p(0.46, 0.64), p(0.6, 0.5), 0.08, white)
    default: break
    }
}

/// A y-down drawing surface backed by a real pixel buffer (1 context pixel = 1 image pixel).
func render(width w: Int, height h: Int, _ body: () -> Void) -> NSBitmapImageRep {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: w, pixelsHigh: h, bitsPerSample: 8, samplesPerPixel: 4,
                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    rep.size = NSSize(width: w, height: h)
    let base = NSGraphicsContext(bitmapImageRep: rep)!
    let cg = base.cgContext
    cg.translateBy(x: 0, y: CGFloat(h)); cg.scaleBy(x: 1, y: -1)
    let flipped = NSGraphicsContext(cgContext: cg, flipped: true)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = flipped
    cg.interpolationQuality = .high
    body()
    NSGraphicsContext.restoreGraphicsState()
    return rep
}

func drawMap() {
    let W = CGFloat(width), H = CGFloat(height)
    color("#EEE9DC").setFill(); NSRect(x: 0, y: 0, width: W, height: H).fill()

    // Streets
    func street(from a: CGPoint, to b: CGPoint) {
        let path = NSBezierPath(); path.move(to: a); path.line(to: b)
        path.lineCapStyle = .butt
        path.lineWidth = CGFloat(streetWidth) + 8; color("#B9B3A3").setStroke(); path.stroke()
        path.lineWidth = CGFloat(streetWidth); color("#FFFFFF").setStroke(); path.stroke()
        path.lineWidth = 3; path.setLineDash([18, 14], count: 2, phase: 0); color("#E3C766").setStroke(); path.stroke()
    }
    for s in streetY { street(from: CGPoint(x: 0, y: s.y), to: CGPoint(x: W, y: s.y)) }
    for s in streetX { street(from: CGPoint(x: s.x, y: 0), to: CGPoint(x: s.x, y: H)) }
    for s in streetY { text(s.name, at: CGPoint(x: 1000, y: s.y - 12), size: 24, color: NSColor(white: 0.3, alpha: 1)) }
    for s in streetX {
        guard let cg = NSGraphicsContext.current?.cgContext else { continue }
        cg.saveGState(); cg.translateBy(x: s.x, y: 420); cg.rotate(by: .pi / 2)
        text(s.name, at: CGPoint(x: 0, y: -12), size: 24, color: NSColor(white: 0.3, alpha: 1))
        cg.restoreGState()
    }

    // Festival field and its paths
    let field = NSRect(x: 200, y: 180, width: 2000, height: 1220)
    color("#CBE5BA").setFill(); NSBezierPath(roundedRect: field, xRadius: 40, yRadius: 40).fill()
    color("#8FBF7A").setStroke(); let edge = NSBezierPath(roundedRect: field, xRadius: 40, yRadius: 40); edge.lineWidth = 6; edge.stroke()
    let paths: [[CGPoint]] = [
        [CGPoint(x: 235, y: 790), CGPoint(x: 700, y: 760), CGPoint(x: 1210, y: 700), CGPoint(x: 1700, y: 780), CGPoint(x: 2165, y: 790)],
        [CGPoint(x: 560, y: 520), CGPoint(x: 900, y: 600), CGPoint(x: 1210, y: 640), CGPoint(x: 1500, y: 560), CGPoint(x: 1760, y: 500)],
        [CGPoint(x: 1210, y: 640), CGPoint(x: 1180, y: 960), CGPoint(x: 1250, y: 1250)],
        [CGPoint(x: 830, y: 1102), CGPoint(x: 1000, y: 950), CGPoint(x: 1210, y: 800)],
        [CGPoint(x: 1450, y: 1180), CGPoint(x: 1600, y: 960), CGPoint(x: 1700, y: 780)],
    ]
    for pts in paths {
        let path = NSBezierPath(); path.move(to: pts[0]); for q in pts.dropFirst() { path.line(to: q) }
        path.lineWidth = 16; path.lineJoinStyle = .round; path.lineCapStyle = .round
        color("#EADFC0").setStroke(); path.stroke()
    }

    // Title (asymmetric on purpose, so a mirrored render is obvious) and compass
    text("DEMO FEST", at: CGPoint(x: 240, y: 205), size: 72, color: color("#3B2F6B"))
    text("Golden Gate Park · Aug 2027", at: CGPoint(x: 244, y: 290), size: 30, bold: false, color: NSColor(white: 0.25, alpha: 1))
    let flag = NSBezierPath(); flag.move(to: CGPoint(x: 700, y: 215)); flag.line(to: CGPoint(x: 780, y: 240)); flag.line(to: CGPoint(x: 700, y: 262)); flag.close()
    color("#EB5757").setFill(); flag.fill()
    text("N", at: CGPoint(x: 2090, y: 235), size: 44, color: .black, centered: true)
    let arrow = NSBezierPath(); arrow.move(to: CGPoint(x: 2090, y: 330)); arrow.line(to: CGPoint(x: 2090, y: 270))
    arrow.move(to: CGPoint(x: 2072, y: 288)); arrow.line(to: CGPoint(x: 2090, y: 266)); arrow.line(to: CGPoint(x: 2108, y: 288))
    arrow.lineWidth = 6; arrow.lineCapStyle = .round; NSColor.black.setStroke(); arrow.stroke()

    // Stages are labelled blocks; everything else is an icon
    for s in spots where s.kind == "stage" {
        let w: CGFloat = s.id == "main-stage" ? 260 : 200, h: CGFloat = s.id == "main-stage" ? 120 : 100
        let r = NSRect(x: s.x - Double(w) / 2, y: s.y - Double(h) / 2, width: w, height: h)
        color("#7B61FF").setFill(); NSBezierPath(roundedRect: r, xRadius: 14, yRadius: 14).fill()
        color("#4B3BB0").setStroke(); let b = NSBezierPath(roundedRect: r, xRadius: 14, yRadius: 14); b.lineWidth = 5; b.stroke()
        text(s.name, at: CGPoint(x: s.x, y: s.y), size: s.id == "main-stage" ? 34 : 28, color: .white, centered: true)
    }
    for s in spots where s.kind != "stage" {
        drawIcon(s.kind, in: CGRect(x: s.x - iconSize / 2, y: s.y - iconSize / 2, width: iconSize, height: iconSize))
    }

    // Legend: one of each icon with its label. Not part of the POI list.
    let box = NSRect(x: 1790, y: 1120, width: 380, height: 270)
    NSColor.white.setFill(); NSBezierPath(roundedRect: box, xRadius: 12, yRadius: 12).fill()
    NSColor(white: 0.45, alpha: 1).setStroke(); let lb = NSBezierPath(roundedRect: box, xRadius: 12, yRadius: 12); lb.lineWidth = 3; lb.stroke()
    text("LEGEND", at: CGPoint(x: box.minX + 20, y: box.minY + 12), size: 24)
    for (i, k) in kinds.enumerated() {
        let y = box.minY + 52 + Double(i) * 34
        drawIcon(k.id, in: CGRect(x: box.minX + 24, y: y, width: iconSize, height: iconSize))
        text(k.name, at: CGPoint(x: box.minX + 76, y: y + 3), size: 24, bold: false)
    }
}

func png(_ rep: NSBitmapImageRep) -> Data { rep.representation(using: .png, properties: [:])! }

// MARK: - Minimal ordered JSON (stable key order, 2-space indent, so diffs stay readable)

indirect enum J {
    case obj([(String, J)]), arr([J]), str(String), num(Double), int(Int64)

    func write(_ level: Int = 0) -> String {
        let pad = String(repeating: "  ", count: level + 1), end = String(repeating: "  ", count: level)
        switch self {
        case .str(let s): return "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
        case .int(let i): return String(i)
        case .num(let d):
            var s = String(format: "%.8f", d)
            while s.hasSuffix("0") && !s.hasSuffix(".0") { s.removeLast() }
            return s
        case .arr(let items):
            if items.isEmpty { return "[]" }
            return "[\n" + items.map { pad + $0.write(level + 1) }.joined(separator: ",\n") + "\n" + end + "]"
        case .obj(let pairs):
            if pairs.isEmpty { return "{}" }
            return "{\n" + pairs.map { pad + "\"\($0.0)\": " + $0.1.write(level + 1) }.joined(separator: ",\n") + "\n" + end + "}"
        }
    }
}

// MARK: - Lineup

/// Made-up acts on the three stages for 6 to 8 August 2027 (Pacific time). Hand-set slots keep the output deterministic, and
/// the three stages' slots are staggered on purpose so sets on different stages overlap. A few run past midnight.
func demoSets() -> [J] {
    let adjectives = ["Velvet", "Neon", "Paper", "Golden", "Hollow", "Electric", "Quiet", "Midnight"]
    let nouns = ["Foxes", "Harbor", "Parade", "Static", "Orchard", "Comets", "Lantern", "Weather", "Garden"]
    let genres = ["Indie", "Electronic", "Folk", "Funk", "Dream pop", "Soul"]
    let blurbs = ["A made-up act for testing the lineup.", "Not a real band; the set times are sample data.",
                  "Sample artist card: genre, a line about the act, and a photo when one is supplied."]
    // (hour, minute, minutes long)
    let slots: [(stage: String, code: String, times: [(Int, Int, Int)])] = [
        ("main-stage", "main", [(13, 0, 60), (14, 45, 60), (16, 30, 60), (18, 15, 75), (20, 15, 75), (22, 15, 75)]),
        ("sutro", "sut", [(12, 30, 45), (13, 45, 60), (15, 15, 60), (16, 45, 60), (18, 30, 60), (20, 0, 75)]),
        ("twin-peaks", "twin", [(12, 0, 45), (13, 15, 45), (14, 30, 45), (16, 0, 60), (17, 30, 60), (19, 0, 60)]),
    ]
    // After midnight, still part of the night before.
    let late: [(stage: String, code: String, day: Int, hour: Int, minute: Int, minutes: Int)] = [
        ("main-stage", "main", 7, 0, 15, 75), ("twin-peaks", "twin", 7, 0, 30, 60), ("main-stage", "main", 8, 0, 15, 75),
    ]
    func end(_ start: Int64, _ minutes: Int) -> Int64 { start + Int64(minutes) * 60_000 }
    func pad(_ n: Int) -> String { n < 10 ? "0\(n)" : "\(n)" }
    var specs: [(id: String, stage: String, start: Int64, end: Int64)] = []
    for day in 6...8 {
        for stage in slots {
            for (h, m, len) in stage.times {
                let start = ms(2027, 8, day, h, m)
                specs.append(("\(stage.code)-\(pad(day))\(pad(h))\(pad(m))", stage.stage, start, end(start, len)))
            }
        }
    }
    for l in late {
        let start = ms(2027, 8, l.day, l.hour, l.minute)
        specs.append(("\(l.code)-\(pad(l.day))\(pad(l.hour))\(pad(l.minute))", l.stage, start, end(start, l.minutes)))
    }
    specs.sort { ($0.start, $0.stage) < ($1.start, $1.stage) }
    return specs.enumerated().map { i, spec in
        var fields: [(String, J)] = [("id", .str(spec.id)), ("artist", .str("\(adjectives[i % adjectives.count]) \(nouns[i % nouns.count])")),
                                     ("poiId", .str(spec.stage)), ("startAt", .int(spec.start)), ("endAt", .int(spec.end))]
        if i % 3 != 2 { fields.append(("genre", .str(genres[i % genres.count]))) }
        if i % 5 == 0 { fields.append(("blurb", .str(blurbs[(i / 5) % blurbs.count]))) }
        return .obj(fields)
    }
}

// MARK: - Bundles

struct ControlSpec { let id: String; let x: Double; let y: Double; let note: String }

/// 2000 ms-since-epoch values are fixed on purpose: the output must not change from run to run.
func ms(_ y: Int, _ m: Int, _ d: Int, _ h: Int, _ min: Int) -> Int64 {
    var cal = Calendar(identifier: .gregorian); cal.timeZone = TimeZone(identifier: "America/Los_Angeles")!
    return Int64(cal.date(from: DateComponents(year: y, month: m, day: d, hour: h, minute: min))!.timeIntervalSince1970 * 1000)
}

let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()

func writeBundle(id: String, name: String, version: Int, model: String, mapImage: NSBitmapImageRep, iconImages: [String: NSBitmapImageRep],
                 controls: [ControlSpec], bendX: (Double) -> Double, surveyedMedicalOffsetNorth: Double?) throws -> [String: (lat: Double, lng: Double)] {
    let dir = root.appendingPathComponent("Festivals/\(id)")
    try? FileManager.default.removeItem(at: dir)
    try FileManager.default.createDirectory(at: dir.appendingPathComponent("icons"), withIntermediateDirectories: true)
    try png(mapImage).write(to: dir.appendingPathComponent("map.png"))
    for (kind, rep) in iconImages { try png(rep).write(to: dir.appendingPathComponent("icons/\(kind).png")) }

    var truthByPoi: [String: (lat: Double, lng: Double)] = [:]
    let cps = controls.map { c -> J in
        let t = truth(c.x, c.y)
        return .obj([("id", .str(c.id)), ("px", .num(bendX(c.x))), ("py", .num(c.y)), ("lat", .num(t.lat)), ("lng", .num(t.lng)), ("note", .str(c.note))])
    }
    let kindJSON = kinds.map { k -> J in
        .obj([("id", .str(k.id)), ("name", .str(k.name)), ("icon", .str("icons/\(k.id).png")), ("symbol", .str(k.symbol)),
              ("tint", .str(k.tint)), ("priority", .str(k.priority)), ("arrivalRadius", .num(k.arrivalRadius))])
    }
    let poiJSON = spots.sorted { ($0.kind, $0.id) < ($1.kind, $1.id) }.map { s -> J in
        let t = truth(s.x, s.y)
        truthByPoi[s.id] = t
        var f: [(String, J)] = [("id", .str(s.id)), ("kind", .str(s.kind)), ("name", .str(s.name)), ("px", .num(bendX(s.x))), ("py", .num(s.y))]
        if s.id == "medic-hq", let north = surveyedMedicalOffsetNorth {
            // Surveyed 10 m north of where the map draws it, to exercise "a surveyed position wins".
            f.append(("lat", .num(t.lat + north / 111_320))); f.append(("lng", .num(t.lng)))
        }
        return .obj(f)
    }
    let manifest: J = .obj([
        ("schemaVersion", .int(1)), ("id", .str(id)), ("version", .int(Int64(version))), ("name", .str(name)),
        ("timeZone", .str("America/Los_Angeles")),
        ("startsAt", .int(ms(2027, 8, 6, 11, 0))), ("endsAt", .int(ms(2027, 8, 8, 23, 30))),
        ("overlay", .obj([("image", .str("map.png")), ("pixelWidth", .int(Int64(width))), ("pixelHeight", .int(Int64(height))),
                          ("model", .str(model)), ("defaultOpacity", .num(0.9)), ("controlPoints", .arr(cps))])),
        ("kinds", .arr(kindJSON)), ("pois", .arr(poiJSON)), ("sets", .arr(demoSets())),
    ])
    try (manifest.write() + "\n").write(to: dir.appendingPathComponent("festival.json"), atomically: true, encoding: .utf8)
    return truthByPoi
}

let map = render(width: width, height: height, drawMap)
var icons: [String: NSBitmapImageRep] = [:]
for k in kinds { icons[k.id] = render(width: 96, height: 96) { drawIcon(k.id, in: CGRect(x: 0, y: 0, width: 96, height: 96)) } }

// Demo: affine from the four corner intersections plus the main stage.
let corner = { (xi: Int, yi: Int, label: String) in ControlSpec(id: "cp\(yi * 2 + xi + 1)", x: streetX[xi == 0 ? 0 : 3].x, y: streetY[yi].y, note: label) }
let demoControls = [
    corner(0, 0, "Kennedy Dr × Chain of Lakes Dr"), corner(1, 0, "Kennedy Dr × Crossover Dr"),
    corner(0, 1, "Middle Dr × Chain of Lakes Dr"), corner(1, 1, "Middle Dr × Crossover Dr"),
    ControlSpec(id: "cp5", x: 1210, y: 640, note: "Lands End stage centre"),
]
_ = try writeBundle(id: "demo-fest", name: "Demo Fest 2027", version: 1, model: "affine", mapImage: map, iconImages: icons,
                    controls: demoControls, bendX: { $0 }, surveyedMedicalOffsetNorth: 10)

// Bent: the same drawing with everything right of x = 1600 squeezed 20% (an artist's distortion), placed by 8 piecewise points.
// The kink sits on a column of control points, so the rubber sheet can undo it exactly; one affine cannot (it misses by ~13 m).
let squeeze = 0.80
func bend(_ x: Double) -> Double { x <= 1600 ? x : 1600 + (x - 1600) * squeeze }
let bentMap: NSBitmapImageRep = {
    guard let src = map.cgImage,
          let cg = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                             space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { fatalError("no context") }
    cg.interpolationQuality = .high
    cg.setFillColor(color("#EEE9DC").cgColor); cg.fill(CGRect(x: 0, y: 0, width: width, height: height))
    cg.saveGState(); cg.clip(to: CGRect(x: 0, y: 0, width: 1600, height: height))
    cg.draw(src, in: CGRect(x: 0, y: 0, width: width, height: height)); cg.restoreGState()
    cg.saveGState(); cg.clip(to: CGRect(x: 1600, y: 0, width: 800, height: height))
    cg.draw(src, in: CGRect(x: 1600 - 1600 * squeeze, y: 0, width: Double(width) * squeeze, height: Double(height))); cg.restoreGState()
    return NSBitmapImageRep(cgImage: cg.makeImage()!)
}()
var bentControls: [ControlSpec] = []
for (yi, sy) in streetY.enumerated() {
    for (xi, sx) in streetX.enumerated() {
        bentControls.append(ControlSpec(id: "cp\(yi * 4 + xi + 1)", x: sx.x, y: sy.y, note: "\(sy.name) × \(sx.name)"))
    }
}
let bentTruth = try writeBundle(id: "demo-fest-bent", name: "Demo Fest 2027 (bent map)", version: 1, model: "piecewise", mapImage: bentMap,
                                iconImages: icons, controls: bentControls, bendX: bend, surveyedMedicalOffsetNorth: nil)

let truthJSON: J = .obj([
    ("note", .str("True ground positions of every POI in demo-fest-bent, from tools/make-demo-festival.swift. Tests check the overlay against these.")),
    ("pois", .obj(bentTruth.keys.sorted().map { ($0, J.obj([("lat", .num(bentTruth[$0]!.lat)), ("lng", .num(bentTruth[$0]!.lng))])) })),
])
try FileManager.default.createDirectory(at: root.appendingPathComponent("Tests/Fixtures"), withIntermediateDirectories: true)
try (truthJSON.write() + "\n").write(to: root.appendingPathComponent("Tests/Fixtures/demo-fest-bent-truth.json"), atomically: true, encoding: .utf8)
print("Wrote Festivals/demo-fest, Festivals/demo-fest-bent and Tests/Fixtures/demo-fest-bent-truth.json")
