import SwiftUI
import FestyCore

/// A day on a calendar grid, Google Calendar style: hours run down the side, one column per person, and each block shows the artist,
/// the stage and the times. Overlapping blocks in a column sit side by side. With one column it is "my schedule" or one person's.
struct DayColumnsView: View {
    let model: CrewModel
    let columns: [ScheduleColumn]
    /// Shown over an empty grid.
    var emptyHint: String?
    let open: (ScheduleBlock) -> Void

    @State private var dayStart: Int64?

    private let pointsPerHour: CGFloat = 92
    private let gutterWidth: CGFloat = 50
    private let headerHeight: CGFloat = 34
    private let crewColumnWidth: CGFloat = 138
    private let minBlockHeight: CGFloat = 34

    var body: some View {
        let blocksByColumn = Dictionary(uniqueKeysWithValues: columns.map { ($0.id, model.scheduleBlocks(for: $0)) })
        let festival = model.festivals.active?.festival
        let days = ScheduleDays.days(starts: blocksByColumn.values.flatMap { $0 }.map(\.plan.start), festival: festival,
                                     now: model.nowMs, calendar: model.clock.calendar)
        let day = days.first { $0.start == dayStart } ?? ScheduleDays.initial(days, now: model.nowMs)
        VStack(spacing: 0) {
            VStack(spacing: 2) {
                DayChips(days: days.map { .init(id: $0.start, label: model.clock.day($0.start + 3_600_000), spoken: model.clock.longDay($0.start + 3_600_000)) },
                         selected: day?.start) { dayStart = $0 }
                if let note = model.clock.zoneNote { Text("Times are in \(note)").font(.caption2).foregroundStyle(.secondary) }
            }
            .padding(.vertical, 6)
            if let day { grid(day, blocksByColumn: blocksByColumn, festival: festival) }
        }
    }

    // MARK: Grid

    private struct Placed: Identifiable {
        let block: ScheduleBlock
        let column: Int
        let slot: DayBlockSlot
        var id: String { block.id }
    }

    private func grid(_ day: LineupDay, blocksByColumn: [String: [ScheduleBlock]], festival: Festival?) -> some View {
        // Only blocks that start on this festival day belong to it.
        let todays = blocksByColumn.mapValues { $0.filter { day.contains($0.plan.start) } }
        let window = ScheduleDays.window(for: day, blocks: todays.values.flatMap { $0 }.map { (start: $0.plan.start, end: $0.plan.end) }, festival: festival)
        var placed: [Placed] = []
        for (index, column) in columns.enumerated() {
            let blocks = todays[column.id] ?? []
            let slots = DayLayout.place(blocks.map { (start: $0.plan.start, end: $0.plan.end) }, windowStart: window.start)
            for (block, slot) in zip(blocks, slots) { placed.append(Placed(block: block, column: index, slot: slot)) }
        }
        let now = model.nowMs
        let hours = Double(window.end - window.start) / 3_600_000
        let empty = todays.values.allSatisfy(\.isEmpty)

        return GeometryReader { viewport in
            let columnWidth = columns.count == 1 ? max(viewport.size.width - gutterWidth, 200) : crewColumnWidth
            let size = CGSize(width: columnWidth * CGFloat(columns.count), height: CGFloat(hours) * pointsPerHour)
            let first = placed.map(\.block.plan.start).min()
            let nowInside = day.contains(now) && now >= window.start && now <= window.end
            let anchorY: CGFloat? = nowInside ? CGFloat(Double(now - window.start) / 3_600_000) * pointsPerHour - 60
                : first.map { CGFloat(Double($0 - window.start) / 3_600_000) * pointsPerHour - 20 }
            StickyScrollGrid(
                contentSize: size, leftWidth: gutterWidth, topHeight: headerHeight,
                anchor: anchorY.map { CGPoint(x: 0, y: max(0, $0)) }, resetKey: "\(day.start)-\(columns.map(\.id))",
                content: { content(size: size, columnWidth: columnWidth, window: window, placed: placed, now: now, nowInside: nowInside) },
                left: { hourGutter(window: window) },
                top: { columnHeaders(columnWidth: columnWidth) }
            )
            .overlay {
                if empty, let emptyHint {
                    Text(emptyHint).font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
                        .padding().background(.thinMaterial, in: RoundedRectangle(cornerRadius: 12)).padding(40).allowsHitTesting(false)
                }
            }
        }
    }

    private func along(_ ms: Int64, from start: Int64) -> CGFloat { CGFloat(Double(ms - start) / 3_600_000) * pointsPerHour }

    private func hourMarks(_ window: (start: Int64, end: Int64)) -> [Int64] {
        stride(from: window.start, to: window.end, by: 3_600_000).map { $0 }
    }

    private func hourGutter(window: (start: Int64, end: Int64)) -> some View {
        ZStack(alignment: .topLeading) {
            ForEach(hourMarks(window), id: \.self) { ms in
                Text(model.clock.hour(ms)).font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                    .padding(.leading, 4).offset(y: max(0, along(ms, from: window.start) - 6))
            }
        }
    }

    private func columnHeaders(columnWidth: CGFloat) -> some View {
        HStack(spacing: 0) {
            ForEach(columns) { column in
                HStack(spacing: 5) {
                    Circle().fill(Color(hex: column.colorHex)).frame(width: 10, height: 10)
                    Text(column.title).font(.caption.bold()).lineLimit(1)
                }
                .frame(width: columnWidth, height: headerHeight)
                .overlay(alignment: .trailing) { Rectangle().fill(Color.secondary.opacity(0.25)).frame(width: 0.5) }
            }
        }
    }

    private func content(size: CGSize, columnWidth: CGFloat, window: (start: Int64, end: Int64), placed: [Placed], now: Int64, nowInside: Bool) -> some View {
        ZStack(alignment: .topLeading) {
            ForEach(hourMarks(window), id: \.self) { ms in
                Rectangle().fill(Color.secondary.opacity(0.2)).frame(width: size.width, height: 0.5).offset(y: along(ms, from: window.start))
            }
            ForEach(columns.indices, id: \.self) { i in
                Rectangle().fill(Color(hex: columns[i].colorHex).opacity(0.05)).frame(width: columnWidth, height: size.height).offset(x: CGFloat(i) * columnWidth)
                Rectangle().fill(Color.secondary.opacity(0.25)).frame(width: 0.5, height: size.height).offset(x: CGFloat(i + 1) * columnWidth)
            }
            ForEach(placed) { item in
                let laneWidth = (columnWidth - 6) / CGFloat(item.slot.lanes)
                let height = max(CGFloat(item.slot.length) * pointsPerHour - 2, minBlockHeight)
                let column = columns[item.column]
                ScheduleBlockView(
                    title: item.block.plan.title, place: model.placeName(for: item.block),
                    time: model.clock.range(item.block.plan.start, item.block.plan.hasEnd ? item.block.plan.end : nil),
                    colorHex: column.colorHex, isSet: item.block.plan.set != nil,
                    live: item.block.plan.start <= now && now < item.block.plan.end && item.block.plan.set != nil
                )
                .frame(width: laneWidth - 2, height: height)
                .contentShape(Rectangle())
                .onTapGesture { open(item.block) }
                .offset(x: CGFloat(item.column) * columnWidth + 3 + CGFloat(item.slot.lane) * laneWidth, y: CGFloat(item.slot.top) * pointsPerHour + 1)
            }
            if nowInside {
                Rectangle().fill(Color.red).frame(width: size.width, height: 2).offset(y: along(now, from: window.start) - 1).allowsHitTesting(false)
            }
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
    }
}

/// One block: the artist (or plan title), the stage, and the times, in the person's colour.
struct ScheduleBlockView: View {
    let title: String
    let place: String?
    let time: String
    let colorHex: String
    /// Lineup sets are solid; plans typed by hand are a lighter wash with a colour edge.
    let isSet: Bool
    let live: Bool

    var body: some View {
        let colour = Color(hex: colorHex)
        VStack(alignment: .leading, spacing: 1) {
            Text(title).font(.caption.bold()).lineLimit(2).minimumScaleFactor(0.85)
            if let place { Text(place).font(.caption2).lineLimit(1).opacity(0.85) }
            Text(time).font(.caption2.monospacedDigit()).lineLimit(1).minimumScaleFactor(0.8).opacity(0.8)
        }
        .padding(.horizontal, 6).padding(.vertical, 4)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: 7).fill(isSet ? colour : colour.opacity(0.25)))
        .overlay(alignment: .leading) { if !isSet { Rectangle().fill(colour).frame(width: 4) } }
        .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(live ? Color.red : Color.clear, lineWidth: 2.5))
        .foregroundStyle(isSet ? readableForeground(onHex: colorHex) : Color.primary)
        .clipShape(RoundedRectangle(cornerRadius: 7))
        .accessibilityElement(children: .combine)
    }
}
