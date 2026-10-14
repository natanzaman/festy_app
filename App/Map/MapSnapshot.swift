import Foundation
import CoreLocation
import FestyCore

/// A coordinate that can be compared (CLLocationCoordinate2D isn't Equatable).
struct Coordinate: Equatable {
    var lat: Double
    var lng: Double

    init(lat: Double, lng: Double) { self.lat = lat; self.lng = lng }
    init(_ c: CLLocationCoordinate2D) { lat = c.latitude; lng = c.longitude }
    var cl: CLLocationCoordinate2D { CLLocationCoordinate2D(latitude: lat, longitude: lng) }
}

/// Everything the map draws, as plain values. `CrewMapView` builds one from the model; the map view diffs it against the last.
/// Passing values (rather than letting UIKit read the @Observable model) keeps updates explicit.
struct MapSnapshot: Equatable {
    struct Friend: Equatable {
        var uid: String
        var coord: Coordinate
        var name: String
        var colorHex: String
        var state: MarkerState
        /// Metres; only set while the friend is live, which is when the circle is drawn.
        var accuracy: Double?
    }

    struct Place: Equatable {
        enum Style: Equatable {
            /// `iconPath` is a festival icon file (a pin wearing "fest:<kind>"); the symbol is used without it.
            case crewPin(symbol: String, meetup: Bool, iconPath: String?)
            /// A festival venue. `iconPath` is relative to the festival bundle; the symbol and tint are the fallback.
            /// `meetups` counts crew meetups anchored here; `soonest` is the earliest `meetAt` among them.
            case venue(iconPath: String?, symbol: String, tint: String?, showTitle: Bool, meetups: Int, soonest: Int64?)
        }
        enum Anchor: Equatable { case center, bottom }

        var ref: String
        var coord: Coordinate
        var title: String
        var style: Style
        var attending: Int
        var displayPriority: Float
        var anchor: Anchor
    }

    /// The festival picture to lay on the map. Compared by key and opacity only, so a snapshot stays cheap to compare.
    struct FestivalLayer: Equatable {
        let loaded: LoadedFestival
        let opacity: Double

        static func == (l: FestivalLayer, r: FestivalLayer) -> Bool { l.loaded.key == r.loaded.key && l.opacity == r.opacity }
    }

    var friends: [Friend] = []
    var places: [Place] = []
    /// Me to the target, drawn as a dashed line.
    var route: [Coordinate]?
    /// Degrees clockwise from true north, for the facing cone.
    var myHeading: Double?
    /// My position while the paired node is my location source. MapKit's own dot follows the phone's GPS, so it is
    /// hidden and this is drawn instead (the cone sits on it too); nil puts MapKit's dot back.
    var myNodeFix: Coordinate?
    var festival: FestivalLayer?
    /// The festival whose venues are listed in `places`, for their icon files (set even when the picture is hidden).
    var venueSource: LoadedFestival?
}
