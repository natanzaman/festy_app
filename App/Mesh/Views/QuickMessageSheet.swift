import SwiftUI
import CoreLocation
import FestyCore

/// A premade message to the crew: pick a line (the crew's allowed subset of the starter catalogue), optionally the pin it
/// is about, send. One per 30 s: the button counts down. The message is a `feed/` write first; the mesh event goes out
/// too when the node is ready, so the sheet works with no node at all.
struct QuickMessageSheet: View {
    let model: CrewModel
    @Environment(\.dismiss) private var dismiss
    @State private var code: Int?
    @State private var aboutRef: String?

    private var entries: [PremadeCatalogue.Entry] { PremadeCatalogue.starter.entries(allowed: model.meshConfig.premade) }

    /// The closest crew pins first (all of them, by title, with no fix yet), a short list to pick "about" from.
    private var nearbyPins: [(id: String, pin: Pin)] {
        let pins = model.pins.map { (id: $0.key, pin: $0.value) }
        let sorted: [(id: String, pin: Pin)]
        if let me = model.myCoordinate {
            sorted = pins.sorted { Navigation.distance(from: me, to: $0.pin.coordinate) < Navigation.distance(from: me, to: $1.pin.coordinate) }
        } else {
            sorted = pins.sorted { ($0.pin.title, $0.id) < ($1.pin.title, $1.id) }
        }
        return Array(sorted.prefix(8))
    }

    var body: some View {
        NavigationStack {
            TimelineView(.periodic(from: .now, by: 1)) { timeline in
                let nowMs = Int64(timeline.date.timeIntervalSince1970 * 1000)
                Form {
                    Section("Message") {
                        ForEach(entries, id: \.code) { entry in
                            Button { code = entry.code } label: {
                                HStack {
                                    Text(entry.text).foregroundStyle(.primary)
                                    Spacer()
                                    if code == entry.code { Image(systemName: "checkmark").foregroundStyle(Color.accentColor) }
                                }
                            }
                        }
                    }
                    if !nearbyPins.isEmpty {
                        Section("About") {
                            Picker("Pin", selection: $aboutRef) {
                                Text("Nothing in particular").tag(String?.none)
                                ForEach(nearbyPins, id: \.id) { Text($0.pin.title).tag(Optional(MeshRef.pin($0.id))) }
                            }
                        }
                    }
                    Section { Text(delivery).font(.footnote).foregroundStyle(.secondary) }
                }
                .navigationTitle("Quick message")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                    ToolbarItem(placement: .confirmationAction) {
                        let wait = waitSeconds(nowMs: nowMs)
                        Button(wait > 0 ? "Send (\(wait) s)" : "Send") {
                            if let code { model.sendQuickMessage(code: code, ref: aboutRef) }
                            dismiss()
                        }
                        .disabled(code == nil || wait > 0 || !canSend)
                    }
                }
            }
        }
    }

    /// Chat off is the owner's choice: nothing goes anywhere.
    private var canSend: Bool { model.meshConfig.enabled && model.meshConfig.chat != .off }

    private func waitSeconds(nowMs: Int64) -> Int {
        guard let last = model.lastMessageSentMs, !MessageSend.allowed(lastSentMs: last, nowMs: nowMs) else { return 0 }
        return Int((last + MessageSend.minIntervalMs - nowMs + 999) / 1000)
    }

    private var delivery: String {
        if !canSend { return "Chat is off for this crew. The owner can turn it on in the mesh settings." }
        if model.mesh?.isCrewReady == true { return "Goes to the crew over the mesh and through the cloud." }
        return "No mesh node ready: this goes through the cloud only, and over the mesh once a node is connected."
    }
}
