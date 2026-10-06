import SwiftUI
import MapKit
import FestyCore

/// Formats schedule times in one time zone: the festival's, so a set at 8 PM shows 8 PM wherever the phone is.
struct FestivalClock {
    let timeZone: TimeZone
    private let timeFormat: DateFormatter
    private let hourFormat: DateFormatter
    private let dayFormat: DateFormatter
    private let longDayFormat: DateFormatter
    private let usesTwelveHour: Bool

    init(timeZone: TimeZone) {
        self.timeZone = timeZone
        func make(_ template: String) -> DateFormatter {
            let f = DateFormatter()
            f.timeZone = timeZone
            f.setLocalizedDateFormatFromTemplate(template)
            return f
        }
        timeFormat = make("j:mm")
        hourFormat = make("j")
        dayFormat = make("EEEMMMd")
        longDayFormat = make("EEEEMMMMd")
        usesTwelveHour = (DateFormatter.dateFormat(fromTemplate: "j", options: 0, locale: .current) ?? "").contains("a")
    }

    var calendar: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = timeZone
        return c
    }

    private func date(_ ms: Int64) -> Date { Date(timeIntervalSince1970: Double(ms) / 1000) }

    /// "8:00 PM" (or "20:00" on a 24-hour phone).
    func time(_ ms: Int64) -> String { timeFormat.string(from: date(ms)) }

    /// "8 PM" for the hour ruler.
    func hour(_ ms: Int64) -> String { hourFormat.string(from: date(ms)) }

    /// "8:00 – 9:15 PM" when both ends share AM/PM, else both written out.
    func range(_ start: Int64, _ end: Int64?) -> String {
        guard let end else { return time(start) }
        let a = time(start), b = time(end)
        guard usesTwelveHour, let amA = a.split(separator: " ").last, let amB = b.split(separator: " ").last, amA == amB,
              let first = a.split(separator: " ").first else { return "\(a) – \(b)" }
        return "\(first) – \(b)"
    }

    /// "Fri, Aug 6".
    func day(_ ms: Int64) -> String { dayFormat.string(from: date(ms)) }
    func longDay(_ ms: Int64) -> String { longDayFormat.string(from: date(ms)) }

    /// "Pacific Time" when the phone is somewhere else, so a set time can't be misread; nil when the zones agree.
    var zoneNote: String? {
        let now = Date()
        guard timeZone.secondsFromGMT(for: now) != TimeZone.current.secondsFromGMT(for: now) else { return nil }
        return timeZone.localizedName(for: .generic, locale: .current)
    }

    /// "Now playing", "Starts in 2 h 10 min", "Starts in 12 min", "Played earlier" for a set at `nowMs`.
    func relative(start: Int64, end: Int64, now: Int64) -> String {
        if now >= end { return "Already played" }
        if now >= start { return "Now playing" }
        let minutes = Int((start - now) / 60_000)
        if minutes < 1 { return "Starting now" }
        if minutes < 60 { return "Starts in \(minutes) min" }
        let h = minutes / 60, m = minutes % 60
        if h >= 24 { return "Starts in \(h / 24) d \(h % 24) h" }
        return m == 0 ? "Starts in \(h) h" : "Starts in \(h) h \(m) min"
    }
}

/// A stage's tint colour (from the bundle's kind), or the app's accent.
extension CrewModel {
    func stageTint(_ poiId: String) -> Color {
        guard let venue = festivals.active?.festival.pois[poiId] else { return .accentColor }
        return venue.kind.tint.map { Color(hex: $0) } ?? .accentColor
    }
}

/// Text colour that stays readable on a solid fill of the given hex colour.
func readableForeground(onHex hex: String?) -> Color {
    let s = (hex ?? "#888888").trimmingCharacters(in: CharacterSet(charactersIn: "#"))
    let v = UInt32(s, radix: 16) ?? 0x888888
    let r = Double((v >> 16) & 0xFF) / 255, g = Double((v >> 8) & 0xFF) / 255, b = Double(v & 0xFF) / 255
    return (0.299 * r + 0.587 * g + 0.114 * b) > 0.6 ? .black : .white
}

extension MKCoordinateRegion {
    /// The same area as a map rect, for `MapController.show`.
    var mapRect: MKMapRect {
        let a = MKMapPoint(CLLocationCoordinate2D(latitude: center.latitude + span.latitudeDelta / 2, longitude: center.longitude - span.longitudeDelta / 2))
        let b = MKMapPoint(CLLocationCoordinate2D(latitude: center.latitude - span.latitudeDelta / 2, longitude: center.longitude + span.longitudeDelta / 2))
        return MKMapRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
    }
}
