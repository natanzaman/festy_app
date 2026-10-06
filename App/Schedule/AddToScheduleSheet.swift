import SwiftUI
import FestyCore

/// Search the lineup by artist or stage and add sets to my schedule. Rows stay open so several can be added.
struct AddToScheduleSheet: View {
    let model: CrewModel
    /// A custom plan (the old "New plan" form) for things that aren't in the lineup.
    let onCustomPlan: () -> Void
    let onOpenSet: (FestivalSet) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""

    private var festival: Festival? { model.festivals.active?.festival }

    var body: some View {
        NavigationStack {
            List {
                if let festival, !festival.manifest.sets.isEmpty {
                    let results = festival.search(query, limit: 80)
                    if results.isEmpty {
                        ContentUnavailableView.search(text: query)
                    } else {
                        ForEach(grouped(results, in: festival), id: \.day.id) { group in
                            Section(model.clock.longDay(group.day.start + 3_600_000)) {
                                ForEach(group.sets) { set in row(set, festival) }
                            }
                        }
                    }
                } else {
                    Section {
                        Text(festival == nil ? "This crew has no festival, so there is no lineup to search." : "This festival has no set times yet.")
                            .foregroundStyle(.secondary)
                    }
                }
                Section {
                    Button { dismiss(); onCustomPlan() } label: { Label("Custom plan…", systemImage: "square.and.pencil") }
                } footer: { Text("For anything that isn't a set, like dinner or meeting at the gate.") }
            }
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Artist or stage")
            .textInputAutocapitalization(.never)
            .navigationTitle("Add to schedule")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }

    private func grouped(_ sets: [FestivalSet], in festival: Festival) -> [(day: LineupDay, sets: [FestivalSet])] {
        var out: [(day: LineupDay, sets: [FestivalSet])] = []
        for set in sets {
            let day = festival.dayStart(of: set.startAt)
            if let i = out.firstIndex(where: { $0.day.id == day.id }) { out[i].sets.append(set) } else { out.append((day, [set])) }
        }
        return out.sorted { $0.day.start < $1.day.start }
    }

    private func row(_ set: FestivalSet, _ festival: Festival) -> some View {
        let added = model.isOnMySchedule(set)
        return HStack {
            Button { onOpenSet(set) } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text(set.artist).font(.body)
                    HStack(spacing: 6) {
                        Circle().fill(model.stageTint(set.poiId)).frame(width: 8, height: 8)
                        Text("\(festival.stageName(for: set)) · \(model.clock.range(set.startAt, set.endAt))")
                    }
                    .font(.caption).foregroundStyle(.secondary)
                }
            }
            .buttonStyle(.plain)
            Spacer()
            Button { Task { await model.toggleSet(set) } } label: {
                Image(systemName: added ? "checkmark.circle.fill" : "plus.circle").font(.title2)
            }
            .buttonStyle(.plain).foregroundStyle(added ? Color.green : Color.accentColor)
            .accessibilityLabel(added ? "Remove \(set.artist) from my schedule" : "Add \(set.artist) to my schedule")
        }
    }
}
