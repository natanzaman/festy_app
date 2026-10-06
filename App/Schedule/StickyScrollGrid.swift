import SwiftUI

/// A scroll view that moves both ways with a header row held to the top and a header column held to the left, like a spreadsheet.
/// `content` is drawn at `contentSize`; the headers are laid out in content space and pinned with `visualEffect`, so no scroll offset is tracked.
struct StickyScrollGrid<Content: View, Left: View, Top: View>: View {
    let contentSize: CGSize
    let leftWidth: CGFloat
    let topHeight: CGFloat
    /// Where to scroll to when the grid appears or `resetKey` changes, in content space (the top left of the content is 0, 0). Nil: the start.
    let anchor: CGPoint?
    let resetKey: AnyHashable
    @ViewBuilder let content: () -> Content
    @ViewBuilder let left: () -> Left
    @ViewBuilder let top: () -> Top

    var body: some View {
        GeometryReader { viewport in
            ScrollViewReader { proxy in
                ScrollView([.horizontal, .vertical]) {
                    ZStack(alignment: .topLeading) {
                        // `scrollTo` goes by layout position (an `offset` wouldn't count), so the anchor is placed with padding.
                        Color.clear.frame(width: 1, height: 1).id("origin")
                        Color.clear.frame(width: 1, height: 1).padding(.leading, anchor?.x ?? 0).padding(.top, anchor?.y ?? 0).id("anchor")
                            .allowsHitTesting(false)
                        content().padding(.leading, leftWidth).padding(.top, topHeight)
                        // Headers are drawn last and held to the edge of the scroll view while the content moves under them.
                        left().frame(width: leftWidth, height: contentSize.height, alignment: .topLeading)
                            .background(Color(.systemBackground))
                            .padding(.top, topHeight)
                            .visualEffect { view, proxy in view.offset(x: max(0, -proxy.frame(in: .scrollView).minX)) }
                        top().frame(width: contentSize.width, height: topHeight, alignment: .topLeading)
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
                    .frame(width: max(leftWidth + contentSize.width, viewport.size.width),
                           height: max(topHeight + contentSize.height, viewport.size.height), alignment: .topLeading)
                }
                .onAppear { scroll(proxy) }
                .onChange(of: resetKey) { _, _ in scroll(proxy) }
            }
        }
        .id(resetKey)       // a fresh scroll position per key
    }

    private func scroll(_ proxy: ScrollViewProxy) {
        DispatchQueue.main.async { proxy.scrollTo(anchor == nil ? "origin" : "anchor", anchor: .topLeading) }
    }
}

/// The row of day buttons above a schedule grid.
struct DayChips: View {
    let days: [LineupDayItem]
    let selected: Int64?
    let pick: (Int64) -> Void

    struct LineupDayItem: Identifiable { let id: Int64; let label: String; let spoken: String }

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(days) { day in
                    let on = day.id == selected
                    Button { pick(day.id) } label: {
                        Text(day.label).font(.subheadline.weight(on ? .bold : .regular))
                            .padding(.horizontal, 12).padding(.vertical, 6)
                            .background(on ? Color.accentColor : Color.secondary.opacity(0.15), in: Capsule())
                            .foregroundStyle(on ? Color.white : Color.primary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(day.spoken)
                }
            }
            .padding(.horizontal)
        }
    }
}
