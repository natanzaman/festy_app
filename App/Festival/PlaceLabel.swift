import SwiftUI
import FestyCore

extension CrewModel {
    /// The festival icon for a venue, or for a crew pin that wears one ("fest:<kind>").
    func festivalIcon(for place: PlaceInfo) -> UIImage? {
        guard let loaded = festivals.active else { return nil }
        if let venue = place.venue { return (venue.poi.icon ?? venue.kind.icon).flatMap(loaded.icon) }
        if let kindId = place.pin?.festivalKindId, let path = loaded.festival.kind(kindId)?.icon { return loaded.icon(path) }
        return nil
    }
}

/// Where a plan or pin is: the festival icon (or pin symbol) and the name.
struct PlaceLabel: View {
    let model: CrewModel
    let ref: PlaceRef

    var body: some View {
        if let place = model.place(ref) {
            HStack(spacing: 4) {
                if let image = model.festivalIcon(for: place) {
                    Image(uiImage: image).resizable().scaledToFit().frame(width: 16, height: 16)
                } else {
                    Image(systemName: place.pin?.symbolName ?? "mappin")
                }
                Text(place.title)
            }
            .font(.caption).foregroundStyle(.secondary)
        }
    }
}
