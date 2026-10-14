import SwiftUI
import FestyCore

/// The crew's premade messages, newest first: who, what, when, and the pin it was about when it named one.
struct CrewFeedView: View {
    let model: CrewModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            TimelineView(.periodic(from: .now, by: 15)) { timeline in
                let nowMs = Int64(timeline.date.timeIntervalSince1970 * 1000)
                let items = model.feedItems
                Group {
                    if items.isEmpty {
                        ContentUnavailableView("Nothing yet", systemImage: "bubble.left.and.bubble.right",
                                               description: Text("Quick messages from the crew show up here."))
                    } else {
                        List(items) { item in row(item, nowMs: nowMs) }
                    }
                }
            }
            .navigationTitle("Crew feed")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        // Opening the feed is reading it: the badge on the map counts what lands after this.
        .onAppear { model.markFeedSeen() }
        .onDisappear { model.markFeedSeen() }
    }

    private func row(_ item: FeedItem, nowMs: Int64) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(name(item.uid)).font(.subheadline.bold())
                Spacer()
                Text(Self.ago(nowMs - item.at)).font(.caption).foregroundStyle(.secondary)
            }
            Text(item.text)
            if let ref = item.ref {
                Label(refName(ref), systemImage: "mappin.and.ellipse").font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
    }

    private func name(_ uid: String) -> String {
        uid == model.myUid ? "You" : (model.profiles[uid]?.displayName ?? "…")
    }

    /// A pin or venue still on the map by its title; the ref itself for anything else (a deleted pin, another grammar).
    private func refName(_ ref: String) -> String {
        PlaceRef(ref).flatMap { model.place($0) }?.title ?? ref
    }

    static func ago(_ ms: Int64) -> String {
        let s = max(0, ms / 1000)
        if s < 60 { return "just now" }
        if s < 3600 { return "\(s / 60) min ago" }
        if s < 86_400 { return "\(s / 3600) h ago" }
        return "\(s / 86_400) d ago"
    }
}
