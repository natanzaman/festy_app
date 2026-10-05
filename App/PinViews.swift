import SwiftUI
import MapKit
import FestyCore

/// A spot someone dropped that the crew can see and head to.
struct PinMarker: View {
    let title: String
    let icon: String
    let meetup: Bool
    let attending: Int               // people who said going or are already here

    init(title: String, icon: String, meetup: Bool, attending: Int) {
        self.title = title; self.icon = icon; self.meetup = meetup; self.attending = attending
    }

    init(pin: Pin, attending: Int) {
        self.init(title: pin.title, icon: pin.icon ?? (pin.kind == .meetup ? "flag.fill" : "mappin"),
                  meetup: pin.kind == .meetup, attending: attending)
    }

    var body: some View {
        VStack(spacing: 2) {
            ZStack(alignment: .topTrailing) {
                Image(systemName: icon)
                    .font(.subheadline.bold()).foregroundStyle(.white)
                    .frame(width: 34, height: 34)
                    .background(meetup ? Color.orange : Color.indigo, in: RoundedRectangle(cornerRadius: 10))
                    .overlay(RoundedRectangle(cornerRadius: 10).stroke(.white, lineWidth: 2))
                    .shadow(radius: 2)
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
}

struct PinDraft: Identifiable {
    let id = UUID()
    let coordinate: CLLocationCoordinate2D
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

    private func load() {
        guard !loaded, let id = editingPinId, let pin = model.pins[id] else { return }
        loaded = true
        kind = pin.kind; title = pin.title; note = pin.note ?? ""; icon = pin.icon ?? "mappin"
        if let ms = pin.meetAt { meetAt = Date(timeIntervalSince1970: Double(ms) / 1000) }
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
                                                    at: draft.coordinate, meetAt: kind == .meetup ? meetAt : nil)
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

struct SelectedPin: Identifiable { let id: String }

struct PinDetailView: View {
    let model: CrewModel
    let pinId: String
    @Environment(\.dismiss) private var dismiss
    @State private var showEdit = false

    var body: some View {
        NavigationStack {
            if let pin = model.pins[pinId] {
                List {
                    Section {
                        if let note = pin.note { Text(note) }
                        if pin.kind == .meetup, let ms = pin.meetAt {
                            Label(Date(timeIntervalSince1970: Double(ms) / 1000).formatted(date: .abbreviated, time: .shortened),
                                  systemImage: "clock")
                        }
                        Label("Dropped by " + (model.profiles[pin.createdBy]?.displayName ?? "…"), systemImage: "person")
                            .foregroundStyle(.secondary)
                    }
                    Section {
                        Button {
                            model.navigate(to: .pin(pinId)); dismiss()
                        } label: { Label("Navigate here", systemImage: "location.north.line.fill") }
                    }
                    Section("Are you going?") {
                        if model.myStatus(for: pinId) == .here {
                            Label("You're here", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                        }
                        HStack {
                            statusButton("Going", .going, "figure.walk")
                            statusButton("Maybe", .maybe, "questionmark")
                            statusButton("Not going", nil, "xmark")
                        }
                        .buttonStyle(.bordered)
                    }
                    Section("Who's going") {
                        let people = model.people(for: pinId)
                        if people.isEmpty { Text("Nobody yet").foregroundStyle(.secondary) }
                        ForEach(people, id: \.uid) { person in
                            HStack {
                                Text(person.name + (person.uid == model.myUid ? " (you)" : ""))
                                Spacer()
                                Text(label(person.status)).foregroundStyle(person.status == .here ? .green : .secondary)
                            }
                        }
                    }
                    if model.canEdit(pin) {
                        Section {
                            Button("Move on map") { model.beginMove(pinId); dismiss() }
                            Button("Delete pin", role: .destructive) {
                                Task { await model.deletePin(id: pinId); dismiss() }
                            }
                        }
                    }
                }
                .navigationTitle(pin.title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
                    if model.canEdit(pin) {
                        ToolbarItem(placement: .cancellationAction) { Button("Edit") { showEdit = true } }
                    }
                }
                .sheet(isPresented: $showEdit) { NewPinView(model: model, draft: nil, editingPinId: pinId) }
            } else {
                ContentUnavailableView("This pin was removed", systemImage: "mappin.slash")
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func statusButton(_ title: String, _ status: IntentStatus?, _ symbol: String) -> some View {
        // "Not going" clears my answer, so it is never shown as selected.
        let selected = status != nil && model.myStatus(for: pinId) == status
        return Button {
            Task { await model.setMyStatus(status, for: pinId) }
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
        switch status { case .going: "Going"; case .maybe: "Maybe"; case .here: "Here" }
    }
}
