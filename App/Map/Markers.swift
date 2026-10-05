import SwiftUI
import FestyCore

/// A friend's dot on the map: their initial in their colour, dimmed as the fix ages.
struct FriendMarker: View {
    let name: String
    let colorHex: String
    let state: MarkerState

    var body: some View {
        Text(String(name.prefix(1)))
            .font(.headline).foregroundStyle(.white)
            .frame(width: 34, height: 34)
            .background(fill, in: Circle())
            .overlay(Circle().stroke(.white, lineWidth: 2))
            .shadow(radius: 2)
    }

    private var fill: Color {
        switch state {
        case .live: Color(hex: colorHex)
        case .faded: Color(hex: colorHex).opacity(0.5)
        case .stale, .paused, .offline, .unknown: .gray
        }
    }
}
