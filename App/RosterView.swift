import SwiftUI
import CoreLocation
import FestyCore

/// Everyone in the crew with their state, so a paused or offline friend (who has no marker) is still visible.
struct RosterView: View {
    let model: CrewModel
    let onSelect: (String) -> Void                    // start guidance to this member
    @State private var showFeed = false

    var body: some View {
        NavigationStack {
            TimelineView(.periodic(from: .now, by: 15)) { timeline in
                let nowMs = Int64(timeline.date.timeIntervalSince1970 * 1000)
                List(model.members) { member in
                    Button {
                        if member.location.coordinate != nil { onSelect(member.id) }
                    } label: {
                        row(member, nowMs: nowMs)
                    }
                    .disabled(member.location.coordinate == nil || member.isMe)
                }
            }
            .navigationTitle("Crew")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if model.meshConfig.enabled, model.meshConfig.chat != .off {
                    ToolbarItem(placement: .primaryAction) {
                        Button { showFeed = true } label: { Label("Feed", systemImage: "bubble.left.and.bubble.right") }
                            .badge(model.unreadFeedCount)
                    }
                }
            }
            .sheet(isPresented: $showFeed) { CrewFeedView(model: model) }
        }
    }

    private func row(_ m: CrewModel.Member, nowMs: Int64) -> some View {
        let state = MarkerState.of(m.location, nowMs: nowMs)
        return HStack(spacing: 12) {
            Circle().fill(Color(hex: m.profile?.avatarColor ?? "#888888")).frame(width: 12, height: 12)
            VStack(alignment: .leading, spacing: 2) {
                Text((m.profile?.displayName ?? "…") + (m.isMe ? " (you)" : "")).foregroundStyle(.primary)
                Text(Self.statusText(state, m.location, nowMs: nowMs)).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if let battery = m.location.battery {
                Label("\(Int(battery * 100))%", systemImage: "battery.50").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    /// "Live", "Paused · seen 3 min ago", … (also used on the user card). A mesh or relayed fix over 15 min old reads
    /// "Last seen 14:05" (MeshKit rule 15): the marker stays, with its real time. A fresh mesh fix reads "Via mesh"
    /// ("Via relay" when a friend's phone relayed it), and "Via mesh · last fix 3 min ago" once faded.
    static func statusText(_ state: MarkerState, _ loc: LiveLocation, nowMs: Int64) -> String {
        if LastSeen.applies(to: loc, nowMs: nowMs), let fixTs = loc.fixTs {
            return "Last seen " + MeshWording.lastSeenTime(atMs: fixTs)
        }
        let seen = loc.lastSeen.map { ago(nowMs - $0) }
        if loc.source != .cloud, state == .live || state == .faded {
            let via = loc.source == .relayed ? "Via relay" : "Via mesh"
            return state == .live ? via : via + " · last fix " + ago(nowMs - (loc.fixTs ?? nowMs))
        }
        switch state {
        case .live: return "Live"
        case .faded: return "Live, last fix " + ago(nowMs - (loc.fixTs ?? nowMs))
        case .stale: return "No recent fix · " + ago(nowMs - (loc.fixTs ?? nowMs))
        case .paused: return "Paused" + (seen.map { " · seen \($0)" } ?? "")
        case .offline: return "Offline" + (seen.map { " · seen \($0)" } ?? "")
        case .unknown: return "Waiting for location…"
        }
    }

    private static func ago(_ ms: Int64) -> String {
        let s = max(0, ms / 1000)
        if s < 60 { return "just now" }
        if s < 3600 { return "\(s / 60) min ago" }
        return "\(s / 3600) h ago"
    }
}
