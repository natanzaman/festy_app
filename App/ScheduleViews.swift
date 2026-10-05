import SwiftUI
import FestyCore

/// The crew timeline: the shared crew plan and everyone's own plans in one list, soonest first.
struct ScheduleView: View {
    let model: CrewModel
    /// When set, shows only this person's own plans (their "full schedule"), not the whole crew's timeline.
    var person: String?
    @Environment(\.dismiss) private var dismiss
    @State private var editor: PlanEditorTarget?

    var body: some View {
        NavigationStack {
            let entries = person.map { PlanTimeline.merge(crew: [:], members: [$0: model.memberPlans[$0] ?? [:]]) } ?? model.timeline
            let days = PlanTimeline.byDay(entries)
            Group {
                if days.isEmpty {
                    ContentUnavailableView("No plans yet", systemImage: "calendar",
                                           description: Text(person == nil ? "Add what the crew is doing, or what you're up to." : "Nothing planned yet."))
                } else {
                    List {
                        ForEach(days, id: \.day) { day in
                            Section(day.day.formatted(.dateTime.weekday(.wide).month().day())) {
                                ForEach(day.entries) { entry in
                                    row(entry)
                                        .contentShape(Rectangle())
                                        .onTapGesture { if model.canEdit(entry) { editor = PlanEditorTarget(entry: entry) } }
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
        }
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
                    if let pinId = entry.pinId, let pin = model.pins[pinId] {
                        Label(pin.title, systemImage: pin.icon ?? "mappin").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }
        .opacity(past ? 0.45 : 1)
    }

    private func time(_ ms: Int64) -> String {
        Date(timeIntervalSince1970: Double(ms) / 1000).formatted(date: .omitted, time: .shortened)
    }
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
    @State private var pinId: String?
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
                    Picker("Pin", selection: $pinId) {
                        Text("Nowhere in particular").tag(String?.none)
                        ForEach(model.pins.sorted { $0.value.title < $1.value.title }, id: \.key) { id, pin in
                            Text(pin.title).tag(String?.some(id))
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
                                                 end: hasEnd ? max(end, start) : nil, pinId: pinId, mine: mine, editing: editing)
                            if model.status == nil { dismiss() }
                        }
                    }
                    .disabled(title.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .onAppear(perform: load)
        }
    }

    private func load() {
        guard !loaded, let item = editing?.item else { return }
        loaded = true
        title = item.title
        start = Date(timeIntervalSince1970: Double(item.startAt) / 1000)
        if let endAt = item.endAt { hasEnd = true; end = Date(timeIntervalSince1970: Double(endAt) / 1000) }
        pinId = editing?.pinId
    }
}
