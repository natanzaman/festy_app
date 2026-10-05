import Foundation
import Observation
import ImageIO
import CoreLocation
import UIKit
import FestyCore

/// A festival ready to draw: the parsed bundle plus its map image, decoded once and fully.
final class LoadedFestival: @unchecked Sendable, Equatable {
    static func == (l: LoadedFestival, r: LoadedFestival) -> Bool { l.key == r.key }

    let festival: Festival
    let image: CGImage
    /// "\(id)@\(version)", plus "-relocated" for the DEBUG moved copy. The map swaps its overlay only when this changes.
    let key: String
    let relocated: Bool

    private let iconCache = NSCache<NSString, UIImage>()

    init(festival: Festival, image: CGImage, key: String, relocated: Bool = false) {
        self.festival = festival; self.image = image; self.key = key; self.relocated = relocated
    }

    /// An icon file from the bundle (96 px, drawn at 3x), decoded on first use and then kept.
    func icon(_ relativePath: String) -> UIImage? {
        if let hit = iconCache.object(forKey: relativePath as NSString) { return hit }
        let url = festival.directory.appendingPathComponent(relativePath)
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let cg = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary) else { return nil }
        let image = UIImage(cgImage: cg, scale: 3, orientation: .up)
        iconCache.setObject(image, forKey: relativePath as NSString)
        return image
    }

    /// Parses and validates the bundle, then decodes its picture. Slow for a big map: call off the main actor.
    static func load(directory: URL) throws -> LoadedFestival {
        let festival = try Festival.load(from: directory)
        let url = directory.appendingPathComponent(festival.manifest.overlay.image)
        let options = [kCGImageSourceShouldCacheImmediately: true] as CFDictionary
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, options) else {
            throw FestivalError.unreadable("can't decode \(festival.manifest.overlay.image)")
        }
        return LoadedFestival(festival: festival, image: image, key: "\(festival.id)@\(festival.manifest.version)")
    }
}

/// Which festival the crew is at, and how its map is shown.
@MainActor
@Observable
final class FestivalStore {
    enum OverlayMode: String, CaseIterable, Identifiable {
        case festival, blend, off
        var id: String { rawValue }
        var title: String {
            switch self {
            case .festival: "Festival"
            case .blend: "Blend"
            case .off: "Real map"
            }
        }
        /// Multiplies the festival's own default opacity.
        var factor: Double {
            switch self {
            case .festival: 1
            case .blend: 0.55
            case .off: 0
            }
        }
    }

    private(set) var catalog: [FestivalSummary]
    private(set) var active: LoadedFestival?
    var mode: OverlayMode {
        didSet { UserDefaults.standard.set(mode.rawValue, forKey: Self.modeKey) }
    }
    /// Kinds the user switched off, remembered per festival (used by the venue pins in Phase 5).
    private(set) var hiddenKinds: Set<String> = []

    private static let modeKey = "festivalOverlayMode"
    @ObservationIgnored private var generation = 0

    init(root: URL? = Bundle.main.url(forResource: "Festivals", withExtension: nil)) {
        catalog = root.map { FestivalCatalog.scan($0) } ?? []
        mode = UserDefaults.standard.string(forKey: Self.modeKey).flatMap(OverlayMode.init) ?? .festival
    }

    /// Loads a festival by id (nil clears it). Asking for the one already showing, at the same version, does nothing.
    func activate(eventId: String?, force: Bool = false) async {
        generation += 1
        let mine = generation
        guard let eventId, let summary = catalog.first(where: { $0.id == eventId }) else {
            if let eventId { NSLog("Festy: no bundled festival %@", eventId) }
            active = nil; hiddenKinds = []
            return
        }
        if !force, let a = active, !a.relocated, a.festival.id == summary.id, a.festival.manifest.version == summary.version { return }
        let directory = summary.directory
        let loaded = await Task.detached(priority: .userInitiated) { () -> LoadedFestival? in
            do { return try LoadedFestival.load(directory: directory) } catch {
                NSLog("Festy: can't load festival %@: %@", directory.lastPathComponent, error.localizedDescription)
                return nil
            }
        }.value
        guard mine == generation else { return }          // a newer request superseded this one
        active = loaded
        hiddenKinds = Set(UserDefaults.standard.stringArray(forKey: Self.hiddenKey(summary.id)) ?? [])
    }

    func deactivate() {
        generation += 1
        active = nil
    }

    func setKind(_ kind: String, hidden: Bool) {
        guard let id = active?.festival.id else { return }
        if hidden { hiddenKinds.insert(kind) } else { hiddenKinds.remove(kind) }
        UserDefaults.standard.set(Array(hiddenKinds).sorted(), forKey: Self.hiddenKey(id))
    }

    /// DEBUG aid: shows the active festival as if it were held where I am. Not saved.
    func relocateToMe(_ c: CLLocationCoordinate2D) {
        guard let a = active, let moved = try? a.festival.relocated(to: c) else { return }
        active = LoadedFestival(festival: moved, image: a.image, key: "\(a.key.replacingOccurrences(of: "-relocated", with: ""))-relocated", relocated: true)
    }

    private static func hiddenKey(_ id: String) -> String { "festivalHiddenKinds.\(id)" }
}
