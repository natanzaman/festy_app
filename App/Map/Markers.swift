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

/// A festival venue on the map: the icon cut from the festival's own map, in the same tile as a crew pin.
struct VenueMarker: View {
    let icon: UIImage?
    let symbol: String
    let tint: Color
    let title: String?                   // only stages carry a label, to keep the map clear
    let attending: Int
    let meetups: Int                     // crew meetups anchored at this venue

    var body: some View {
        ZStack(alignment: .topTrailing) {
            tile
            if attending > 0 {
                Text("\(attending)").font(.caption2.bold()).foregroundStyle(.white)
                    .frame(minWidth: 16, minHeight: 16).background(.green, in: Circle())
                    .offset(x: 6, y: -6)
            }
        }
        .overlay(alignment: .topLeading) {
            if meetups > 0 {
                HStack(spacing: 1) {
                    Image(systemName: "flag.fill").font(.system(size: 9, weight: .bold))
                    if meetups > 1 { Text("\(meetups)").font(.system(size: 9, weight: .bold)) }
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 4).frame(minWidth: 16, minHeight: 16).background(.orange, in: Capsule())
                .offset(x: -6, y: -6)
            }
        }
        .overlay(alignment: .top) {
            // Drawn below the tile without changing the tile's size, so the icon stays on its coordinate.
            if let title {
                Text(title).font(.caption2.bold()).lineLimit(1).fixedSize()
                    .padding(.horizontal, 4).background(.thinMaterial, in: Capsule())
                    .offset(y: 38)
            }
        }
    }

    private var tile: some View {
        Group {
            if let icon {
                Image(uiImage: icon).resizable().scaledToFit().padding(2)
                    .background(.white, in: RoundedRectangle(cornerRadius: 10))
            } else {
                Image(systemName: symbol).font(.subheadline.bold()).foregroundStyle(.white)
                    .frame(width: 34, height: 34).background(tint, in: RoundedRectangle(cornerRadius: 10))
            }
        }
        .frame(width: 34, height: 34)
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(.white, lineWidth: 2))
        .shadow(radius: 2)
    }
}
