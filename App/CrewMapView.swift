import SwiftUI
import MapKit
import FestyCore

struct CrewMapView: View {
    let model: CrewModel
    let crew: CrewInfo
    @State private var position: MapCameraPosition = .userLocation(fallback: .automatic)
    @State private var showRoster = false
    @State private var showSchedule = false
    @State private var headingUp = false          // false: north is up; true: the map turns to the way you face
    @State private var cameraHeading = 0.0
    @State private var draft: PinDraft?
    @State private var selectedPin: SelectedPin?
    @State private var selectedMember: SelectedMember?

    var body: some View {
        mapLayer
            .overlay(alignment: .top) { topPanel }
            .overlay(alignment: .bottomTrailing) { mapButtons }
            .overlay(alignment: .bottom) { bottomPanel }
            .onChange(of: model.navTarget) { _, target in if target != nil { fitRoute() } }
            .fullScreenCover(isPresented: Binding(get: { finderActive }, set: { if !$0 { model.finder.stop() } })) {
                FindPreciselyView(model: model)
            }
            .sheet(isPresented: $showSchedule) { ScheduleView(model: model).presentationDetents([.medium, .large]) }
            .sheet(item: $draft) { NewPinView(model: model, draft: $0) }
            .sheet(item: $selectedPin) { PinDetailView(model: model, pinId: $0.id) }
            .sheet(item: $selectedMember) { member in
                UserCardView(model: model, uid: member.id)
                    .presentationDetents([.height(UserCardView.summaryHeight), .large])
                    .presentationDragIndicator(.visible)
                    .presentationBackgroundInteraction(.enabled(upThrough: .height(UserCardView.summaryHeight)))
            }
            .sheet(isPresented: $showRoster) { rosterSheet }
    }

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
            MapReader { proxy in
                Map(position: $position) {
                    UserAnnotation()
                    facingCone
                    routeLine
                    pinAnnotations
                    friendAnnotations(nowMs: nowMs)
                }
                .onMapCameraChange(frequency: .continuous) { cameraHeading = $0.camera.heading }
                .mapControls { MapUserLocationButton(); MapCompass() }
                // Press and hold on the map to drop a pin right there (or to place a pin being moved).
                .gesture(
                    LongPressGesture(minimumDuration: 0.6)
                        .sequenced(before: DragGesture(minimumDistance: 0, coordinateSpace: .local))
                        .onEnded { value in
                            if case .second(true, let drag?) = value, let coordinate = proxy.convert(drag.location, from: .local) {
                                if model.movingPinId != nil { Task { await model.finishMove(at: coordinate) } }
                                else { draft = PinDraft(coordinate: coordinate) }
                            }
                        }
                )
            }
        }
    }

    /// Which way the phone is facing, drawn on your own position.
    @MapContentBuilder private var facingCone: some MapContent {
        if let me = model.myLocation, let heading = model.myHeading {
            Annotation("", coordinate: me.coordinate, anchor: .center) {
                HeadingCone(angle: heading - cameraHeading)
            }
            .annotationTitles(.hidden)
        }
    }

    /// A straight line from you to whoever or whatever you are heading to.
    @MapContentBuilder private var routeLine: some MapContent {
        if let me = model.myLocation, let target = model.navigation?.coordinate {
            MapPolyline(coordinates: [me.coordinate, target])
                .stroke(.blue, style: StrokeStyle(lineWidth: 4, lineCap: .round, dash: [8, 8]))
        }
    }

    @MapContentBuilder private var pinAnnotations: some MapContent {
        ForEach(model.pins.sorted(by: { $0.key < $1.key }), id: \.key) { id, pin in
            Annotation(pin.title, coordinate: pin.coordinate, anchor: .bottom) {
                PinMarker(pin: pin, attending: model.people(for: id).filter { $0.status != .maybe }.count)
                    .onTapGesture { selectedPin = SelectedPin(id: id) }
            }
            .annotationTitles(.hidden)
        }
    }

    @MapContentBuilder private func friendAnnotations(nowMs: Int64) -> some MapContent {
        ForEach(model.locations.sorted(by: { $0.key < $1.key }), id: \.key) { uid, loc in
            if uid != model.myUid, let coord = loc.coordinate {
                let state = MarkerState.of(loc, nowMs: nowMs)
                let profile = model.profiles[uid]
                Annotation(profile?.displayName ?? uid, coordinate: coord) {
                    FriendMarker(name: profile?.displayName ?? "?", colorHex: profile?.avatarColor ?? "#888888", state: state)
                        .onTapGesture { selectedMember = SelectedMember(id: uid) }
                }
                if let acc = loc.acc, state == .live {
                    MapCircle(center: coord, radius: acc)
                        .foregroundStyle(Color(hex: profile?.avatarColor ?? "#888888").opacity(0.15))
                }
            }
        }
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
            Button {
                headingUp.toggle()
                position = .userLocation(followsHeading: headingUp, fallback: .automatic)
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
    /// Zooms the map so both you and your target are in view.
    fileprivate func fitRoute() {
        guard let me = model.myLocation?.coordinate, let target = model.navigation?.coordinate else { return }
        let a = MKMapPoint(me), b = MKMapPoint(target)
        var rect = MKMapRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
        let minSide = 400 * MKMapPointsPerMeterAtLatitude(me.latitude)         // never zoom in tighter than ~400 m
        rect = rect.insetBy(dx: -max(rect.width * 0.5, minSide / 2), dy: -max(rect.height * 0.5, minSide / 2))
        headingUp = false
        position = .rect(rect)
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

private struct FriendMarker: View {
    let name: String
    let colorHex: String
    let state: MarkerState

    var body: some View {
        Text(String(name.prefix(1)))
            .font(.headline).foregroundStyle(.white)
            .frame(width: 34, height: 34)
            .background(fill, in: Circle())
            .overlay(Circle().stroke(.white, lineWidth: 2))
            .shadow(radius: 2)
    }

    private var fill: Color {
        switch state {
        case .live: Color(hex: colorHex)
        case .faded: Color(hex: colorHex).opacity(0.5)
        case .stale, .paused, .offline, .unknown: .gray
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
