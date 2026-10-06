import SwiftUI
import FestyCore

/// The schedule sheet behind the calendar button: the festival lineup grid, and the plain list of plans.
struct ScheduleHubView: View {
    enum Tab: String, CaseIterable, Identifiable {
        case lineup = "Lineup", list = "List"
        var id: String { rawValue }
    }

    let model: CrewModel
    /// Closes the sheet and shows a stage on the map.
    let onShowOnMap: (PlaceRef) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var tab: Tab = .lineup
    @State private var showAdd = false
    @State private var openSet: FestivalSet?
    @State private var editor: PlanEditorTarget?

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker("View", selection: $tab) {
                    ForEach(Tab.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal).padding(.bottom, 4)
                switch tab {
                case .lineup:
                    if let festival = model.festivals.active?.festival {
                        LineupGridView(model: model, festival: festival, open: { openSet = $0 })
                    } else {
                        ContentUnavailableView("No festival", systemImage: "music.mic",
                                               description: Text("This crew isn't using a festival map, so there is no lineup. Plans still work in the List."))
                    }
                case .list:
                    ScheduleListBody(model: model, edit: { editor = PlanEditorTarget(entry: $0) }, openSet: { openSet = $0 })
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
                AddToScheduleSheet(model: model, onCustomPlan: { DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { editor = PlanEditorTarget(entry: nil) } },
                                   onOpenSet: { set in showAdd = false; DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { openSet = set } })
            }
            .sheet(item: $openSet) { SetCardView(model: model, initial: $0, onShowOnMap: onShowOnMap) }
            .sheet(item: $editor) { PlanEditorView(model: model, editing: $0.entry) }
        }
    }
}
