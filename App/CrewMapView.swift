import SwiftUI
import MapKit
import FestyCore

struct CrewMapView: View {
    let model: CrewModel
    let crew: CrewInfo
    @State private var controller = MapController()
    @State private var showRoster = false
    @State private var showSchedule = false
    @State private var showLayers = false
    // `-mockMeshUnpaired` and the Mesh page flags open the Mesh sheet at once, so a headless run lands on that page.
    #if DEBUG
    @State private var showMesh = MockMeshWorld.opensSheetAtLaunch
    #else
    @State private var showMesh = false
    #endif
    // `-mockOpenFeed` / `-mockOpenQuickMessage` (DEBUG) open the two event sheets at once for headless screenshots.
    #if DEBUG
    @State private var showFeed = ProcessInfo.processInfo.arguments.contains("-mockOpenFeed")
    @State private var showQuickMessage = ProcessInfo.processInfo.arguments.contains("-mockOpenQuickMessage")
    #else
    @State private var showFeed = false
    @State private var showQuickMessage = false
    #endif
    @State private var fittedFestivalKey: String?
    @State private var headingUp = false          // false: north is up; true: the map turns to the way you face
    @State private var draft: PinDraft?
    @State private var selectedPlace: SelectedPlace?
    @State private var selectedMember: SelectedMember?

    var body: some View {
        mapLayer
            .overlay(alignment: .top) { topPanel }
            .overlay(alignment: .bottomTrailing) { mapButtons }
            .overlay(alignment: .bottomLeading) { zoomButtons }
            .overlay(alignment: .bottom) { bottomPanel }
            .onChange(of: model.navTarget) { _, target in if target != nil { fitRoute() } }
            .onChange(of: model.festivals.active?.key) { _, _ in fitNewFestival() }
            .fullScreenCover(isPresented: Binding(get: { finderActive }, set: { if !$0 { model.finder.stop() } })) {
                FindPreciselyView(model: model)
            }
            .sheet(isPresented: $showLayers) {
                FestivalLayersView(model: model, controller: controller).presentationDetents([.medium])
            }
            .sheet(isPresented: $showSchedule) {
                ScheduleHubView(model: model, onShowOnMap: showOnMap).presentationDetents([.large])
            }
            .sheet(item: $draft) { NewPinView(model: model, draft: $0) }
            .sheet(item: $selectedPlace) { PlaceDetailView(model: model, ref: $0.ref) }
            .sheet(item: $selectedMember) { member in
                UserCardView(model: model, uid: member.id)
                    .presentationDetents([.height(UserCardView.summaryHeight), .large])
                    .presentationDragIndicator(.visible)
                    .presentationBackgroundInteraction(.enabled(upThrough: .height(UserCardView.summaryHeight)))
            }
            .sheet(isPresented: $showRoster) { rosterSheet }
            .sheet(isPresented: $showFeed) { CrewFeedView(model: model).presentationDetents([.medium, .large]) }
            .sheet(isPresented: $showQuickMessage) { QuickMessageSheet(model: model) }
            .sheet(isPresented: Binding(get: { showMesh && meshButtonShown }, set: { showMesh = $0 })) {
                if let mesh = model.mesh {
                    MeshPairingView(model: model, mesh: mesh)
                } else {
                    // The mesh is off for the crew: only the owner gets here, to turn it back on.
                    NavigationStack {
                        MeshSettingsView(model: model).toolbar {
                            ToolbarItem(placement: .cancellationAction) { Button("Done") { showMesh = false } }
                        }
                    }
                }
            }
    }

    /// Closes the schedule, then shows a stage on the map and opens its details.
    private func showOnMap(_ ref: PlaceRef) {
        showSchedule = false
        guard let place = model.place(ref) else { return }
        let rect = MKCoordinateRegion(center: place.coordinate, latitudinalMeters: 500, longitudinalMeters: 500).mapRect
        controller.show(rect, edgePadding: UIEdgeInsets(top: 140, left: 20, bottom: 320, right: 20))
        // A sheet can't be presented while another is still leaving.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { selectedPlace = SelectedPlace(ref: ref) }
    }

    private var meshButtonShown: Bool { model.mesh != nil || (model.isOwner && model.meshAvailable) }

    private var finderActive: Bool {
        switch model.finder.phase {
        case .asking, .ranging: true
        case .idle, .incoming: false
        }
    }

    // MARK: Map

    private var mapLayer: some View {
        TimelineView(.periodic(from: .now, by: 15)) { timeline in
            let nowMs = Int64(timeline.date.timeIntervalSince1970 * 1000)
            FestyMapView(
                snapshot: snapshot(nowMs: nowMs),
                controller: controller,
                onSelectFriend: { selectedMember = SelectedMember(id: $0) },
                onSelectPlace: { ref in if let place = PlaceRef(ref) { selectedPlace = SelectedPlace(ref: place) } },
                // Press and hold on the map to drop a pin right there (or to place a pin being moved).
                onLongPress: { coordinate in
                    if model.movingPinId != nil { Task { await model.finishMove(at: coordinate) } }
                    else { draft = PinDraft(coordinate: coordinate) }
                },
                // The user can pan out of follow mode; keep the toggle honest about it.
                onTrackingMode: { headingUp = ($0 == .followWithHeading) }
            )
            .ignoresSafeArea()
        }
    }

    /// Everything the map draws right now, as values.
    private func snapshot(nowMs: Int64) -> MapSnapshot {
        let friends = model.locations.sorted(by: { $0.key < $1.key }).compactMap { uid, loc -> MapSnapshot.Friend? in
            guard uid != model.myUid, let coord = loc.coordinate else { return nil }
            let state = MarkerState.of(loc, nowMs: nowMs)
            let profile = model.profiles[uid]
            return MapSnapshot.Friend(uid: uid, coord: Coordinate(coord), name: profile?.displayName ?? "?",
                                      colorHex: profile?.avatarColor ?? "#888888", state: state,
                                      accuracy: state == .live ? loc.acc : nil)
        }
        let places = mapPlaces()
        var route: [Coordinate]?
        if let me = model.myLocation, let target = model.navigation?.coordinate {
            route = [Coordinate(me.coordinate), Coordinate(target)]
        }
        var festival: MapSnapshot.FestivalLayer?
        if let loaded = model.festivals.active, model.festivals.mode != .off {
            let base = loaded.festival.manifest.overlay.defaultOpacity ?? 1
            festival = MapSnapshot.FestivalLayer(loaded: loaded, opacity: base * model.festivals.mode.factor)
        }
        var myNodeFix: Coordinate?
        if model.mesh?.myLocationSource == .node, let me = model.myLocation { myNodeFix = Coordinate(me.coordinate) }
        return MapSnapshot(friends: friends, places: places, route: route, myHeading: model.myHeading, myNodeFix: myNodeFix,
                           festival: festival, venueSource: model.festivals.active)
    }

    // MARK: Overlays

    private var topPanel: some View {
        VStack(spacing: 6) {
            CrewBar(model: model, crew: crew, showRoster: $showRoster, showSchedule: $showSchedule)
            SharingBar(model: model)
            if case .incoming(let from) = model.finder.phase { IncomingFindBanner(model: model, from: from) }
            if model.locationDenied { LocationOffBanner() }
            if let status = model.status { Text(status).font(.caption).padding(6).background(.thinMaterial, in: Capsule()) }
        }
    }

    private var mapButtons: some View {
        VStack(spacing: 12) {
            CompassButton(controller: controller).frame(width: 44, height: 44)
            TrackingButton(controller: controller).frame(width: 44, height: 44)
            if model.festivals.active != nil || !model.festivals.catalog.isEmpty {
                Button { showLayers = true } label: {
                    Image(systemName: "map.fill").font(.title3).padding(14)
                        .background(.regularMaterial, in: Circle()).shadow(radius: 2)
                }
                .accessibilityLabel("Festival map")
            }
            if model.meshConfig.enabled, model.meshConfig.chat != .off {
                // The crew feed (premade messages) with what landed since it was last open, and a quick message to send.
                Button { showFeed = true } label: {
                    Image(systemName: "bubble.left.and.bubble.right").font(.title3).padding(14)
                        .background(.regularMaterial, in: Circle()).shadow(radius: 2)
                        .overlay(alignment: .topTrailing) {
                            if model.unreadFeedCount > 0 {
                                Text("\(model.unreadFeedCount)").font(.caption2.bold()).foregroundStyle(.white)
                                    .padding(.horizontal, 5).frame(minWidth: 18, minHeight: 18)
                                    .background(.red, in: Capsule())
                            }
                        }
                }
                .accessibilityLabel(model.unreadFeedCount > 0 ? "Crew feed, \(model.unreadFeedCount) new" : "Crew feed")
                Button { showQuickMessage = true } label: {
                    Image(systemName: "text.bubble").font(.title3).padding(14)
                        .background(.regularMaterial, in: Circle()).shadow(radius: 2)
                }
                .accessibilityLabel("Quick message")
            }
            if meshButtonShown {
                // The LoRa node: green once the link is up, so the map says at a glance whether the mesh is listening.
                // With the mesh off for the crew only the owner has it, slashed, to reach the settings.
                let ready = model.mesh?.link.isReady == true
                Button { showMesh = true } label: {
                    Image(systemName: ready ? "antenna.radiowaves.left.and.right" : "antenna.radiowaves.left.and.right.slash")
                        .font(.title3).padding(14)
                        .foregroundStyle(ready ? Color.green : Color.accentColor)
                        .background(.regularMaterial, in: Circle()).shadow(radius: 2)
                }
                .accessibilityLabel(model.mesh == nil ? "Mesh settings (off)" : ready ? "Mesh node connected" : "Mesh node")
            }
            Button {
                headingUp.toggle()
                controller.setFollow(headingUp: headingUp)
            } label: {
                Image(systemName: headingUp ? "location.north.line.fill" : "location.north")
                    .font(.title3).padding(14)
                    .foregroundStyle(headingUp ? Color.white : Color.accentColor)
                    .background(headingUp ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.regularMaterial), in: Circle())
                    .shadow(radius: 2)
            }
            .accessibilityLabel(headingUp ? "Map follows the way you face" : "North is up")
            Button {
                if let here = model.myCoordinate { draft = PinDraft(coordinate: here) }
            } label: {
                Image(systemName: "mappin.and.ellipse").font(.title3).padding(14)
                    .background(.regularMaterial, in: Circle()).shadow(radius: 2)
            }
            .disabled(model.myCoordinate == nil)
        }
        .padding(.trailing, 16)
        .padding(.bottom, model.navigation == nil ? 40 : 190)
    }

    /// + and − for zooming without pinching.
    private var zoomButtons: some View {
        VStack(spacing: 0) {
            Button { controller.zoom(in: true) } label: {
                Image(systemName: "plus").font(.title3.weight(.semibold)).frame(width: 46, height: 46).contentShape(Rectangle())
            }
            .accessibilityLabel("Zoom in")
            Divider().frame(width: 28)
            Button { controller.zoom(in: false) } label: {
                Image(systemName: "minus").font(.title3.weight(.semibold)).frame(width: 46, height: 46).contentShape(Rectangle())
            }
            .accessibilityLabel("Zoom out")
        }
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
        .shadow(radius: 2)
        .padding(.leading, 16)
        .padding(.bottom, model.navigation == nil ? 40 : 190)
    }

    @ViewBuilder private var bottomPanel: some View {
        if let nav = model.navigation {
            NavigationCard(model: model, nav: nav).padding(.bottom, 24)
        } else if let id = model.movingPinId, let pin = model.pins[id] {
            HStack {
                Text("Press and hold the map to move “\(pin.title)”").font(.footnote)
                Button("Cancel") { model.cancelMove() }.font(.footnote.bold())
            }
            .padding(10).background(.regularMaterial, in: Capsule()).padding(.bottom, 40)
        }
    }

    private var rosterSheet: some View {
        RosterView(model: model) { uid in
            showRoster = false
            selectedMember = SelectedMember(id: uid)
        }
        .presentationDetents([.medium, .large])
    }
}

extension CrewMapView {
    /// Crew pins and festival venues as map places. A meetup anchored to a venue that is on the map is not drawn on its own:
    /// the venue carries a flag badge instead (venues stay shown in Real map mode, so this doesn't depend on the picture).
    fileprivate func mapPlaces() -> [MapSnapshot.Place] {
        var venues = venuePlaces()
        let visible = Set(venues.map(\.ref))
        var anchored: [String: (count: Int, soonest: Int64?)] = [:]
        var crew: [MapSnapshot.Place] = []
        for (id, pin) in model.pins.sorted(by: { $0.key < $1.key }) {
            if pin.kind == .meetup, let anchor = pin.anchorRef, visible.contains(anchor) {
                let old = anchored[anchor]
                let soonest = [old?.soonest, pin.meetAt].compactMap { $0 }.min()
                anchored[anchor] = ((old?.count ?? 0) + 1, soonest)
                continue
            }
            let iconPath = pin.festivalKindId.flatMap { model.festivals.active?.festival.kind($0)?.icon }
            crew.append(MapSnapshot.Place(
                ref: Pin.ref(id), coord: Coordinate(pin.coordinate), title: pin.title,
                style: .crewPin(symbol: pin.symbolName, meetup: pin.kind == .meetup, iconPath: iconPath),
                attending: model.people(for: .pin(id)).filter { $0.status != .maybe && $0.status != .cleared }.count,
                displayPriority: MKFeatureDisplayPriority.required.rawValue, anchor: .bottom))
        }
        for i in venues.indices {
            guard let m = anchored[venues[i].ref], case .venue(let path, let symbol, let tint, let showTitle, _, _) = venues[i].style else { continue }
            venues[i].style = .venue(iconPath: path, symbol: symbol, tint: tint, showTitle: showTitle, meetups: m.count, soonest: m.soonest)
        }
        return crew + venues
    }

    /// The active festival's venues as map places, minus the kinds switched off.
    fileprivate func venuePlaces() -> [MapSnapshot.Place] {
        let store = model.festivals
        guard let festival = store.active?.festival else { return [] }
        return festival.pois.values.sorted(by: { $0.id < $1.id }).compactMap { venue in
            guard !store.hiddenKinds.contains(venue.kind.id) else { return nil }
            let ref = festival.ref(venue.id).string
            let attending = model.intents[ref]?.values.filter { [.going, .here, .checkedIn].contains($0.status) }.count ?? 0
            let priority: Float = switch venue.kind.priority {
            case .required: 1000
            case .high: 750
            case .low: 250
            }
            return MapSnapshot.Place(
                ref: ref, coord: Coordinate(venue.coordinate), title: venue.poi.name,
                style: .venue(iconPath: venue.poi.icon ?? venue.kind.icon, symbol: venue.kind.symbol ?? "mappin",
                              tint: venue.kind.tint, showTitle: venue.kind.priority == .required, meetups: 0, soonest: nil),
                attending: attending, displayPriority: priority, anchor: .center)
        }
    }

    /// The first time a festival shows, frame it, unless I'm clearly somewhere else (more than 2 km away).
    fileprivate func fitNewFestival() {
        guard let loaded = model.festivals.active, fittedFestivalKey != loaded.key else { return }
        fittedFestivalKey = loaded.key
        if let me = model.myCoordinate, loaded.festival.distance(from: me) > 2_000 { return }
        headingUp = false
        controller.show(loaded.festival.mapRect, edgePadding: UIEdgeInsets(top: 140, left: 20, bottom: 220, right: 20))
    }

    /// Zooms the map so both you and your target are in view.
    fileprivate func fitRoute() {
        guard let me = model.myLocation?.coordinate, let target = model.navigation?.coordinate else { return }
        let a = MKMapPoint(me), b = MKMapPoint(target)
        var rect = MKMapRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
        let minSide = 400 * MKMapPointsPerMeterAtLatitude(me.latitude)         // never zoom in tighter than ~400 m
        rect = rect.insetBy(dx: -max(rect.width * 0.5, minSide / 2), dy: -max(rect.height * 0.5, minSide / 2))
        headingUp = false
        controller.show(rect, edgePadding: UIEdgeInsets(top: 140, left: 20, bottom: 220, right: 20))
    }
}

private struct CrewBar: View {
    let model: CrewModel
    let crew: CrewInfo
    @Binding var showRoster: Bool
    @Binding var showSchedule: Bool

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(crew.meta.name).font(.headline)
                Text("Code \(crew.meta.joinCode)").font(.caption.monospaced()).foregroundStyle(.secondary)
            }
            Spacer()
            Button { showSchedule = true } label: { Image(systemName: "calendar") }
            Button { showRoster = true } label: { Image(systemName: "person.2") }
            ShareLink(item: "Join my Festy crew \"\(crew.meta.name)\" with code \(crew.meta.joinCode)") {
                Image(systemName: "square.and.arrow.up")
            }
            Menu {
                Button("Leave crew", role: .destructive) { Task { await model.leaveCrew() } }
                Button("Sign out") { Task { await model.signOut() } }
            } label: { Image(systemName: "ellipsis.circle") }
        }
        .padding(10)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
        .padding(.horizontal)
    }
}

private struct SharingBar: View {
    let model: CrewModel

    var body: some View {
        VStack(spacing: 6) {
            Picker("Sharing", selection: Binding(get: { model.sharing }, set: { model.setSharing($0) })) {
                Text("Sharing live").tag(SharingState.live)
                Text("Paused").tag(SharingState.paused)
            }
            .pickerStyle(.segmented)
            .padding(8)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
            .padding(.horizontal)
            if model.sharing == .paused {
                Label("Paused: your crew can't see where you are", systemImage: "eye.slash")
                    .font(.caption).padding(8)
                    .background(.orange.opacity(0.9), in: Capsule()).foregroundStyle(.white)
            }
        }
    }
}

private struct LocationOffBanner: View {
    var body: some View {
        Button {
            if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
        } label: {
            Label("Location is off. Tap to fix it in Settings.", systemImage: "location.slash")
                .font(.caption).padding(8)
                .background(.red.opacity(0.9), in: Capsule()).foregroundStyle(.white)
        }
    }
}

extension Color {
    init(hex: String) {
        let s = hex.trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        let v = UInt32(s, radix: 16) ?? 0x888888
        self.init(red: Double((v >> 16) & 0xFF) / 255, green: Double((v >> 8) & 0xFF) / 255, blue: Double(v & 0xFF) / 255)
    }
}
