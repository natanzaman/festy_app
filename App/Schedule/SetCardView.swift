import SwiftUI
import FestyCore

/// The artist card for one set: add it to my schedule, when and where it is, who in the crew has it, and what else is on then.
struct SetCardView: View {
    let model: CrewModel
    let initial: FestivalSet
    /// Closes the schedule and shows the stage on the map.
    var onShowOnMap: ((PlaceRef) -> Void)?
    @Environment(\.dismiss) private var dismiss
    @State private var current: FestivalSet?

    private var set: FestivalSet { current ?? initial }
    private var festival: Festival? { model.festivals.active?.festival }

    var body: some View {
        NavigationStack {
            TimelineView(.periodic(from: .now, by: 30)) { _ in
                List {
                    Section { addButton }
                    header
                    when
                    stage
                    crew
                    sameTime
                }
            }
            .navigationTitle("Set")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } } }
        }
    }

    // MARK: Sections

    private var addButton: some View {
        let on = model.isOnMySchedule(set)
        return Button {
            Task { await model.toggleSet(set) }
        } label: {
            HStack(spacing: 8) {
                Image(systemName: on ? "checkmark" : "plus")
                Text(on ? "On my schedule" : "Add to schedule")
            }
            .font(.headline).frame(maxWidth: .infinity)
        }
        .buttonStyle(.borderedProminent)
        .tint(on ? .green : .accentColor)
        .controlSize(.large)
        .listRowInsets(EdgeInsets())
        .listRowBackground(Color.clear)
        .accessibilityHint(on ? "Takes it off your schedule" : "Puts it on your schedule")
    }

    @ViewBuilder private var header: some View {
        Section {
            VStack(alignment: .leading, spacing: 8) {
                if let path = set.image, let image = model.festivals.active?.icon(path) {
                    Image(uiImage: image).resizable().scaledToFill().frame(maxWidth: .infinity).frame(height: 180).clipped()
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                }
                Text(set.artist).font(.title2.bold())
                if let genre = set.genre, !genre.isEmpty {
                    Text(genre).font(.caption.bold()).padding(.horizontal, 8).padding(.vertical, 3)
                        .background(Color.accentColor.opacity(0.15), in: Capsule())
                }
                if let blurb = set.blurb, !blurb.isEmpty { Text(blurb).font(.body).foregroundStyle(.secondary) }
            }
            .listRowSeparator(.hidden)
        }
    }

    private var when: some View {
        let clock = model.clock
        let now = model.nowMs
        return Section("When") {
            LabeledContent("Day", value: clock.longDay(set.startAt))
            LabeledContent("Time", value: clock.range(set.startAt, set.endAt))
            LabeledContent("Length", value: "\(Int((set.endAt - set.startAt) / 60_000)) min")
            Text(clock.relative(start: set.startAt, end: set.endAt, now: now))
                .font(.subheadline.bold()).foregroundStyle(set.startAt <= now && now < set.endAt ? Color.red : Color.secondary)
            if let note = clock.zoneNote { Text("Times are in \(note)").font(.caption).foregroundStyle(.secondary) }
        }
    }

    @ViewBuilder private var stage: some View {
        if let festival {
            let ref = festival.ref(set.poiId)
            Section("Where") {
                HStack {
                    Circle().fill(model.stageTint(set.poiId)).frame(width: 12, height: 12)
                    Text(festival.stageName(for: set)).font(.body.bold())
                }
                if let onShowOnMap {
                    Button { onShowOnMap(ref); dismiss() } label: { Label("Show on map", systemImage: "map") }
                }
                Button { model.navigate(to: .place(ref)); dismiss() } label: { Label("Navigate there", systemImage: "location.north.line") }
            }
        }
    }

    private var crew: some View {
        let uids = model.crewHaving(set)
        return Section("Crew") {
            if uids.isEmpty {
                Text("No one else has this on their schedule yet.").font(.subheadline).foregroundStyle(.secondary)
            }
            ForEach(uids, id: \.self) { uid in
                HStack(spacing: 8) {
                    Circle().fill(Color(hex: model.profiles[uid]?.avatarColor ?? "#888888")).frame(width: 12, height: 12)
                    Text(model.profiles[uid]?.displayName ?? "…")
                }
            }
        }
    }

    @ViewBuilder private var sameTime: some View {
        if let festival {
            let others = festival.overlapping(set)
            let clashes = others.filter { model.isOnMySchedule($0) }
            if !others.isEmpty {
                Section("At the same time") {
                    if model.isOnMySchedule(set), !clashes.isEmpty {
                        Label("Clashes with \(clashes.count) other set\(clashes.count == 1 ? "" : "s") on your schedule", systemImage: "exclamationmark.triangle.fill")
                            .font(.subheadline).foregroundStyle(.orange)
                    }
                    ForEach(others) { other in
                        HStack {
                            Button { current = other } label: {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(other.artist).font(.body)
                                    Text("\(festival.stageName(for: other)) · \(model.clock.range(other.startAt, other.endAt))")
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                            }
                            .buttonStyle(.plain)
                            Spacer()
                            let added = model.isOnMySchedule(other)
                            Button { Task { await model.toggleSet(other) } } label: {
                                Image(systemName: added ? "checkmark.circle.fill" : "plus.circle").font(.title3)
                            }
                            .buttonStyle(.plain).foregroundStyle(added ? Color.green : Color.accentColor)
                            .accessibilityLabel(added ? "Remove \(other.artist)" : "Add \(other.artist)")
                        }
                    }
                }
            }
        }
    }
}
