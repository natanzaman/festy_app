import SwiftUI
import MapKit
import FestyCore

/// How the festival map is shown: over the real map, blended, or hidden. Opened from the map button.
struct FestivalLayersView: View {
    let model: CrewModel
    let controller: MapController
    @Environment(\.dismiss) private var dismiss

    private var store: FestivalStore { model.festivals }

    var body: some View {
        NavigationStack {
            Form {
                festivalChoice
                if let loaded = store.active {
                    Section {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(loaded.festival.manifest.name).font(.headline)
                            Text(dates(loaded.festival.manifest)).font(.caption).foregroundStyle(.secondary)
                        }
                        Picker("Map", selection: Binding(get: { store.mode }, set: { store.mode = $0 })) {
                            ForEach(FestivalStore.OverlayMode.allCases) { Text($0.title).tag($0) }
                        }
                        .pickerStyle(.segmented)
                        Button("Show whole festival") {
                            controller.show(loaded.festival.mapRect, edgePadding: UIEdgeInsets(top: 140, left: 20, bottom: 220, right: 20))
                            dismiss()
                        }
                    }
                    Section("Places") {
                        ForEach(loaded.festival.manifest.kinds) { kind in
                            kindRow(kind, loaded: loaded)
                        }
                    }
                }
                #if DEBUG
                debugSection
                #endif
            }
            .navigationTitle("Festival map")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }

    /// Which festival map this crew uses. A crew made for a festival keeps it; an older crew can pick one on this phone.
    @ViewBuilder private var festivalChoice: some View {
        Section("Festival map") {
            if model.festivalSetByCrew {
                Label(store.active?.festival.manifest.name ?? "Festival", systemImage: "checkmark.circle")
                Text("Chosen when the crew was made.").font(.caption).foregroundStyle(.secondary)
            } else {
                Picker("Festival", selection: Binding(get: { store.active?.festival.id ?? "" },
                                                      set: { id in Task { await model.chooseFestival(id.isEmpty ? nil : id) } })) {
                    Text("No festival").tag("")
                    ForEach(store.catalog) { Text($0.name).tag($0.id) }
                }
                Text("Only changes the map on this phone.").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    /// One kind of place: its icon, name and how many there are, with an eye to hide or show them on the map.
    private func kindRow(_ kind: FestivalKind, loaded: LoadedFestival) -> some View {
        let count = loaded.festival.pois.values.filter { $0.poi.kind == kind.id }.count
        let hidden = store.hiddenKinds.contains(kind.id)
        return HStack(spacing: 12) {
            Group {
                if let path = kind.icon, let image = loaded.icon(path) {
                    Image(uiImage: image).resizable().scaledToFit()
                } else {
                    Image(systemName: kind.symbol ?? "mappin").foregroundStyle(Color(hex: kind.tint ?? "#6B7280"))
                }
            }
            .frame(width: 28, height: 28)
            Text(kind.name)
            Text("\(count)").foregroundStyle(.secondary)
            Spacer()
            Button("Nearest") {
                guard let here = model.myCoordinate, let nearest = loaded.festival.nearest(kind: kind.id, to: here).first else { return }
                model.navigate(to: .place(loaded.festival.ref(nearest.id)))
                dismiss()
            }
            .font(.caption.bold())
            .buttonStyle(.bordered)
            .disabled(model.myCoordinate == nil || count == 0)
            Button { store.setKind(kind.id, hidden: !hidden) } label: {
                Image(systemName: hidden ? "eye.slash" : "eye").foregroundStyle(hidden ? .secondary : Color.accentColor)
            }
            .buttonStyle(.borderless)
            .accessibilityLabel(hidden ? "Show \(kind.name)" : "Hide \(kind.name)")
        }
        .opacity(hidden ? 0.5 : 1)
    }

    private func dates(_ m: FestivalManifest) -> String {
        let f = DateFormatter()
        f.dateStyle = .medium
        f.timeStyle = .none
        f.timeZone = TimeZone(identifier: m.timeZone)
        let start = f.string(from: Date(timeIntervalSince1970: Double(m.startsAt) / 1000))
        let end = f.string(from: Date(timeIntervalSince1970: Double(m.endsAt) / 1000))
        return start == end ? start : "\(start) – \(end)"
    }

    #if DEBUG
    private var debugSection: some View {
        Section("Debug") {
            Picker("Festival", selection: Binding(get: { store.active?.festival.id ?? "" },
                                                   set: { id in Task { await store.activate(eventId: id, force: true) } })) {
                ForEach(store.catalog) { Text($0.name).tag($0.id) }
            }
            Button("Move festival to my location") {
                if let here = model.myCoordinate { store.relocateToMe(here) }
            }
            .disabled(model.myCoordinate == nil || store.active == nil)
            Button("Reset") {
                Task { await store.activate(eventId: store.active?.festival.id, force: true) }
            }
        }
    }
    #endif
}
