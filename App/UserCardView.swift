import SwiftUI
import MapKit
import FestyCore

struct SelectedMember: Identifiable { let id: String }

/// A friend's card. The part you see first is where they are and a Navigate button; pull it up for the rest.
/// New sections go in `details`, below the schedule.
struct UserCardView: View {
    let model: CrewModel
    let uid: String
    @Environment(\.dismiss) private var dismiss
    @State private var showFullSchedule = false

    /// How much of the sheet is the summary, so the card can rest at just that height.
    static let summaryHeight: CGFloat = 255

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                summary
                    .frame(minHeight: Self.summaryHeight - 20, alignment: .top)
                details
            }
            .padding(.horizontal, 20)
            .padding(.top, 20)
            .padding(.bottom, 40)
        }
        .scrollBounceBehavior(.basedOnSize)
        .sheet(isPresented: $showFullSchedule) { PersonScheduleView(model: model, uid: uid) }
    }

    // MARK: Summary (what shows when the card is small)

    private var summary: some View {
        let profile = model.profiles[uid]
        let location = model.locations[uid]
        return VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 14) {
                Circle().fill(Color(hex: profile?.avatarColor ?? "#888888")).frame(width: 46, height: 46)
                    .overlay(Text(String((profile?.displayName ?? "?").prefix(1))).font(.title3.bold()).foregroundStyle(.white))
                VStack(alignment: .leading, spacing: 3) {
                    Text(profile?.displayName ?? "…").font(.title2.bold())
                    TimelineView(.periodic(from: .now, by: 15)) { timeline in
                        Text(statusLine(location, now: timeline.date)).font(.subheadline).foregroundStyle(.secondary)
                    }
                }
                Spacer()
            }
            if let line = locationLine { Label(line, systemImage: "location").font(.subheadline).foregroundStyle(.secondary) }
            navigateButton
        }
    }

    private func statusLine(_ location: LiveLocation?, now: Date) -> String {
        guard let location else { return "Not sharing yet" }
        let nowMs = Int64(now.timeIntervalSince1970 * 1000)
        return RosterView.statusText(MarkerState.of(location, nowMs: nowMs), location, nowMs: nowMs)
    }

    /// "140 m · NE" from my GPS to theirs, when both are known.
    private var locationLine: String? {
        guard let nav = model.navState(for: .friend(uid)), let distance = nav.distance, let bearing = nav.bearing else { return nil }
        var text = MKDistanceFormatter().string(fromDistance: distance) + " · " + Navigation.compassPoint(bearing)
        if let accuracy = nav.accuracy, accuracy >= 5 { text += " · ±" + MKDistanceFormatter().string(fromDistance: accuracy.rounded()) }
        return text
    }

    @ViewBuilder private var navigateButton: some View {
        let hasLocation = model.locations[uid]?.coordinate != nil
        if model.navTarget == .friend(uid) {
            Button { model.stopNavigation() } label: {
                Label("Stop navigating", systemImage: "xmark").frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
        } else {
            Button {
                model.navigate(to: .friend(uid))
                dismiss()
            } label: {
                Label("Navigate", systemImage: "location.north.line.fill").frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .disabled(!hasLocation)
            if !hasLocation {
                Text("They aren't sharing a location right now.").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    // MARK: Details (pull the card up to see these)

    @ViewBuilder private var details: some View {
        schedule
    }

    private var schedule: some View {
        let nowMs = model.nowMs
        let upcoming = PlanTimeline.upcoming(plans: model.memberPlans[uid] ?? [:], owner: uid, from: nowMs, hours: 24, limit: 4)
        return VStack(alignment: .leading, spacing: 10) {
            Text("Next 24 hours").font(.headline)
            if upcoming.isEmpty {
                Text("Nothing planned.").foregroundStyle(.secondary)
            } else {
                ForEach(upcoming) { entry in planRow(entry) }
            }
            Button { showFullSchedule = true } label: {
                Label("Open full schedule", systemImage: "calendar").frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .padding(.top, 4)
        }
    }

    private func planRow(_ entry: TimelineEntry) -> some View {
        let item = entry.item
        return HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .trailing, spacing: 1) {
                Text(model.clock.time(item.startAt)).font(.subheadline.monospacedDigit().bold())
                    .lineLimit(1).minimumScaleFactor(0.8)
                // Said only when it isn't today, so "12:00 PM" tomorrow isn't read as today.
                if model.clock.day(item.startAt) != model.clock.day(model.nowMs) {
                    Text(model.clock.day(item.startAt)).font(.caption2).foregroundStyle(.secondary)
                }
            }
            .frame(width: 84, alignment: .trailing)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.title)
                if let place = entry.place { PlaceLabel(model: model, ref: place) }
            }
            Spacer()
        }
    }
}
