import SwiftUI
import FestyCore

struct SelectedVenue: Identifiable { let id: String }     // the poi: ref

/// What opens when a venue is tapped. A stand-in until venues get the full pin treatment (plan, Phase 6).
struct VenueSheet: View {
    let model: CrewModel
    let ref: String
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Group {
                if let loaded = model.festivals.active, let place = PlaceRef(ref), let venue = loaded.festival.poi(for: place) {
                    VStack(spacing: 14) {
                        if let path = venue.poi.icon ?? venue.kind.icon, let image = loaded.icon(path) {
                            Image(uiImage: image).resizable().scaledToFit().frame(width: 72, height: 72)
                        }
                        Text(venue.poi.name).font(.title2.bold())
                        Text(venue.kind.name).foregroundStyle(.secondary)
                        if let note = venue.poi.note { Text(note).font(.footnote) }
                        Spacer()
                    }
                    .padding(.top, 24)
                } else {
                    ContentUnavailableView("Venue not found", systemImage: "mappin.slash")
                }
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }
}
