import SwiftUI
import MeshKit

/// "Set up this node": the Bluetooth PIN, then Check (reads only), then Apply what differs. Only setting ids are
/// shown, never values; the PIN shows only on request, for ten seconds.
struct NodeSetupView: View {
    let mesh: MeshRuntime
    @Environment(\.scenePhase) private var scenePhase
    @State private var pinInput = ""
    @State private var pinProblem: Explanation?
    @State private var shownPIN: String?
    @State private var hideTask: Task<Void, Never>?
    /// The ids the Apply dialog is open for (nil: closed).
    @State private var applyIds: [String]?

    var body: some View {
        Section {
            if !mesh.hasCrewKey {
                Text("The crew key has not arrived yet.").foregroundStyle(.secondary)
            } else if !mesh.link.isReady && !mesh.setup.isBusy {
                Text("Connect to the node first. This needs a working link.").foregroundStyle(.secondary)
            } else {
                if let match = mesh.crewMatch, mesh.setup == .idle || mesh.setup == .needsApply([]) {
                    Label(match ? "This node is set up for your crew" : "This node is not set up for your crew",
                          systemImage: match ? "checkmark.circle" : "exclamationmark.circle").font(.subheadline)
                }
                // What differs reads with the status and the "not set up for your crew" banner above, not under the PIN.
                differences
                pinRows
                setupRows
            }
        } header: {
            Text("Set up this node")
        } footer: {
            Text("Setup changes only the crew's radio settings on the node. Values are never shown, only which settings differ.")
        }
        .confirmationDialog("Apply \(applyIds?.count ?? 0) setting\(applyIds?.count == 1 ? "" : "s") to the node?",
                            isPresented: Binding(get: { applyIds != nil }, set: { if !$0 { applyIds = nil } }),
                            titleVisibility: .visible, presenting: applyIds) { ids in
            Button("Apply and restart the node") { Task { await mesh.applyNode(confirmed: ids) } }
        } message: { _ in
            Text("The node saves the change and restarts, which takes about a minute. Keep the phone close.")
        }
        .onChange(of: scenePhase) { _, phase in if phase != .active { hidePIN() } }
        .onChange(of: mesh.setup) { _, state in
            // A link drop or a new check must not leave a dialog for ids that are gone.
            if let open = applyIds, case .needsApply(let now) = state, now == open {} else { applyIds = nil }
        }
        .onDisappear { hidePIN() }
    }

    // MARK: PIN

    @ViewBuilder private var pinRows: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Node Bluetooth PIN").font(.subheadline.bold())
            SecureField("Six-digit PIN", text: $pinInput)
                .keyboardType(.numberPad)
                .onChange(of: pinInput) { _, value in
                    let digits = String(value.filter(\.isNumber).prefix(6))
                    if digits != value { pinInput = digits }
                }
            HStack {
                Button("Save PIN") {
                    let digits = pinInput
                    Task {
                        pinProblem = await mesh.savePIN(digits: digits)
                        if pinProblem == nil { pinInput = "" }
                    }
                }
                .disabled(pinInput.count != 6)
                Button("Generate") {
                    Task {
                        pinProblem = await mesh.generatePIN()
                        pinInput = ""
                    }
                }
            }
            .buttonStyle(.bordered)
            if let pinProblem { MeshExplanationView(explanation: pinProblem) }
            if mesh.pinSaved {
                Label("A PIN is saved on this phone", systemImage: "checkmark.seal").font(.footnote)
                if let shownPIN {
                    Text(shownPIN).font(.title3.monospaced()).privacySensitive()
                        .accessibilityLabel("PIN \(shownPIN.map(String.init).joined(separator: " "))")
                    Button("Hide PIN") { hidePIN() }.buttonStyle(.bordered)
                } else {
                    Button("Show PIN") { revealPIN() }.buttonStyle(.bordered)
                }
            } else {
                Text("Save or generate a PIN before checking the node. The node is set to this PIN when you apply.").font(.footnote)
            }
        }
    }

    private func revealPIN() {
        hideTask?.cancel()
        hideTask = Task {
            let pin = await mesh.revealPIN()
            guard !Task.isCancelled else { return }
            shownPIN = pin
            try? await Task.sleep(nanoseconds: 10_000_000_000)
            if !Task.isCancelled { hidePIN() }
        }
    }

    private func hidePIN() {
        hideTask?.cancel()
        hideTask = nil
        shownPIN = nil
    }

    // MARK: Check and apply

    @ViewBuilder private var differences: some View {
        if case .needsApply(let ids) = mesh.setup, !ids.isEmpty {
            Text("\(ids.count) setting\(ids.count == 1 ? "" : "s") differ:").font(.subheadline.bold())
            ForEach(ids, id: \.self) { Text($0).font(.callout.monospaced()) }
            Text("Values are not shown here. Apply writes the crew's values to these settings only.").font(.footnote)
        }
    }

    @ViewBuilder private var setupRows: some View {
        switch mesh.setup {
        case .idle:
            checkButton
        case .checking:
            progress("Checking the node. Nothing is changed yet.")
        case .needsApply(let ids):
            if ids.isEmpty {
                Label("The node already matches the crew setup.", systemImage: "checkmark.circle")
                checkButton
            } else {
                // The list itself is `differences`, at the top of the section.
                Button("Apply\u{2026}") { applyIds = ids }.buttonStyle(.borderedProminent)
                Button("Cancel") { mesh.resetSetup() }
            }
        case .applying(let restarting):
            progress(restarting ? (mesh.setupNote ?? "Node restarting, about a minute.") : "Saving to the node. Keep the phone close.")
        case .done:
            Label("Done. The node is set up for your crew.", systemImage: "checkmark.circle.fill")
            if let note = mesh.setupNote { Text(note).font(.footnote) }
            Button("Check again") { mesh.resetSetup() }
        case .failed(let explanation):
            MeshExplanationView(explanation: explanation)
            Button("Try again") { mesh.resetSetup() }
        }
    }

    private var checkButton: some View {
        VStack(alignment: .leading, spacing: 4) {
            Button { Task { await mesh.checkNode() } } label: { Label("Check node", systemImage: "checklist") }
                .buttonStyle(.bordered)
                .disabled(!mesh.pinSaved || mesh.setup.isBusy)
            if !mesh.pinSaved { Text("Save the node's Bluetooth PIN first.").font(.footnote).foregroundStyle(.secondary) }
        }
    }

    private func progress(_ text: String) -> some View {
        HStack(alignment: .top) { ProgressView(); Text(text).padding(.leading, 8) }.accessibilityElement(children: .combine)
    }
}
