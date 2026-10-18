import SwiftUI
import MeshKit
import FestyCore

/// One line about the node: its name, the link, how old its own fix is, and which GPS feeds my location.
struct MeshStatusRow: View {
    let mesh: MeshRuntime

    var body: some View {
        TimelineView(.periodic(from: .now, by: 5)) { timeline in
            let nowMs = Int64(timeline.date.timeIntervalSince1970 * 1000)
            Label {
                VStack(alignment: .leading, spacing: 2) {
                    Text(mesh.pairedNodeName ?? "No node").font(.headline)
                    Text(detail(nowMs: nowMs)).font(.subheadline).foregroundStyle(.secondary)
                }
            } icon: {
                Image(systemName: symbol).foregroundStyle(mesh.link.isReady ? Color.green : Color.secondary)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func detail(nowMs: Int64) -> String {
        var parts = [mesh.link.summary]
        if mesh.link.isReady, let match = mesh.crewMatch { parts.append(match ? "crew channel" : "not set up for this crew") }
        if let age = mesh.myNodeFixAgeMs(nowMs: nowMs) { parts.append("fix " + MeshAge.text(ms: age)) }
        parts.append(MyLocationSourceText.line(node: mesh.myLocationSource == .node))
        // Rule 15: an old "my location" is labelled, never hidden.
        if let shown = mesh.myShownFix, shown.state == .lastSeen { parts.append("last seen " + MeshWording.lastSeenTime(atMs: shown.fix.fixTimeMs)) }
        parts.append("Chat: " + mesh.chatLevel.rawValue)
        return parts.joined(separator: " · ")
    }

    private var symbol: String {
        switch mesh.link {
        case .ready: "antenna.radiowaves.left.and.right"
        case .connecting, .reconnecting, .scanning: "antenna.radiowaves.left.and.right.slash"
        case .idle: "antenna.radiowaves.left.and.right.slash"
        case .error: "exclamationmark.triangle"
        }
    }
}

/// A `FailureExplainer` explanation as festy shows it: title, detail, then the advice as short lines.
struct MeshExplanationView: View {
    let explanation: Explanation
    var kind: MeshBanner.Kind = .error

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Label(explanation.title, systemImage: symbol).font(.subheadline.bold()).foregroundStyle(tint)
            Text(explanation.detail).font(.footnote)
            ForEach(explanation.advice, id: \.self) { Text("• " + $0).font(.footnote).foregroundStyle(.secondary) }
        }
        .accessibilityElement(children: .combine)
    }

    private var symbol: String {
        switch kind {
        case .info: "info.circle"
        case .warning: "exclamationmark.triangle"
        case .error: "xmark.octagon"
        }
    }

    private var tint: Color {
        switch kind {
        case .info: .secondary
        case .warning: .orange
        case .error: .red
        }
    }
}
