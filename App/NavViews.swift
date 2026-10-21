import SwiftUI
import MapKit
import FestyCore

/// A wedge showing which way the phone is facing, drawn around your position on the map.
struct HeadingCone: View {
    /// Degrees clockwise from the top of the screen (the phone's heading minus the map's rotation).
    let angle: Double

    var body: some View {
        ConeShape()
            .fill(LinearGradient(colors: [.blue.opacity(0.55), .blue.opacity(0)], startPoint: .center, endPoint: .top))
            .frame(width: 90, height: 90)
            .rotationEffect(.degrees(angle))
            .allowsHitTesting(false)
    }

    private struct ConeShape: Shape {
        func path(in rect: CGRect) -> Path {
            var path = Path()
            let center = CGPoint(x: rect.midX, y: rect.midY)
            path.move(to: center)
            path.addArc(center: center, radius: rect.width / 2, startAngle: .degrees(-125), endAngle: .degrees(-55), clockwise: false)
            path.closeSubpath()
            return path
        }
    }
}

/// How far and which way to a friend or a pin, with an arrow that turns as you turn.
struct NavigationCard: View {
    let model: CrewModel
    let nav: CrewModel.NavState

    /// Ultra-wideband was seen to lock on from 30 to 50 m outdoors. GPS can be 20 m out, so offer it a little earlier.
    private static let preciseRangeMeters = 80.0

    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 14) {
                indicator
                VStack(alignment: .leading, spacing: 2) {
                    Text(nav.name).font(.headline).lineLimit(1)
                    Text(detail).font(.subheadline).foregroundStyle(.secondary)
                    if let via { Text(via).font(.caption2).foregroundStyle(.secondary) }
                    if let hint { Text(hint).font(.caption2).foregroundStyle(.secondary) }
                }
                Spacer()
                Button("Stop") { model.stopNavigation() }.buttonStyle(.bordered)
            }
            preciseRow
        }
        .padding(12)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
        .padding(.horizontal)
    }

    // MARK: Arrow and text

    @ViewBuilder private var indicator: some View {
        if nav.nearOldFix {
            Image(systemName: "mappin.circle.fill").font(.system(size: 40)).foregroundStyle(.secondary)
        } else if nav.arrived {
            Image(systemName: "checkmark.circle.fill").font(.system(size: 40)).foregroundStyle(.green)
        } else if let bearing = nav.bearing {
            Image(systemName: "location.north.fill")
                .font(.system(size: 34)).foregroundStyle(.blue)
                .opacity(nav.directionReliable ? 1 : 0.35)           // inside the GPS error margin the arrow is a guess
                .rotationEffect(.degrees(Navigation.arrowAngle(bearing: bearing, heading: model.myHeading)))
                .animation(.easeOut(duration: 0.2), value: model.myHeading)
                .frame(width: 44, height: 44)
        } else {
            ProgressView().frame(width: 44, height: 44)
        }
    }

    private var detail: String {
        if nav.nearOldFix, let age = nav.theirFreshnessAgeMs { return "They were here " + MeshAge.text(ms: age) }
        if nav.arrived { return "You're here" }
        guard let distance = nav.distance, let bearing = nav.bearing else {
            return nav.coordinate == nil ? "Waiting for their location…" : "Finding your location…"
        }
        var text = MKDistanceFormatter().string(fromDistance: distance) + " · " + Navigation.compassPoint(bearing)
        if let accuracy = nav.accuracy, accuracy >= 5 { text += " · ±" + MKDistanceFormatter().string(fromDistance: accuracy.rounded()) }
        return text
    }

    /// Their position came over LoRa (this phone's node, or a friend's phone relaying), not from their own phone.
    private var via: String? {
        guard nav.theirSource != .cloud, let age = nav.theirFixAgeMs else { return nil }
        return "via " + (nav.theirSource == .mesh ? "mesh" : "relay") + " · " + MeshAge.text(ms: age)
    }

    private var hint: String? {
        guard !nav.arrived, !nav.nearOldFix, nav.bearing != nil else { return nil }
        if !nav.directionReliable { return "Too close for GPS to tell direction. Walk toward them or use precise finding." }
        if model.myHeading == nil { return "No compass: the arrow points relative to north" }
        return nil
    }

    // MARK: Precise finding

    /// Ultra-wideband takes over for the last few steps, and needs their Festy to be open as well.
    @ViewBuilder private var preciseRow: some View {
        if let uid = nav.friendUid, PreciseFinder.isSupported, let distance = nav.distance {
            if distance > Self.preciseRangeMeters {
                Label("Precise finding works within about 50 m", systemImage: "dot.radiowaves.left.and.right")
                    .font(.caption).foregroundStyle(.secondary)
            } else if nav.friendIsOpen {
                Button { Task { await model.finder.start(target: uid) } } label: {
                    Label("Find precisely", systemImage: "dot.radiowaves.left.and.right").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
            } else {
                Label("Ask \(nav.name) to open Festy to find them precisely", systemImage: "dot.radiowaves.left.and.right")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        if let message = model.finder.message, model.finder.phase == .idle {
            Text(message).font(.caption).foregroundStyle(.secondary)
        }
    }
}

/// "Sam wants to find you": the target's chance to say yes or no before any measuring starts.
struct IncomingFindBanner: View {
    let model: CrewModel
    let from: String

    var body: some View {
        VStack(spacing: 8) {
            Label("\(model.profiles[from]?.displayName ?? "A friend") wants to find you", systemImage: "dot.radiowaves.left.and.right")
                .font(.headline)
            Text("Accepting lets them see how far away you are, to within a step or two, while Festy is open.")
                .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
            HStack {
                Button("Decline") { Task { await model.finder.decline() } }.buttonStyle(.bordered)
                Button("Accept") { Task { await model.finder.accept() } }.buttonStyle(.borderedProminent)
            }
        }
        .padding(14)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
        .padding(.horizontal)
    }
}

/// Full-screen precise finding: a big arrow and a distance to the step.
struct FindPreciselyView: View {
    let model: CrewModel

    var body: some View {
        let finder = model.finder
        VStack(spacing: 28) {
            Text(title(finder)).font(.title2.bold())
            Spacer()
            content(finder)
            Spacer()
            if let message = finder.message { Text(message).font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center) }
            Text("Hold your phone upright and point it ahead.").font(.footnote).foregroundStyle(.secondary)
            Button("Stop") { finder.stop() }.buttonStyle(.borderedProminent).tint(.red)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(.systemBackground))
    }

    /// "Getting closer…" or "Getting further…" over the arrow. The space is always reserved so nothing jumps when it appears.
    private func trendText(_ finder: PreciseFinder) -> some View {
        let trend = finder.signalLost ? nil : finder.trend
        return Text(trend == .closer ? "Getting closer…" : "Getting further…")
            .font(.title3.bold())
            .foregroundStyle(trend == .closer ? Color.green : Color.red)
            .opacity(trend == .closer || trend == .farther ? 1 : 0)
            .animation(.easeInOut(duration: 0.3), value: trend)
    }

    /// For phones whose direction comes from the camera: the three things it needs, and which one it is waiting for now.
    @ViewBuilder private func calibrationGuide(_ finder: PreciseFinder) -> some View {
        if PreciseFinder.needsCamera, !finder.isConverged {
            let waiting = finder.convergenceReasons
            VStack(spacing: 8) {
                Text("Calibrating direction").font(.footnote.bold())
                HStack(spacing: 10) {
                    step("Move around", active: waiting.contains("movement"))
                    step("Sweep left–right", active: waiting.contains("horizontalSweep"))
                    step("Tilt up–down", active: waiting.contains("verticalSweep"))
                }
                Text("Point your phone toward them and do each slowly. It usually takes 10 to 30 seconds.")
                    .font(.caption2).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
        }
    }

    private func step(_ title: String, active: Bool) -> some View {
        Text(title).font(.caption2)
            .padding(.horizontal, 8).padding(.vertical, 4)
            .background(active ? Color.orange.opacity(0.25) : Color.secondary.opacity(0.12), in: Capsule())
            .foregroundStyle(active ? Color.orange : Color.secondary)
    }

    /// The ultra-wideband arrow when there is one; otherwise, a dimmed GPS-and-compass arrow, labelled as approximate.
    @ViewBuilder private func arrowView(_ finder: PreciseFinder, distance: Float, date: Date) -> some View {
        if let arrow = finder.arrow(at: date) {
            // Fresh readings draw it solid; as they get older it fades toward a faint arrow that is still kept, never removed.
            let fade = min(1, max(0, (arrow.age - 0.4) / 3.6))
            VStack(spacing: 8) {
                Image(systemName: "location.north.fill")
                    .font(.system(size: 140))
                    .foregroundStyle(distance < 1.5 ? Color.green : Color.blue)
                    .opacity(1 - 0.65 * fade)
                    .rotationEffect(.degrees(arrow.angle))
                    .animation(.easeOut(duration: 0.15), value: arrow.angle)
                if arrow.age > 3 {
                    Text("Last known direction · \(Int(arrow.age)) s ago").font(.caption).foregroundStyle(.secondary)
                } else if distance < 2 {
                    Text("Very close: the arrow wobbles at this range.").font(.caption).foregroundStyle(.secondary)
                }
            }
        } else if case .ranging(let uid) = finder.phase, let gps = model.navState(for: .friend(uid)),
                  let bearing = gps.bearing, gps.directionReliable {
            VStack(spacing: 8) {
                Image(systemName: "location.north.fill")
                    .font(.system(size: 110)).foregroundStyle(.blue.opacity(0.35))
                    .rotationEffect(.degrees(Navigation.arrowAngle(bearing: bearing, heading: model.myHeading)))
                Text("Approximate, from GPS").font(.caption).foregroundStyle(.secondary)
            }
        } else {
            VStack(spacing: 10) {
                Image(systemName: "dot.radiowaves.left.and.right").font(.system(size: 80)).foregroundStyle(.secondary)
                Text("Hold your phone upright, facing them, and sweep it slowly left and right")
                    .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
        }
    }

    private func name(_ finder: PreciseFinder) -> String {
        switch finder.phase {
        case .asking(let uid), .incoming(let uid), .ranging(let uid): model.profiles[uid]?.displayName ?? "your friend"
        case .idle: ""
        }
    }

    private func title(_ finder: PreciseFinder) -> String {
        if case .asking = finder.phase { return "Asking \(name(finder))…" }
        return "Finding \(name(finder))"
    }

    @ViewBuilder private func content(_ finder: PreciseFinder) -> some View {
        if case .asking = finder.phase {
            VStack(spacing: 16) {
                ProgressView().scaleEffect(1.6)
                Text("Waiting for them to accept").foregroundStyle(.secondary)
            }
        } else if let distance = finder.distance {
            // Re-evaluated several times a second so a held arrow fades and then goes, without waiting for a new reading.
            TimelineView(.periodic(from: .now, by: 0.2)) { timeline in
                let _ = finder.updates
                VStack(spacing: 20) {
                    trendText(finder)
                    arrowView(finder, distance: distance, date: timeline.date)
                    calibrationGuide(finder)
                    Text(distance < 1 ? "Right here" : String(format: "%.1f m", distance))
                        .font(.system(size: 56, weight: .bold, design: .rounded))
                        .opacity(finder.signalLost ? 0.35 : 1)
                    if finder.signalLost {
                        Text("Lost the signal. Move closer and keep Festy open on both phones.")
                            .font(.footnote).foregroundStyle(.orange).multilineTextAlignment(.center)
                    } else if let hint = finder.hint(at: timeline.date) {
                        Text(hint).font(.footnote).foregroundStyle(.orange).multilineTextAlignment(.center)
                    }
                }
            }
        } else {
            VStack(spacing: 16) {
                ProgressView().scaleEffect(1.6)
                Text("Connecting…").foregroundStyle(.secondary)
                Text("Keep both phones close, screens on, and Bluetooth on.").font(.footnote).foregroundStyle(.secondary)
                Text("signal updates: \(finder.updates)" + (finder.lastEvent.isEmpty ? "" : " · " + finder.lastEvent))
                    .font(.caption2.monospaced()).foregroundStyle(.tertiary).multilineTextAlignment(.center)
            }
        }
    }
}

/// A soft green or red wash that slowly breathes while you are getting closer or further. Nothing shows when the
/// distance is steady. With Reduce Motion on, it holds still instead of pulsing.
struct TrendTint: View {
    let trend: DistanceTrend.Direction?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 20, paused: trend == nil || trend == .steady)) { timeline in
            // A slow wave, about one breath every 2.5 seconds, between a whisper and a gentle tint.
            let phase = 0.5 + 0.5 * sin(timeline.date.timeIntervalSinceReferenceDate * 2 * .pi / 2.5)
            Color(color)
                .opacity(visible ? (reduceMotion ? 0.10 : 0.03 + 0.15 * phase) : 0)
                .animation(.easeInOut(duration: 0.5), value: visible)
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
    }

    private var visible: Bool { trend == .closer || trend == .farther }
    private var color: UIColor { trend == .closer ? .systemGreen : .systemRed }
}
