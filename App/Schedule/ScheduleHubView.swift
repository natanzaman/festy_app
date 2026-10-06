import SwiftUI
import FestyCore

/// What a tap on a schedule block opens.
@MainActor
struct ScheduleSheetState {
    var openSet: FestivalSet?
    var editor: PlanEditorTarget?
    var info: TimelineEntry?

    /// A lineup set opens its card; a plan I can edit opens the editor; anyone else's plan opens a read-only summary.
    mutating func tap(_ block: ScheduleBlock, model: CrewModel) {
        if let set = block.plan.set { openSet = set }
        else if model.canEdit(block.entry) { editor = PlanEditorTarget(entry: block.entry) }
        else { info = block.entry }
    }
}

/// The three sheets a schedule block can open.
struct ScheduleBlockSheets: ViewModifier {
    let model: CrewModel
    @Binding var state: ScheduleSheetState
    var onShowOnMap: ((PlaceRef) -> Void)?

    func body(content: Content) -> some View {
        content
            .sheet(item: $state.openSet) { SetCardView(model: model, initial: $0, onShowOnMap: onShowOnMap) }
            .sheet(item: $state.editor) { PlanEditorView(model: model, editing: $0.entry) }
            .sheet(item: $state.info) { PlanInfoView(model: model, entry: $0, onShowOnMap: onShowOnMap) }
    }
}

/// The schedule sheet behind the calendar button: my day, the whole crew side by side, the festival lineup, and the plain list.
struct ScheduleHubView: View {
    enum Tab: String, CaseIterable, Identifiable {
        case me = "Me", crew = "Crew", lineup = "Lineup", list = "List"
        var id: String { rawValue }
    }

    let model: CrewModel
    /// Closes the sheet and shows a stage on the map.
    let onShowOnMap: (PlaceRef) -> Void
    @Environment(\.dismiss) private var dismiss
    @AppStorage("scheduleTab") private var tab: Tab = .me
    @State private var showAdd = false
    @State private var sheets = ScheduleSheetState()
    @State private var hidden: Set<String> = []

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker("View", selection: $tab) {
                    ForEach(Tab.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal).padding(.bottom, 4)
                switch tab {
                case .me:
                    DayColumnsView(model: model, columns: model.scheduleColumns(people: [model.myUid], includeCrew: false),
                                   emptyHint: "Nothing on your schedule yet.\nTap + to search the lineup, or browse the Lineup tab.",
                                   open: { sheets.tap($0, model: model) })
                case .crew:
                    crew
                case .lineup:
                    if let festival = model.festivals.active?.festival {
                        LineupGridView(model: model, festival: festival, open: { sheets.openSet = $0 })
                    } else {
                        ContentUnavailableView("No festival", systemImage: "music.mic",
                                               description: Text("This crew isn't using a festival map, so there is no lineup. Plans still work in the Me, Crew and List views."))
                    }
                case .list:
                    ScheduleListBody(model: model, edit: { sheets.editor = PlanEditorTarget(entry: $0) }, openSet: { sheets.openSet = $0 })
                }
            }
            .navigationTitle("Schedule")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } }
                ToolbarItem(placement: .primaryAction) {
                    Button { showAdd = true } label: { Image(systemName: "plus") }.accessibilityLabel("Add to schedule")
                }
            }
            .sheet(isPresented: $showAdd) {
                AddToScheduleSheet(model: model, onCustomPlan: { DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { sheets.editor = PlanEditorTarget(entry: nil) } },
                                   onOpenSet: { set in showAdd = false; DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { sheets.openSet = set } })
            }
            .modifier(ScheduleBlockSheets(model: model, state: $sheets, onShowOnMap: onShowOnMap))
        }
    }

    /// Everyone side by side, with chips to hide or show people.
    private var crew: some View {
        let people = model.schedulePeople
        let colors = model.scheduleColors
        let shown = people.filter { !hidden.contains($0) }
        return VStack(spacing: 0) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(people, id: \.self) { uid in
                        let on = !hidden.contains(uid)
                        Button { if on { hidden.insert(uid) } else { hidden.remove(uid) } } label: {
                            HStack(spacing: 5) {
                                Circle().fill(Color(hex: colors[uid] ?? "#888888")).frame(width: 9, height: 9)
                                Text(model.displayName(of: uid)).font(.caption.weight(.semibold))
                            }
                            .padding(.horizontal, 10).padding(.vertical, 5)
                            .background(on ? Color.secondary.opacity(0.18) : Color.clear, in: Capsule())
                            .overlay(Capsule().strokeBorder(Color.secondary.opacity(on ? 0 : 0.4), style: StrokeStyle(lineWidth: 1, dash: [3])))
                            .opacity(on ? 1 : 0.55)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("\(model.displayName(of: uid)), \(on ? "shown" : "hidden")")
                    }
                }
                .padding(.horizontal)
            }
            .padding(.bottom, 4)
            DayColumnsView(model: model, columns: model.scheduleColumns(people: shown, includeCrew: true),
                           emptyHint: "Nobody has anything planned yet.\nTap + to add sets, or open a set and add it.",
                           open: { sheets.tap($0, model: model) })
        }
    }
}

/// One person's schedule from their card: a single day column. Others' schedules are read-only, but their sets open a card that
/// can put the same set on my own schedule.
struct PersonScheduleView: View {
    let model: CrewModel
    let uid: String
    @Environment(\.dismiss) private var dismiss
    @State private var sheets = ScheduleSheetState()
    @State private var showAdd = false

    var body: some View {
        NavigationStack {
            DayColumnsView(model: model, columns: model.scheduleColumns(people: [uid], includeCrew: false),
                           emptyHint: uid == model.myUid ? "Nothing on your schedule yet." : "\(model.displayName(of: uid)) hasn't planned anything yet.",
                           open: { sheets.tap($0, model: model) })
                .navigationTitle(uid == model.myUid ? "Your schedule" : "\(model.displayName(of: uid))’s schedule")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } }
                    if uid == model.myUid {
                        ToolbarItem(placement: .primaryAction) {
                            Button { showAdd = true } label: { Image(systemName: "plus") }.accessibilityLabel("Add to schedule")
                        }
                    }
                }
                .sheet(isPresented: $showAdd) {
                    AddToScheduleSheet(model: model, onCustomPlan: { DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { sheets.editor = PlanEditorTarget(entry: nil) } },
                                       onOpenSet: { set in showAdd = false; DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { sheets.openSet = set } })
                }
                .modifier(ScheduleBlockSheets(model: model, state: $sheets))
        }
    }
}

/// A plan that isn't mine and didn't come from the lineup: what it is, who made it, when and where.
struct PlanInfoView: View {
    let model: CrewModel
    let entry: TimelineEntry
    var onShowOnMap: ((PlaceRef) -> Void)?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            let plan = ScheduleResolver.resolve(entry.item, festival: model.festivals.active?.festival)
            let clock = model.clock
            List {
                Section {
                    Text(plan.title).font(.title3.bold())
                    LabeledContent("Whose", value: model.ownerLabel(entry))
                }
                Section("When") {
                    LabeledContent("Day", value: clock.longDay(plan.start))
                    LabeledContent("Time", value: clock.range(plan.start, plan.hasEnd ? plan.end : nil))
                    if let note = clock.zoneNote { Text("Times are in \(note)").font(.caption).foregroundStyle(.secondary) }
                }
                if let place = entry.place {
                    Section("Where") {
                        PlaceLabel(model: model, ref: place)
                        if let onShowOnMap { Button { onShowOnMap(place); dismiss() } label: { Label("Show on map", systemImage: "map") } }
                    }
                }
            }
            .navigationTitle("Plan")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } } }
        }
    }
}
