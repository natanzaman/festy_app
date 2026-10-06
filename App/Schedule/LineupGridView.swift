import SwiftUI
import FestyCore

/// The festival lineup as a grid: stages on one axis, time on the other. The default has stages down the left and time across
/// the top; the flip button swaps them. Overlapping sets sit on different stages, so they line up in time.
struct LineupGridView: View {
    let model: CrewModel
    let festival: Festival
    let open: (FestivalSet) -> Void

    @AppStorage("lineupFlipped") private var flipped = false
    @State private var dayStart: Int64?

    private let pointsPerHour: CGFloat = 130
    private let rowThickness: CGFloat = 62          // one row of sets across a lane
    private let flippedRowThickness: CGFloat = 116
    private let stageHeaderLength: CGFloat = 92     // stage labels column when stages run down the side
    private let flippedHeaderHeight: CGFloat = 44
    private let timeHeaderLength: CGFloat = 26
    private let flippedTimeHeaderWidth: CGFloat = 54

    var body: some View {
        let days = festival.lineupDays()
        let day = days.first { $0.start == dayStart } ?? currentDay(in: days)
        VStack(spacing: 0) {
            controls(days: days, selected: day)
            if let day {
                grid(LineupLayout(festival: festival, day: day))
            } else {
                ContentUnavailableView("No lineup yet", systemImage: "music.mic",
                                       description: Text("This festival has no set times. They are added in Festival Studio."))
            }
        }
    }

    private func currentDay(in days: [LineupDay]) -> LineupDay? {
        let now = model.nowMs
        return days.first { $0.contains(now) } ?? days.first { $0.start > now } ?? days.last
    }

    // MARK: Controls

    private func controls(days: [LineupDay], selected: LineupDay?) -> some View {
        VStack(spacing: 4) {
            HStack(spacing: 8) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(days) { day in
                            let on = day.id == selected?.id
                            Button { dayStart = day.start } label: {
                                Text(model.clock.day(day.start + 3_600_000)).font(.subheadline.weight(on ? .bold : .regular))
                                    .padding(.horizontal, 12).padding(.vertical, 6)
                                    .background(on ? Color.accentColor : Color.secondary.opacity(0.15), in: Capsule())
                                    .foregroundStyle(on ? Color.white : Color.primary)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(model.clock.longDay(day.start + 3_600_000))
                        }
                    }
                    .padding(.horizontal)
                }
                Button { flipped.toggle() } label: {
                    Image(systemName: "arrow.left.arrow.right.square").font(.title3)
                }
                .accessibilityLabel(flipped ? "Show stages down the side" : "Show stages across the top")
                .padding(.trailing)
            }
            if let note = model.clock.zoneNote {
                Text("Times are in \(note)").font(.caption2).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 6)
    }

    // MARK: Grid

    private struct Geometry {
        let layout: LineupLayout
        let flipped: Bool
        let pointsPerHour: CGFloat
        let rowThickness: CGFloat

        /// Along the time axis.
        func along(_ ms: Int64) -> CGFloat { CGFloat(Double(ms - layout.start) / 3_600_000) * pointsPerHour }
        /// Along the stage axis: the top (or left) edge of a row.
        func across(lane: Int, row: Int) -> CGFloat { CGFloat(layout.laneFirstRow[lane] + row) * rowThickness }
        var timeLength: CGFloat { CGFloat(layout.hours) * pointsPerHour }
        var stageLength: CGFloat { CGFloat(layout.totalRows) * rowThickness }
        var size: CGSize { flipped ? CGSize(width: stageLength, height: timeLength) : CGSize(width: timeLength, height: stageLength) }

        func frame(of block: LineupBlock) -> CGRect {
            let start = along(block.set.startAt), length = max(along(block.set.endAt) - start, 24)
            let across = across(lane: block.lane, row: block.row)
            let inset: CGFloat = 2
            return flipped
                ? CGRect(x: across + inset, y: start + inset, width: rowThickness - 2 * inset, height: length - 2 * inset)
                : CGRect(x: start + inset, y: across + inset, width: length - 2 * inset, height: rowThickness - 2 * inset)
        }
    }

    private func grid(_ layout: LineupLayout) -> some View {
        let g = Geometry(layout: layout, flipped: flipped, pointsPerHour: pointsPerHour,
                         rowThickness: flipped ? flippedRowThickness : rowThickness)
        let leftWidth = flipped ? flippedTimeHeaderWidth : stageHeaderLength
        let topHeight = flipped ? flippedHeaderHeight : timeHeaderLength
        let now = model.nowMs
        return GeometryReader { viewport in
            ScrollViewReader { proxy in
                ScrollView([.horizontal, .vertical]) {
                    ZStack(alignment: .topLeading) {
                        // The scroll anchors sit in layout (not offset) so `scrollTo` can find them.
                        Color.clear.frame(width: 1, height: 1).id("origin")
                        nowAnchor(g, now: now)
                        content(g, now: now).padding(.leading, leftWidth).padding(.top, topHeight)
                        // Headers are drawn last and held to the edge of the scroll view while the grid moves under them.
                        leftHeader(g).frame(width: leftWidth, height: g.size.height, alignment: .topLeading)
                            .padding(.top, topHeight)
                            .visualEffect { view, proxy in view.offset(x: max(0, -proxy.frame(in: .scrollView).minX)) }
                        topHeader(g).frame(width: g.size.width, height: topHeight, alignment: .topLeading)
                            .background(Color(.systemBackground))
                            .padding(.leading, leftWidth)
                            .visualEffect { view, proxy in view.offset(y: max(0, -proxy.frame(in: .scrollView).minY)) }
                        Rectangle().fill(Color(.systemBackground)).frame(width: leftWidth, height: topHeight)
                            .visualEffect { view, proxy in
                                let f = proxy.frame(in: .scrollView)
                                return view.offset(x: max(0, -f.minX), y: max(0, -f.minY))
                            }
                    }
                    // At least as big as the screen, so a short grid sits at the top instead of floating in the middle.
                    .frame(width: max(leftWidth + g.size.width, viewport.size.width),
                           height: max(topHeight + g.size.height, viewport.size.height), alignment: .topLeading)
                }
                .onAppear { scrollToNow(proxy, layout: layout, now: now) }
                .onChange(of: layout.day.id) { _, _ in scrollToNow(proxy, layout: layout, now: now) }
                .onChange(of: flipped) { _, _ in scrollToNow(proxy, layout: layout, now: now) }
            }
        }
        .id("\(layout.day.id)-\(flipped)")      // a fresh scroll position per day and orientation
    }

    private func nowAnchor(_ g: Geometry, now: Int64) -> some View {
        let at = g.along(now)
        return Group {
            if g.layout.day.contains(now), now >= g.layout.start, now <= g.layout.end {
                if g.flipped {
                    VStack(spacing: 0) { Color.clear.frame(width: 1, height: max(0, at - 60)); Color.clear.frame(width: 1, height: 1).id("now-anchor") }
                } else {
                    HStack(spacing: 0) { Color.clear.frame(width: max(0, at - 60), height: 1); Color.clear.frame(width: 1, height: 1).id("now-anchor") }
                }
            }
        }
        .allowsHitTesting(false)
    }

    private func scrollToNow(_ proxy: ScrollViewProxy, layout: LineupLayout, now: Int64) {
        DispatchQueue.main.async {
            if layout.day.contains(now), now >= layout.start, now <= layout.end {
                proxy.scrollTo("now-anchor", anchor: .topLeading)
            } else {
                proxy.scrollTo("origin", anchor: .topLeading)
            }
        }
    }

    /// Hour labels across the top, or stage names across the top when flipped.
    private func topHeader(_ g: Geometry) -> some View {
        ZStack(alignment: .topLeading) {
            if g.flipped {
                ForEach(Array(g.layout.stages.enumerated()), id: \.element.id) { lane, stage in
                    stageLabel(stage).frame(width: CGFloat(g.layout.laneRows[lane]) * g.rowThickness, height: flippedHeaderHeight)
                        .offset(x: g.across(lane: lane, row: 0))
                }
            } else {
                ForEach(hourMarks(g.layout), id: \.self) { ms in
                    Text(model.clock.hour(ms)).font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                        .padding(.leading, 4).offset(x: g.along(ms)).frame(height: timeHeaderLength, alignment: .center)
                }
            }
        }
        .frame(width: g.flipped ? g.size.width : g.size.width, alignment: .topLeading)
    }

    /// Stage names down the left, or hour labels down the left when flipped.
    private func leftHeader(_ g: Geometry) -> some View {
        ZStack(alignment: .topLeading) {
            if g.flipped {
                ForEach(hourMarks(g.layout), id: \.self) { ms in
                    Text(model.clock.hour(ms)).font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                        .padding(.top, 2).padding(.leading, 4).offset(y: g.along(ms))
                }
            } else {
                ForEach(Array(g.layout.stages.enumerated()), id: \.element.id) { lane, stage in
                    stageLabel(stage).frame(width: stageHeaderLength, height: CGFloat(g.layout.laneRows[lane]) * g.rowThickness)
                        .offset(y: g.across(lane: lane, row: 0))
                }
            }
        }
        .frame(height: g.size.height, alignment: .topLeading)
    }

    private func stageLabel(_ stage: FestivalPOI) -> some View {
        Text(stage.name).font(.caption.bold()).multilineTextAlignment(.center).lineLimit(2).minimumScaleFactor(0.8)
            .padding(.horizontal, 4)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background { ZStack { Color(.systemBackground); model.stageTint(stage.id).opacity(0.18) } }     // opaque: sets slide under it
            .overlay(Rectangle().stroke(Color.secondary.opacity(0.25), lineWidth: 0.5))
    }

    private func hourMarks(_ layout: LineupLayout) -> [Int64] {
        guard layout.end > layout.start else { return [] }
        return stride(from: layout.start, to: layout.end, by: 3_600_000).map { $0 }
    }

    private func content(_ g: Geometry, now: Int64) -> some View {
        ZStack(alignment: .topLeading) {
            // Hour lines and stage lane dividers.
            ForEach(hourMarks(g.layout), id: \.self) { ms in
                Rectangle().fill(Color.secondary.opacity(0.2))
                    .frame(width: g.flipped ? g.size.width : 0.5, height: g.flipped ? 0.5 : g.size.height)
                    .offset(x: g.flipped ? 0 : g.along(ms), y: g.flipped ? g.along(ms) : 0)
            }
            ForEach(Array(g.layout.stages.enumerated()), id: \.element.id) { lane, stage in
                Rectangle().fill(model.stageTint(stage.id).opacity(lane % 2 == 0 ? 0.05 : 0))
                    .frame(width: g.flipped ? CGFloat(g.layout.laneRows[lane]) * g.rowThickness : g.size.width,
                           height: g.flipped ? g.size.height : CGFloat(g.layout.laneRows[lane]) * g.rowThickness)
                    .offset(x: g.flipped ? g.across(lane: lane, row: 0) : 0, y: g.flipped ? 0 : g.across(lane: lane, row: 0))
            }
            ForEach(g.layout.blocks) { block in
                let frame = g.frame(of: block)
                LineupBlockView(
                    set: block.set, tint: model.stageTint(block.set.poiId),
                    tintHex: festival.pois[block.set.poiId]?.kind.tint, clock: model.clock,
                    added: model.isOnMySchedule(block.set), live: block.set.startAt <= now && now < block.set.endAt,
                    toggle: { Task { await model.toggleSet(block.set) } }
                )
                .frame(width: frame.width, height: frame.height)
                .contentShape(Rectangle())
                .onTapGesture { open(block.set) }
                .offset(x: frame.minX, y: frame.minY)
            }
            if now >= g.layout.start && now <= g.layout.end {
                let at = g.along(now)
                Rectangle().fill(Color.red)
                    .frame(width: g.flipped ? g.size.width : 2, height: g.flipped ? 2 : g.size.height)
                    .offset(x: g.flipped ? 0 : at - 1, y: g.flipped ? at - 1 : 0)
                    .allowsHitTesting(false)
            }
        }
        .frame(width: g.size.width, height: g.size.height, alignment: .topLeading)
    }
}

/// One set in the grid: the artist, the times and a + that becomes a check once it is on my schedule.
struct LineupBlockView: View {
    let set: FestivalSet
    let tint: Color
    let tintHex: String?
    let clock: FestivalClock
    let added: Bool
    let live: Bool
    let toggle: () -> Void

    var body: some View {
        ZStack(alignment: .topTrailing) {
            VStack(alignment: .leading, spacing: 1) {
                Text(set.artist).font(.caption.bold()).lineLimit(2).minimumScaleFactor(0.85)
                // The full range when it fits, else just the start.
                ViewThatFits(in: .horizontal) {
                    Text(clock.range(set.startAt, set.endAt)).lineLimit(1).fixedSize()
                    Text(clock.time(set.startAt)).lineLimit(1).fixedSize()
                }
                .font(.caption2).opacity(0.8)
            }
            .padding(.leading, 6).padding(.trailing, 22).padding(.vertical, 5)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            Button(action: toggle) {
                Image(systemName: added ? "checkmark.circle.fill" : "plus.circle.fill").font(.title3)
                    .symbolRenderingMode(.hierarchical)
                    .frame(width: 30, height: 30)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(added ? "Remove \(set.artist) from my schedule" : "Add \(set.artist) to my schedule")
        }
        .background(RoundedRectangle(cornerRadius: 8).fill(added ? tint : tint.opacity(0.2)))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(live ? Color.red : tint, lineWidth: live ? 2.5 : 1))
        .foregroundStyle(added ? readableForeground(onHex: tintHex) : Color.primary)
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .accessibilityElement(children: .contain)
    }
}
