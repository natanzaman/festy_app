import SwiftUI
import MeshKit
import FestyCore

/// The Mesh sheet: the node's status, then pairing (the scan list while no node is paired) and, once paired, the crew
/// setup of the node. A port of the MeshKit demo's Crew tab, cut down to what festy needs.
struct MeshPairingView: View {
    let model: CrewModel
    let mesh: MeshRuntime
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section { MeshStatusRow(mesh: mesh) }
                keySection
                if !mesh.banners.isEmpty {
                    Section {
                        ForEach(mesh.banners) { banner in
                            MeshExplanationView(explanation: banner.explanation, kind: banner.kind)
                            if banner.id == "node.notConfigured", mesh.link.isReady {
                                Button("Reconnect") { Task { await mesh.reconnect() } }.disabled(mesh.setup.isBusy)
                            }
                        }
                    }
                }
                if showsScanList {
                    ScanListSection(mesh: mesh, failure: pairingFailure)
                } else {
                    PairedNodeSection(mesh: mesh)
                    NodeSetupView(mesh: mesh)
                }
            }
            .navigationTitle("Mesh")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }

    /// No node is paired, or a first pairing just failed (the saved node, if any, keeps its card and Unpair).
    private var showsScanList: Bool {
        switch mesh.link {
        case .idle, .scanning: true
        case .error: !mesh.isPaired && mesh.context == nil
        case .connecting, .ready, .reconnecting: false
        }
    }

    private var pairingFailure: Explanation? {
        if case .error(let explanation) = mesh.link { return explanation }
        return nil
    }

    /// The crew key: minted by the owner, read by members. Nothing of the key itself is ever shown.
    @ViewBuilder private var keySection: some View {
        if let keys = model.meshKeys, keys.keyConflict || keys.problem != nil {
            Section {
                if keys.keyConflict {
                    MeshExplanationView(explanation: Explanation(
                        title: "This phone has a different crew key",
                        detail: "The crew's key online is not the one saved here, so your node and your crew's nodes are on different channels.",
                        advice: ["Choosing which key to keep comes in a later version; for now ask the crew owner"]), kind: .warning)
                }
                if let problem = keys.problem { MeshExplanationView(explanation: problem) }
            }
        } else if !mesh.hasCrewKey {
            Section { Label("Waiting for the crew key…", systemImage: "key").foregroundStyle(.secondary) }
        }
    }
}

private struct ScanListSection: View {
    let mesh: MeshRuntime
    let failure: Explanation?
    @State private var selected: String?
    @State private var pairing = false

    var body: some View {
        Section {
            if let failure {
                MeshExplanationView(explanation: failure)
                Button("Forget this attempt") { Task { await mesh.unpair() } }
            }
            if let problem = mesh.bluetoothProblem {
                MeshExplanationView(explanation: problem)
            } else if mesh.link == .scanning, mesh.scanList.isEmpty {
                HStack { ProgressView(); Text("Looking for nodes nearby").padding(.leading, 8) }
            }
            ForEach(mesh.scanList) { listing in
                Button { selected = listing.id } label: {
                    HStack {
                        Text(listing.name).foregroundStyle(.primary)
                        Spacer()
                        SignalBars(bars: listing.signalBars)
                        Image(systemName: selected == listing.id ? "checkmark.circle.fill" : "circle").accessibilityHidden(true)
                    }
                }
                .accessibilityAddTraits(selected == listing.id ? .isSelected : [])
            }
            Button {
                guard let listing = mesh.scanList.first(where: { $0.id == selected }) else { return }
                pairing = true
                Task {
                    await mesh.pair(id: listing.id, name: listing.name)
                    pairing = false
                }
            } label: {
                Label("Pair", systemImage: "link")
            }
            .disabled(selected == nil || pairing || !mesh.scanList.contains { $0.id == selected })
        } header: {
            Text("Node")
        } footer: {
            Text("iOS will ask for the node's six-digit Bluetooth PIN; a factory node uses 123456.")
        }
        .onAppear { mesh.startScan() }
        .onDisappear { mesh.stopScan() }
    }
}

private struct PairedNodeSection: View {
    let mesh: MeshRuntime
    @State private var confirmUnpair = false

    var body: some View {
        Section("Node") {
            if let problem = mesh.bluetoothProblem {
                MeshExplanationView(explanation: problem)
            } else if case .error(let explanation) = mesh.link {
                MeshExplanationView(explanation: explanation)
            } else if case .reconnecting = mesh.link {
                HStack(spacing: 10) { ProgressView(); Text("Lost the node, reconnecting…") }
            }
            if mesh.nodeNeedsSetup { Label("This node is not set up for your crew", systemImage: "exclamationmark.circle").font(.subheadline) }
            Button("Unpair", role: .destructive) { confirmUnpair = true }
                .disabled(mesh.setup.isBusy)
                .confirmationDialog("Unpair this node?", isPresented: $confirmUnpair, titleVisibility: .visible) {
                    Button("Unpair", role: .destructive) { Task { await mesh.unpair() } }
                } message: {
                    Text("The crew key stays on this phone. You can pair this or another node again.")
                }
        }
    }
}

/// 0 to 4 bars; 0 means the strength is unknown.
private struct SignalBars: View {
    let bars: Int

    var body: some View {
        HStack(alignment: .bottom, spacing: 2) {
            ForEach(1...4, id: \.self) { i in
                RoundedRectangle(cornerRadius: 1)
                    .fill(i <= bars ? Color.primary : Color.secondary.opacity(0.3))
                    .frame(width: 4, height: CGFloat(4 + i * 3))
            }
        }
        .accessibilityElement()
        .accessibilityLabel(bars > 0 ? "Signal \(bars) of 4" : "Signal unknown")
    }
}
