import SwiftUI
import MapKit
import FestyCore

/// A spot someone dropped that the crew can see and head to.
struct PinMarker: View {
    let title: String
    let icon: String                 // SF Symbol name
    let meetup: Bool
    let attending: Int               // people who said going or are already here
    var image: UIImage? = nil        // a festival icon, when the pin wears one

    init(title: String, icon: String, meetup: Bool, attending: Int, image: UIImage? = nil) {
        self.title = title; self.icon = icon; self.meetup = meetup; self.attending = attending; self.image = image
    }

    init(pin: Pin, attending: Int, image: UIImage? = nil) {
        self.init(title: pin.title, icon: pin.symbolName, meetup: pin.kind == .meetup, attending: attending, image: image)
    }

    var body: some View {
        VStack(spacing: 2) {
            ZStack(alignment: .topTrailing) {
                tile
                if attending > 0 {
                    Text("\(attending)").font(.caption2.bold()).foregroundStyle(.white)
                        .frame(minWidth: 16, minHeight: 16).background(.green, in: Circle())
                        .offset(x: 6, y: -6)
                }
            }
            Text(title).font(.caption2.bold()).lineLimit(1)
                .padding(.horizontal, 4).background(.thinMaterial, in: Capsule())
        }
    }

    private var tile: some View {
        Group {
            if let image {
                Image(uiImage: image).resizable().scaledToFit().padding(2)
                    .background(.white, in: RoundedRectangle(cornerRadius: 10))
            } else {
                Image(systemName: icon)
                    .font(.subheadline.bold()).foregroundStyle(.white)
                    .frame(width: 34, height: 34)
                    .background(meetup ? Color.orange : Color.indigo, in: RoundedRectangle(cornerRadius: 10))
            }
        }
        .frame(width: 34, height: 34)
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(.white, lineWidth: 2))
        .shadow(radius: 2)
    }
}

struct PinDraft: Identifiable {
    let id = UUID()
    let coordinate: CLLocationCoordinate2D
    /// Presets, for a meetup started from a venue.
    var kind: PinKind = .custom
    var title = ""
    var anchor: PlaceRef?
    var meetAt: Date?
}

/// Creates a pin at `draft`, or edits an existing one when `editingPinId` is set.
struct NewPinView: View {
    let model: CrewModel
    let draft: PinDraft?
    var editingPinId: String?
    @Environment(\.dismiss) private var dismiss

    @State private var newCoordinate: CLLocationCoordinate2D?
    @State private var loaded = false

    @State private var kind: PinKind = .custom
    @State private var title = ""
    @State private var note = ""
    @State private var icon = "mappin"
    @State private var meetAt = Date().addingTimeInterval(30 * 60)
    @State private var busy = false

    @ViewBuilder private func festivalIcon(_ kind: FestivalKind, loaded: LoadedFestival) -> some View {
        if let path = kind.icon, let image = loaded.icon(path) {
            Image(uiImage: image).resizable().scaledToFit().frame(width: 30, height: 30)
        } else {
            Image(systemName: kind.symbol ?? "mappin").font(.title3).foregroundStyle(Color(hex: kind.tint ?? "#6B7280"))
        }
    }

    private func load() {
        guard !loaded else { return }
        loaded = true
        if let id = editingPinId, let pin = model.pins[id] {
            kind = pin.kind; title = pin.title; note = pin.note ?? ""; icon = pin.icon ?? "mappin"
            if let ms = pin.meetAt { meetAt = Date(timeIntervalSince1970: Double(ms) / 1000) }
        } else if let draft {
            kind = draft.kind; title = draft.title
            if let when = draft.meetAt { meetAt = when }
        }
    }

    private static let icons = ["mappin", "music.mic", "drop.fill", "fork.knife", "cross.case.fill", "figure.walk", "tent.fill", "bolt.fill"]

    var body: some View {
        NavigationStack {
            Form {
                Picker("Type", selection: $kind) {
                    Text("Spot").tag(PinKind.custom)
                    Text("Meetup").tag(PinKind.meetup)
                }
                .pickerStyle(.segmented)
                Section {
                    TextField(kind == .meetup ? "Meet at… (e.g. Main Stage)" : "Name (e.g. Water refill)", text: $title)
                    TextField("Note (optional)", text: $note)
                    if kind == .meetup {
                        DatePicker("When", selection: $meetAt, displayedComponents: [.hourAndMinute, .date])
                    }
                }
                Section("Icon") {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 4), spacing: 12) {
                        ForEach(Self.icons, id: \.self) { name in
                            Image(systemName: name).font(.title3).frame(maxWidth: .infinity, minHeight: 40)
                                .background(icon == name ? Color.accentColor.opacity(0.2) : .clear, in: RoundedRectangle(cornerRadius: 8))
                                .onTapGesture { icon = name }
                        }
                    }
                }
                if let loaded = model.festivals.active {
                    Section(loaded.festival.manifest.name) {
                        LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 4), spacing: 12) {
                            ForEach(loaded.festival.manifest.kinds) { kind in
                                let value = Pin.festivalIconPrefix + kind.id
                                festivalIcon(kind, loaded: loaded)
                                    .frame(maxWidth: .infinity, minHeight: 40)
                                    .background(icon == value ? Color.accentColor.opacity(0.2) : .clear, in: RoundedRectangle(cornerRadius: 8))
                                    .onTapGesture { icon = value }
                                    .accessibilityLabel(kind.name)
                            }
                        }
                    }
                }
                if editingPinId != nil, let here = model.myCoordinate {
                    Section {
                        Button(newCoordinate == nil ? "Move to my location" : "Will move to my location") { newCoordinate = here }
                    }
                }
                if let status = model.status { Section { Text(status).foregroundStyle(.red) } }
            }
            .onAppear(perform: load)
            .navigationTitle(editingPinId != nil ? "Edit pin" : (kind == .meetup ? "New meetup" : "New pin"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(editingPinId != nil ? "Save" : "Drop") {
                        busy = true
                        Task {
                            let name = title.trimmingCharacters(in: .whitespaces)
                            if let id = editingPinId {
                                await model.updatePin(id: id, kind: kind, title: name, note: note, icon: icon,
                                                      meetAt: meetAt, coordinate: newCoordinate)
                            } else if let draft {
                                await model.dropPin(kind: kind, title: name, note: note, icon: icon,
                                                    at: draft.coordinate, meetAt: kind == .meetup ? meetAt : nil, anchor: draft.anchor)
                            }
                            busy = false
                            if model.status == nil { dismiss() }
                        }
                    }
                    .disabled(title.trimmingCharacters(in: .whitespaces).isEmpty || busy)
                }
            }
        }
    }
}

struct SelectedPlace: Identifiable {
    let ref: PlaceRef
    var id: String { ref.string }
}

/// A crew pin or a festival venue: where it is, who is going, and what to do about it.
struct PlaceDetailView: View {
    let model: CrewModel
    let ref: PlaceRef
    @Environment(\.dismiss) private var dismiss
    @State private var showEdit = false
    @State private var meetupDraft: PinDraft?
    @State private var nested: SelectedPlace?
    @State private var openSet: FestivalSet?

    var body: some View {
        NavigationStack {
            if let place = model.place(ref) {
                List {
                    header(place)
                    Section {
                        Button {
                            model.navigate(to: .place(ref)); dismiss()
                        } label: { Label("Navigate here", systemImage: "location.north.line.fill") }
                    }
                    Section("Are you going?") {
                        if model.myStatus(for: ref) == .here {
                            Label("You're here", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                        } else if model.myStatus(for: ref) == .checkedIn {
                            Label("You're checked in", systemImage: "checkmark.seal.fill").foregroundStyle(.green)
                        }
                        HStack {
                            statusButton("Going", .going, "figure.walk")
                            statusButton("Maybe", .maybe, "questionmark")
                            statusButton("Not going", nil, "xmark")
                        }
                        .buttonStyle(.bordered)
                        if place.pin?.kind == .meetup {
                            // One tap, no distance check: the crew hears it over the mesh and the cloud alike.
                            Button { model.checkIn(at: ref) } label: { Label("Check in", systemImage: "checkmark.seal") }
                                .disabled(model.myStatus(for: ref) == .checkedIn)
                        }
                    }
                    Section("Who's going") {
                        let people = model.people(for: ref)
                        if people.isEmpty { Text("Nobody yet").foregroundStyle(.secondary) }
                        ForEach(people, id: \.uid) { person in
                            HStack {
                                Text(person.name + (person.uid == model.myUid ? " (you)" : ""))
                                Spacer()
                                Text(label(person.status)).foregroundStyle(person.status == .here ? .green : .secondary)
                            }
                        }
                    }
                    if place.venue != nil { venueSections(place) }
                    if let pin = place.pin, model.canEdit(pin), case .pin(let id) = ref {
                        Section {
                            Button("Move on map") { model.beginMove(id); dismiss() }
                            Button("Delete pin", role: .destructive) {
                                Task { await model.deletePin(id: id); dismiss() }
                            }
                        }
                    }
                }
                .navigationTitle(place.title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
                    if let pin = place.pin, model.canEdit(pin) {
                        ToolbarItem(placement: .cancellationAction) { Button("Edit") { showEdit = true } }
                    }
                }
                .sheet(isPresented: $showEdit) {
                    if case .pin(let id) = ref { NewPinView(model: model, draft: nil, editingPinId: id) }
                }
                .sheet(item: $meetupDraft) { NewPinView(model: model, draft: $0) }
                .sheet(item: $nested) { PlaceDetailView(model: model, ref: $0.ref) }
                .sheet(item: $openSet) { SetCardView(model: model, initial: $0) }
            } else {
                ContentUnavailableView(ref.pinId != nil ? "This pin was removed" : "This place isn't on the map",
                                       systemImage: "mappin.slash")
            }
        }
        .presentationDetents([.medium, .large])
    }

    @ViewBuilder private func header(_ place: CrewModel.PlaceInfo) -> some View {
        if let venue = place.venue {
            Section {
                HStack(spacing: 14) {
                    if let image = model.festivalIcon(for: place) {
                        Image(uiImage: image).resizable().scaledToFit().frame(width: 56, height: 56)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(venue.kind.name).font(.subheadline).foregroundStyle(.secondary)
                        if let note = venue.poi.note { Text(note).font(.footnote) }
                    }
                }
            }
        } else if let pin = place.pin {
            Section {
                if let note = pin.note { Text(note) }
                if pin.kind == .meetup, let ms = pin.meetAt {
                    Label(Date(timeIntervalSince1970: Double(ms) / 1000).formatted(date: .abbreviated, time: .shortened),
                          systemImage: "clock")
                }
                if let anchor = pin.anchorRef.flatMap(PlaceRef.init), let at = model.place(anchor) {
                    Label("At " + at.title, systemImage: "mappin.and.ellipse")
                }
                Label("Dropped by " + (model.profiles[pin.createdBy]?.displayName ?? "…"), systemImage: "person")
                    .foregroundStyle(.secondary)
            }
        }
    }

    /// Venues can't be edited or moved, but the crew can meet at them.
    @ViewBuilder private func venueSections(_ place: CrewModel.PlaceInfo) -> some View {
        stageSets(place)
        Section {
            Button {
                meetupDraft = PinDraft(coordinate: place.coordinate, kind: .meetup, title: "Meet at " + place.title,
                                       anchor: ref, meetAt: Date().addingTimeInterval(30 * 60))
            } label: { Label("Make a meetup here", systemImage: "flag.fill") }
        }
        let meetups = model.pins.filter { $0.value.anchorRef == ref.string }
            .sorted { ($0.value.meetAt ?? .max, $0.key) < ($1.value.meetAt ?? .max, $1.key) }
        if !meetups.isEmpty {
            Section("Meetups here") {
                ForEach(meetups, id: \.key) { id, pin in
                    Button { nested = SelectedPlace(ref: .pin(id)) } label: {
                        HStack {
                            Label(pin.title, systemImage: "flag.fill")
                            Spacer()
                            if let ms = pin.meetAt {
                                Text(Date(timeIntervalSince1970: Double(ms) / 1000).formatted(date: .omitted, time: .shortened))
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
        }
    }

    /// For a stage with a lineup: what is on now and what is next, each with a + for my schedule.
    @ViewBuilder private func stageSets(_ place: CrewModel.PlaceInfo) -> some View {
        if let venue = place.venue, let festival = model.festivals.active?.festival, festival.manifest.sets.contains(where: { $0.poiId == venue.id }) {
            let now = model.nowMs
            let live = festival.current(onStage: venue.id, at: now)
            let next = festival.upcoming(onStage: venue.id, after: now, limit: live == nil ? 3 : 2)
            if live != nil || !next.isEmpty {
                Section("Now and next") {
                    if let live { setRow(live, festival, prefix: "Now") }
                    ForEach(next) { setRow($0, festival, prefix: nil) }
                }
            }
        }
    }

    private func setRow(_ set: FestivalSet, _ festival: Festival, prefix: String?) -> some View {
        let added = model.isOnMySchedule(set)
        return HStack {
            Button { openSet = set } label: {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        if let prefix { Text(prefix).font(.caption2.bold()).padding(.horizontal, 6).padding(.vertical, 2).background(Color.red, in: Capsule()).foregroundStyle(.white) }
                        Text(set.artist)
                    }
                    Text("\(model.clock.longDay(set.startAt)) · \(model.clock.range(set.startAt, set.endAt))").font(.caption).foregroundStyle(.secondary)
                }
            }
            .buttonStyle(.plain)
            Spacer()
            Button { Task { await model.toggleSet(set) } } label: { Image(systemName: added ? "checkmark.circle.fill" : "plus.circle").font(.title3) }
                .buttonStyle(.plain).foregroundStyle(added ? Color.green : Color.accentColor)
                .accessibilityLabel(added ? "Remove \(set.artist) from my schedule" : "Add \(set.artist) to my schedule")
        }
    }

    private func statusButton(_ title: String, _ status: IntentStatus?, _ symbol: String) -> some View {
        // "Not going" clears my answer, so it is never shown as selected.
        let selected = status != nil && model.myStatus(for: ref) == status
        return Button {
            Task { await model.setMyStatus(status, for: ref) }
        } label: {
            VStack(spacing: 4) {
                Image(systemName: symbol)
                Text(title).font(.caption).lineLimit(1).minimumScaleFactor(0.8)
            }
            .frame(maxWidth: .infinity)
        }
        .tint(selected ? .accentColor : .gray)
        .fontWeight(selected ? .bold : .regular)
    }

    private func label(_ status: IntentStatus) -> String {
        switch status {
        case .going: "Going"
        case .maybe: "Maybe"
        case .here: "Here"
        case .checkedIn: "Checked in"
        case .cleared: ""                                      // a tombstone; CrewModel filters it out before it gets here
        }
    }
}
