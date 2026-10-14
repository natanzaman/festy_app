import SwiftUI
import MeshKit
import FestyCore

/// The Mesh sheet's section for a key conflict: this phone's crew key is not the crew's (`groups/$gid/meshKey`).
/// `MeshKeyConflict` decides what is offered; `MeshKeyService` applies the choice. Only four hex digits of each key id
/// are ever shown.
struct MeshKeyConflictView: View {
    let keys: MeshKeyService
    @State private var confirmUse = false
    @State private var busy = false

    var body: some View {
        Section {
            MeshExplanationView(explanation: Explanation(
                title: "This phone has a different crew key",
                detail: "The crew's key online is not the one saved here, so your node is on a different channel from your crew's nodes: you are off the crew's mesh until this is settled.",
                advice: idsLine.map { [$0] } ?? []), kind: .warning)
            if keys.keptMine {
                Text("You kept this phone's key.").font(.footnote)
                Button("Choose again") { keys.reconsider() }
            } else {
                ForEach(options, id: \.self) { option in
                    switch option {
                    case .useCrewKey:
                        Button("Use the crew's key") { confirmUse = true }
                    case .keepMine:
                        Button("Keep mine") { keys.keepMine() }
                    }
                }
            }
            if MeshKeyConflict.ownerMustDeleteFirst(isOwner: keys.isOwner, cloudHasKey: keys.cloudHasKey) {
                Text("As the owner you can't make this phone's key the crew's while the crew has one: it has to be deleted in the Firebase console first, then this phone uploads its own.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text("Key conflict")
        }
        .disabled(busy)
        .confirmationDialog("Use the crew's key?", isPresented: $confirmUse, titleVisibility: .visible) {
            Button("Use the crew's key", role: .destructive) { run { await keys.useCrewKey() } }
        } message: {
            Text("This phone's key is replaced. Your node then needs setting up again for the crew.")
        }
    }

    private var options: [MeshKeyConflict.Option] {
        MeshKeyConflict.options(isOwner: keys.isOwner, cloudHasKey: keys.cloudHasKey)
    }

    private var idsLine: String? {
        keys.conflictIds.map { "This phone: key \($0.mine)… · Crew: key \($0.crew)…" }
    }

    private func run(_ work: @escaping @MainActor () async -> Void) {
        busy = true
        Task {
            await work()
            busy = false
        }
    }
}
