import SwiftUI
import MapKit
import FestyCore

/// The crew map: an `MKMapView` driven by a `MapSnapshot`. It replaces the SwiftUI `Map` because only MKMapView can draw
/// custom overlays (the festival image) and resolve collisions between many markers.
struct FestyMapView: UIViewRepresentable {
    let snapshot: MapSnapshot
    let controller: MapController
    var onSelectFriend: (String) -> Void
    var onSelectPlace: (String) -> Void
    var onLongPress: (CLLocationCoordinate2D) -> Void
    var onTrackingMode: (MKUserTrackingMode) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> MKMapView {
        let map = MKMapView()
        map.delegate = context.coordinator
        map.showsUserLocation = true
        map.showsCompass = false                       // the compass button lives in SwiftUI, clear of the panels
        map.userTrackingMode = .follow
        map.register(HostedAnnotationView.self, forAnnotationViewWithReuseIdentifier: Coordinator.friendId)
        map.register(HostedAnnotationView.self, forAnnotationViewWithReuseIdentifier: Coordinator.placeId)
        map.register(HostedAnnotationView.self, forAnnotationViewWithReuseIdentifier: Coordinator.coneId)
        map.register(HostedAnnotationView.self, forAnnotationViewWithReuseIdentifier: Coordinator.meId)

        let press = UILongPressGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.longPressed(_:)))
        press.minimumPressDuration = 0.6
        map.addGestureRecognizer(press)

        controller.mapView = map
        context.coordinator.apply(snapshot, to: map)
        return map
    }

    func updateUIView(_ map: MKMapView, context: Context) {
        context.coordinator.parent = self
        context.coordinator.apply(snapshot, to: map)
    }

    // MARK: Annotations

    final class FriendAnnotation: NSObject, MKAnnotation {
        @objc dynamic var coordinate: CLLocationCoordinate2D
        var data: MapSnapshot.Friend
        init(_ data: MapSnapshot.Friend) { self.data = data; coordinate = data.coord.cl }
    }

    final class PlaceAnnotation: NSObject, MKAnnotation {
        @objc dynamic var coordinate: CLLocationCoordinate2D
        var data: MapSnapshot.Place
        init(_ data: MapSnapshot.Place) { self.data = data; coordinate = data.coord.cl }
    }

    /// Sits on my own position and carries the facing cone.
    final class ConeAnnotation: NSObject, MKAnnotation {
        @objc dynamic var coordinate: CLLocationCoordinate2D
        init(_ c: CLLocationCoordinate2D) { coordinate = c }
    }

    /// My dot while the node is my location source, in place of MapKit's (which only knows the phone's GPS).
    final class MeAnnotation: NSObject, MKAnnotation {
        @objc dynamic var coordinate: CLLocationCoordinate2D
        init(_ c: CLLocationCoordinate2D) { coordinate = c }
    }

    // MARK: Coordinator

    final class Coordinator: NSObject, MKMapViewDelegate {
        static let friendId = "friend", placeId = "place", coneId = "cone", meId = "me"

        var parent: FestyMapView
        private var last: MapSnapshot?
        private var friends: [String: FriendAnnotation] = [:]
        private var places: [String: PlaceAnnotation] = [:]
        private var circles: [String: MKCircle] = [:]
        private var circleOwner: [ObjectIdentifier: String] = [:]
        private var routeLine: MKPolyline?
        private var cone: ConeAnnotation?
        private var me: MeAnnotation?
        private var heading: Double?
        private var festivalOverlay: FestivalOverlay?
        private var festivalRenderer: FestivalOverlayRenderer?
        private var festivalAlpha: Double?
        private var baseMapMuted = false

        init(_ parent: FestyMapView) { self.parent = parent }

        // MARK: Applying a snapshot

        func apply(_ s: MapSnapshot, to map: MKMapView) {
            guard s != last else { return }
            last = s
            applyFriends(s.friends, to: map)
            applyPlaces(s.places, to: map)
            applyRoute(s.route, to: map)
            applyFestival(s.festival, to: map)
            applyMe(s.myNodeFix, to: map)
            heading = s.myHeading
            applyCone(to: map)
        }

        // MARK: My dot from the node

        private func applyMe(_ fix: Coordinate?, to map: MKMapView) {
            if let fix {
                if map.showsUserLocation { map.showsUserLocation = false }
                if let me {
                    if Coordinate(me.coordinate) != fix { UIView.animate(withDuration: 0.3) { me.coordinate = fix.cl } }
                } else {
                    let ann = MeAnnotation(fix.cl)
                    me = ann
                    map.addAnnotation(ann)
                }
            } else {
                if let me { map.removeAnnotation(me); self.me = nil }
                if !map.showsUserLocation { map.showsUserLocation = true }
            }
        }

        /// Where I am on the map: the node's fix while it is my source, else MapKit's blue dot.
        private func myFix(on map: MKMapView) -> CLLocationCoordinate2D? {
            me?.coordinate ?? map.userLocation.location?.coordinate
        }

        private func applyFriends(_ list: [MapSnapshot.Friend], to map: MKMapView) {
            let ids = Set(list.map(\.uid))
            for (uid, ann) in friends where !ids.contains(uid) {
                map.removeAnnotation(ann)
                friends[uid] = nil
            }
            for f in list {
                if let ann = friends[f.uid] {
                    if ann.data.coord != f.coord { UIView.animate(withDuration: 0.3) { ann.coordinate = f.coord.cl } }
                    if ann.data != f {
                        ann.data = f
                        if let v = map.view(for: ann) as? HostedAnnotationView { configure(v, for: ann) }
                    }
                } else {
                    let ann = FriendAnnotation(f)
                    friends[f.uid] = ann
                    map.addAnnotation(ann)
                }
                updateCircle(for: f, on: map)
            }
        }

        /// One accuracy circle per live friend; rebuilt only when it has visibly moved or resized.
        private func updateCircle(for f: MapSnapshot.Friend, on map: MKMapView) {
            guard let acc = f.accuracy else { removeCircle(f.uid, from: map); return }
            if let old = circles[f.uid] {
                let moved = CLLocation(latitude: old.coordinate.latitude, longitude: old.coordinate.longitude)
                    .distance(from: CLLocation(latitude: f.coord.lat, longitude: f.coord.lng))
                if moved <= 1 && abs(old.radius - acc) <= 1 { return }
                removeCircle(f.uid, from: map)
            }
            let circle = MKCircle(center: f.coord.cl, radius: acc)
            circles[f.uid] = circle
            circleOwner[ObjectIdentifier(circle)] = f.uid
            map.addOverlay(circle)
        }

        private func removeCircle(_ uid: String, from map: MKMapView) {
            guard let c = circles.removeValue(forKey: uid) else { return }
            circleOwner[ObjectIdentifier(c)] = nil
            map.removeOverlay(c)
        }

        private func applyPlaces(_ list: [MapSnapshot.Place], to map: MKMapView) {
            let refs = Set(list.map(\.ref))
            for (ref, ann) in places where !refs.contains(ref) {
                map.removeAnnotation(ann)
                places[ref] = nil
            }
            for p in list {
                if let ann = places[p.ref] {
                    if ann.data.coord != p.coord { UIView.animate(withDuration: 0.3) { ann.coordinate = p.coord.cl } }
                    if ann.data != p {
                        ann.data = p
                        if let v = map.view(for: ann) as? HostedAnnotationView { configure(v, for: ann) }
                    }
                } else {
                    let ann = PlaceAnnotation(p)
                    places[p.ref] = ann
                    map.addAnnotation(ann)
                }
            }
        }

        private func applyRoute(_ route: [Coordinate]?, to map: MKMapView) {
            if let routeLine { map.removeOverlay(routeLine); self.routeLine = nil }
            guard let route, route.count > 1 else { return }
            let line = MKPolyline(coordinates: route.map(\.cl), count: route.count)
            routeLine = line
            map.addOverlay(line)
        }

        // MARK: Festival overlay

        /// Swaps the overlay only when the festival changes; an opacity change just redraws the one renderer.
        private func applyFestival(_ layer: MapSnapshot.FestivalLayer?, to map: MKMapView) {
            guard let layer else {
                if let festivalOverlay { map.removeOverlay(festivalOverlay) }
                festivalOverlay = nil; festivalRenderer = nil; festivalAlpha = nil
                setBaseMapMuted(false, on: map)
                return
            }
            if festivalOverlay?.festivalKey != layer.loaded.key {
                if let festivalOverlay { map.removeOverlay(festivalOverlay) }
                let overlay = FestivalOverlay(festival: layer.loaded.festival, key: layer.loaded.key)
                festivalOverlay = overlay
                festivalRenderer = FestivalOverlayRenderer(overlay: overlay, image: layer.loaded.image)
                festivalAlpha = nil
                // Index 0 keeps the route line and accuracy circles drawn on top of the picture.
                map.insertOverlay(overlay, at: 0, level: .aboveLabels)
            }
            if festivalAlpha != layer.opacity, let renderer = festivalRenderer {
                festivalAlpha = layer.opacity
                renderer.alpha = layer.opacity
                renderer.setNeedsDisplay()
            }
            setBaseMapMuted(true, on: map)
        }

        /// Under the picture, Apple's map goes quiet: muted colours and no points of interest.
        private func setBaseMapMuted(_ muted: Bool, on map: MKMapView) {
            guard muted != baseMapMuted else { return }
            baseMapMuted = muted
            if muted {
                let config = MKStandardMapConfiguration(elevationStyle: .flat, emphasisStyle: .muted)
                config.pointOfInterestFilter = .excludingAll
                map.preferredConfiguration = config
            } else {
                map.preferredConfiguration = MKStandardMapConfiguration()
            }
        }

        // MARK: Heading cone

        private func applyCone(to map: MKMapView) {
            let fix = myFix(on: map)
            if heading != nil, let fix {
                if let cone { cone.coordinate = fix } else {
                    let c = ConeAnnotation(fix)
                    cone = c
                    map.addAnnotation(c)
                }
            } else if let cone {
                map.removeAnnotation(cone)
                self.cone = nil
            }
            rotateCone(on: map)
        }

        /// The wedge points where the phone faces, relative to how the map is turned.
        private func rotateCone(on map: MKMapView) {
            guard let cone, let heading, let view = map.view(for: cone) else { return }
            view.transform = CGAffineTransform(rotationAngle: (heading - map.camera.heading) * .pi / 180)
        }

        // MARK: MKMapViewDelegate

        func mapView(_ map: MKMapView, viewFor annotation: MKAnnotation) -> MKAnnotationView? {
            switch annotation {
            case let ann as FriendAnnotation:
                let v = map.dequeueReusableAnnotationView(withIdentifier: Self.friendId, for: ann) as! HostedAnnotationView
                configure(v, for: ann)
                return v
            case let ann as PlaceAnnotation:
                let v = map.dequeueReusableAnnotationView(withIdentifier: Self.placeId, for: ann) as! HostedAnnotationView
                configure(v, for: ann)
                return v
            case let ann as MeAnnotation:
                let v = map.dequeueReusableAnnotationView(withIdentifier: Self.meId, for: ann) as! HostedAnnotationView
                v.show(MeDot(), anchor: .center)
                v.displayPriority = .required
                v.zPriority = .max
                v.isEnabled = false
                v.canShowCallout = false
                return v
            case let ann as ConeAnnotation:
                let v = map.dequeueReusableAnnotationView(withIdentifier: Self.coneId, for: ann) as! HostedAnnotationView
                v.show(HeadingCone(angle: 0), anchor: .center)
                v.zPriority = .min
                v.isEnabled = false
                v.canShowCallout = false
                v.transform = .identity
                DispatchQueue.main.async { [weak self, weak map] in if let map { self?.rotateCone(on: map) } }
                return v
            default:
                return nil                      // the blue dot keeps its default view
            }
        }

        private func configure(_ v: HostedAnnotationView, for ann: FriendAnnotation) {
            let f = ann.data
            v.show(FriendMarker(name: f.name, colorHex: f.colorHex, state: f.state), anchor: .center)
            v.displayPriority = .required
            v.zPriority = .max
            v.canShowCallout = false
        }

        private func configure(_ v: HostedAnnotationView, for ann: PlaceAnnotation) {
            let p = ann.data
            switch p.style {
            case .crewPin(let symbol, let meetup, let iconPath):
                let image = iconPath.flatMap { last?.venueSource?.icon($0) }
                v.show(PinMarker(title: p.title, icon: symbol, meetup: meetup, attending: p.attending, image: image),
                       anchor: p.anchor == .bottom ? .bottom : .center)
                v.accessibilityLabel = p.title
            case .venue(let iconPath, let symbol, let tint, let showTitle, let meetups, let soonest):
                let image = iconPath.flatMap { last?.venueSource?.icon($0) }
                v.show(VenueMarker(icon: image, symbol: symbol, tint: Color(hex: tint ?? "#6B7280"), title: showTitle ? p.title : nil,
                                   attending: p.attending, meetups: meetups),
                       anchor: p.anchor == .bottom ? .bottom : .center)
                var label = p.title
                if meetups > 0 {
                    label += ", \(meetups) meetup" + (meetups == 1 ? "" : "s")
                    if let soonest { label += ", next at " + Date(timeIntervalSince1970: Double(soonest) / 1000).formatted(date: .omitted, time: .shortened) }
                }
                v.accessibilityLabel = label
            }
            v.collisionMode = .rectangle                  // crowded low-priority icons step aside when zoomed out
            v.displayPriority = MKFeatureDisplayPriority(rawValue: p.displayPriority)
            v.canShowCallout = false
        }

        func mapView(_ map: MKMapView, didSelect view: MKAnnotationView) {
            let annotation = view.annotation
            switch annotation {
            case let ann as FriendAnnotation: parent.onSelectFriend(ann.data.uid)
            case let ann as PlaceAnnotation: parent.onSelectPlace(ann.data.ref)
            default: return
            }
            if let annotation { map.deselectAnnotation(annotation, animated: false) }
        }

        func mapView(_ map: MKMapView, rendererFor overlay: MKOverlay) -> MKOverlayRenderer {
            switch overlay {
            case let festival as FestivalOverlay:
                return festivalRenderer ?? MKOverlayRenderer(overlay: festival)
            case let circle as MKCircle:
                let r = MKCircleRenderer(circle: circle)
                let hex = circleOwner[ObjectIdentifier(circle)].flatMap { friends[$0]?.data.colorHex } ?? "#888888"
                r.fillColor = UIColor(Color(hex: hex)).withAlphaComponent(0.15)
                return r
            case let line as MKPolyline:
                let r = MKPolylineRenderer(polyline: line)
                r.strokeColor = .systemBlue
                r.lineWidth = 4
                r.lineCap = .round
                r.lineDashPattern = [8, 8]
                return r
            default:
                return MKOverlayRenderer(overlay: overlay)
            }
        }

        func mapViewDidChangeVisibleRegion(_ map: MKMapView) { rotateCone(on: map) }

        func mapView(_ map: MKMapView, didUpdate userLocation: MKUserLocation) {
            guard me == nil else { return }                // the node's fix places the cone while it is my source
            if let cone, let c = userLocation.location?.coordinate { cone.coordinate = c }
            else if heading != nil { applyCone(to: map) }
        }

        func mapView(_ map: MKMapView, didChange mode: MKUserTrackingMode, animated: Bool) {
            // Following needs MapKit's dot, which would be the phone's GPS: with the node as my source the locate
            // button centres on the node's fix once instead, and the dot stays hidden.
            if let me, mode != .none {
                DispatchQueue.main.async { [weak map] in
                    guard let map else { return }
                    map.setUserTrackingMode(.none, animated: false)
                    map.showsUserLocation = false
                    map.setCenter(me.coordinate, animated: animated)
                }
            }
            // Hop off the map callback so SwiftUI state is never changed mid-update.
            DispatchQueue.main.async { [parent] in parent.onTrackingMode(mode) }
        }

        @objc func longPressed(_ gesture: UILongPressGestureRecognizer) {
            guard gesture.state == .began, let map = gesture.view as? MKMapView else { return }
            parent.onLongPress(map.convert(gesture.location(in: map), toCoordinateFrom: map))
        }
    }
}

/// The system's "follow me" button, wired to the map once it exists.
struct TrackingButton: UIViewRepresentable {
    let controller: MapController

    func makeUIView(context: Context) -> MKUserTrackingButton {
        let button = MKUserTrackingButton()
        DispatchQueue.main.async { button.mapView = controller.mapView }
        return button
    }

    func updateUIView(_ button: MKUserTrackingButton, context: Context) {
        if button.mapView == nil { button.mapView = controller.mapView }
    }
}

/// The system compass, which shows only while the map is turned.
struct CompassButton: UIViewRepresentable {
    let controller: MapController

    func makeUIView(context: Context) -> MKCompassButton {
        let button = MKCompassButton()
        button.compassVisibility = .adaptive
        DispatchQueue.main.async { button.mapView = controller.mapView }
        return button
    }

    func updateUIView(_ button: MKCompassButton, context: Context) {
        if button.mapView == nil { button.mapView = controller.mapView }
    }
}

/// The blue dot for my node-sourced position: MapKit's look, so the map reads the same either way.
private struct MeDot: View {
    var body: some View {
        Circle()
            .fill(Color(.systemBlue))
            .frame(width: 18, height: 18)
            .overlay(Circle().stroke(.white, lineWidth: 3))
            .shadow(color: .black.opacity(0.3), radius: 3, y: 1)
    }
}
