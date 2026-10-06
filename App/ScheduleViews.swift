import SwiftUI
import FestyCore

/// The crew timeline in its own sheet: used for one person's full schedule (from their card) and as the list view.
struct ScheduleView: View {
    let model: CrewModel
    /// When set, shows only this person's own plans (their "full schedule"), not the whole crew's timeline.
    var person: String?
    @Environment(\.dismiss) private var dismiss
    @State private var editor: PlanEditorTarget?
    @State private var openSet: FestivalSet?

    var body: some View {
        NavigationStack {
            ScheduleListBody(model: model, person: person, edit: { editor = PlanEditorTarget(entry: $0) }, openSet: { openSet = $0 })
                .navigationTitle(person.map { $0 == model.myUid ? "Your schedule" : "\(model.profiles[$0]?.displayName ?? "Their")’s schedule" } ?? "Schedule")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } }
                    if person == nil || person == model.myUid {
                        ToolbarItem(placement: .primaryAction) {
                            Button { editor = PlanEditorTarget(entry: nil) } label: { Image(systemName: "plus") }
                        }
                    }
                }
                .sheet(item: $editor) { PlanEditorView(model: model, editing: $0.entry) }
                .sheet(item: $openSet) { SetCardView(model: model, initial: $0) }
        }
    }
}

/// The flat list of plans, one section per day, soonest first. The container decides what tapping a row does.
struct ScheduleListBody: View {
    let model: CrewModel
    var person: String?
    /// A plan of mine or the crew's was tapped: open the editor.
    let edit: (TimelineEntry) -> Void
    /// A plan that came from the lineup was tapped: open its set card.
    let openSet: (FestivalSet) -> Void

    var body: some View {
        let entries = person.map { PlanTimeline.merge(crew: [:], members: [$0: model.memberPlans[$0] ?? [:]]) } ?? model.timeline
        let days = PlanTimeline.byDay(entries, calendar: model.clock.calendar)
        Group {
            if days.isEmpty {
                ContentUnavailableView("No plans yet", systemImage: "calendar",
                                       description: Text(person == nil ? "Add what the crew is doing, or what you're up to." : "Nothing planned yet."))
            } else {
                List {
                    ForEach(days, id: \.day) { day in
                        Section(model.clock.longDay(Int64(day.day.timeIntervalSince1970 * 1000) + 3_600_000)) {
                            ForEach(day.entries) { entry in
                                row(entry)
                                    .contentShape(Rectangle())
                                    .onTapGesture { tapped(entry) }
                                    .swipeActions {
                                        if model.canEdit(entry) {
                                            Button("Delete", role: .destructive) { Task { await model.deletePlan(entry) } }
                                        }
                                    }
                            }
                        }
                    }
                }
            }
        }
    }

    private func tapped(_ entry: TimelineEntry) {
        if let set = model.festivals.active?.festival.set(forPlan: entry.item) { openSet(set) }
        else if model.canEdit(entry) { edit(entry) }
    }

    private func row(_ entry: TimelineEntry) -> some View {
        let item = entry.item
        let past = Date(timeIntervalSince1970: Double(item.endAt ?? item.startAt) / 1000) < .now
        return HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .trailing, spacing: 2) {
                Text(time(item.startAt)).font(.subheadline.monospacedDigit().bold()).lineLimit(1).minimumScaleFactor(0.8)
                if let end = item.endAt { Text(time(end)).font(.caption.monospacedDigit()).foregroundStyle(.secondary) }
            }
            .frame(width: 84, alignment: .trailing)
            VStack(alignment: .leading, spacing: 3) {
                Text(item.title).font(.body)
                HStack(spacing: 6) {
                    Text(model.ownerLabel(entry))
                        .font(.caption2.bold()).padding(.horizontal, 6).padding(.vertical, 2)
                        .background(entry.owner == .crew ? Color.orange.opacity(0.2) : Color.blue.opacity(0.15), in: Capsule())
                    if let place = entry.place { PlaceLabel(model: model, ref: place) }
                }
            }
        }
        .opacity(past ? 0.45 : 1)
    }

    private func time(_ ms: Int64) -> String { model.clock.time(ms) }
}

struct PlanEditorTarget: Identifiable {
    let id = UUID()
    let entry: TimelineEntry?
}

struct PlanEditorView: View {
    let model: CrewModel
    let editing: TimelineEntry?
    @Environment(\.dismiss) private var dismiss

    @State private var title = ""
    @State private var start = Date().addingTimeInterval(3600)
    @State private var hasEnd = false
    @State private var end = Date().addingTimeInterval(2 * 3600)
    @State private var place: PlaceRef?
    @State private var mine = false
    @State private var loaded = false

    var body: some View {
        NavigationStack {
            Form {
                if editing == nil {
                    Picker("For", selection: $mine) {
                        Text("Whole crew").tag(false)
                        Text("Just me").tag(true)
                    }
                    .pickerStyle(.segmented)
                }
                Section {
                    TextField("What's the plan?", text: $title)
                    DatePicker("Starts", selection: $start)
                    Toggle("Has an end time", isOn: $hasEnd)
                    if hasEnd { DatePicker("Ends", selection: $end, in: start...) }
                }
                Section("Where") {
                    Picker("Place", selection: $place) {
                        Text("Nowhere in particular").tag(PlaceRef?.none)
                        // A plan may point at a pin that was deleted or another festival's venue; keep it selectable.
                        if let current = place, model.place(current) == nil {
                            Text("Unavailable place").tag(PlaceRef?.some(current))
                        }
                        if !model.pins.isEmpty {
                            Section("Crew pins") {
                                ForEach(model.pins.sorted { ($0.value.title, $0.key) < ($1.value.title, $1.key) }, id: \.key) { id, pin in
                                    Text(pin.title).tag(PlaceRef?.some(.pin(id)))
                                }
                            }
                        }
                        ForEach(venueGroups, id: \.kind.id) { group in
                            Section(group.kind.name) {
                                ForEach(group.venues) { venue in
                                    Text(venue.poi.name).tag(PlaceRef?.some(group.ref(venue)))
                                }
                            }
                        }
                    }
                }
                if let status = model.status { Section { Text(status).foregroundStyle(.red) } }
            }
            .navigationTitle(editing == nil ? "New plan" : "Edit plan")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        Task {
                            await model.savePlan(title: title.trimmingCharacters(in: .whitespaces), start: start,
                                                 end: hasEnd ? max(end, start) : nil, place: place, mine: mine, editing: editing)
                            if model.status == nil { dismiss() }
                        }
                    }
                    .disabled(title.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .onAppear(perform: load)
        }
    }

    /// The active festival's venues, one group per kind, stages first.
    private var venueGroups: [(kind: FestivalKind, venues: [ResolvedPOI], ref: (ResolvedPOI) -> PlaceRef)] {
        guard let festival = model.festivals.active?.festival else { return [] }
        let rank: [FestivalKind.Priority: Int] = [.required: 0, .high: 1, .low: 2]
        return festival.manifest.kinds
            .sorted { (rank[$0.priority]!, $0.name) < (rank[$1.priority]!, $1.name) }
            .compactMap { kind in
                let venues = festival.pois.values.filter { $0.poi.kind == kind.id }.sorted { ($0.poi.name, $0.id) < ($1.poi.name, $1.id) }
                return venues.isEmpty ? nil : (kind: kind, venues: venues, ref: { festival.ref($0.id) })
            }
    }

    private func load() {
        guard !loaded, let item = editing?.item else { return }
        loaded = true
        title = item.title
        start = Date(timeIntervalSince1970: Double(item.startAt) / 1000)
        if let endAt = item.endAt { hasEnd = true; end = Date(timeIntervalSince1970: Double(endAt) / 1000) }
        place = editing?.place
    }
}
