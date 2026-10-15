import SwiftUI
import MeshKit
import FestyCore

/// The Mesh sheet: the node's status, then pairing (the scan list while no node is paired) and, once paired, the crew
/// setup of the node. A port of the MeshKit demo's Crew tab, cut down to what festy needs. The crew key section leads
/// to the QR pages and, on a conflict, to the choice of key; the settings page is the owner's (read-only for others).
struct MeshPairingView: View {
    let model: CrewModel
    let mesh: MeshRuntime
    @Environment(\.dismiss) private var dismiss
    // `-mockOpenMeshSettings` / `-mockOpenMeshQR` (DEBUG) land on those pages at once, for headless screenshots.
    #if DEBUG
    @State private var showSettings = MockMeshWorld.opensSettings
    @State private var qrMode: MeshKeyQRView.Mode? = MockMeshWorld.opensQR
    @State private var niToken: String?
    #else
    @State private var showSettings = false
    @State private var qrMode: MeshKeyQRView.Mode?
    #endif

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
                Section {
                    Button { showSettings = true } label: {
                        Label(model.isOwner ? "Mesh settings" : "Mesh settings (owner only)", systemImage: "gearshape")
                    }
                }
                #if DEBUG
                Section("Debug") {
                    Button("Measure NI token size") { niToken = NITokenSpike.text(NITokenSpike.run()) }
                    if let niToken { Text(niToken).font(.footnote) }
                }
                #endif
            }
            .navigationTitle("Mesh")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .navigationDestination(isPresented: $showSettings) { MeshSettingsView(model: model) }
            .navigationDestination(item: $qrMode) { mode in
                if let keys = model.meshKeys { MeshKeyQRView(keys: keys, mode: mode) }
            }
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

    /// The crew key: minted by the owner, read by members, shown or scanned as a QR (the offline way in). Nothing of
    /// the key itself is shown here.
    @ViewBuilder private var keySection: some View {
        if let keys = model.meshKeys, keys.keyConflict { MeshKeyConflictView(keys: keys) }
        Section {
            if let problem = model.meshKeys?.problem { MeshExplanationView(explanation: problem) }
            if model.meshKeys?.uploadPending == true {
                Label("Crew key saved on this phone. It uploads to the crew when you're back online.", systemImage: "icloud.and.arrow.up")
                    .font(.footnote)
            }
            if !mesh.hasCrewKey {
                Label("Waiting for the crew key…", systemImage: "key").foregroundStyle(.secondary)
            }
            if model.meshKeys != nil {
                // During a conflict the key saved here is not the crew's: showing it would hand friends the wrong one.
                if mesh.hasCrewKey, model.meshKeys?.keyConflict != true {
                    Button { qrMode = .show } label: { Label("Show QR", systemImage: "qrcode") }
                }
                Button { qrMode = .scan } label: { Label("Scan QR", systemImage: "qrcode.viewfinder") }
            }
        } header: {
            Text("Crew key")
        } footer: {
            if model.meshKeys?.keyConflict == true {
                Text("The key saved on this phone is not the crew's, so it can't be shown as a QR until the conflict is settled.")
            } else {
                Text("No signal? A friend in the crew can show the crew key as a QR code for you to scan.")
            }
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
