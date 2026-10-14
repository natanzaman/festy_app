import SwiftUI
import FestyCore

/// The crew's mesh settings (`groups/$gid/meshConfig`): the owner edits them, everyone else sees them read-only.
/// Save writes the whole document; the resolver runs again from the stream's echo.
struct MeshSettingsView: View {
    let model: CrewModel
    @State private var edit: MeshConfigEdit
    @State private var saving = false
    @State private var failure: String?
    @State private var notice: String?

    init(model: CrewModel) {
        self.model = model
        _edit = State(initialValue: MeshConfigEdit(model.meshConfig))
    }

    var body: some View {
        Form {
            if !model.isOwner {
                Section { Label("Only the crew owner can change this.", systemImage: "lock").foregroundStyle(.secondary) }
            }
            Section {
                Toggle("Mesh", isOn: $edit.enabled)
                Toggle("Relay positions", isOn: $edit.relay)
            } footer: {
                Text("Relay: a phone with signal uploads the positions its node hears, so friends out of radio range see them too. Turning the mesh off stops it for the whole crew; only you, the owner, keep the Mesh button to turn it back on.")
            }
            Section {
                Picker("Chat", selection: $edit.chat) {
                    Text("Off").tag(ChatLevel.off)
                    Text("Quick messages").tag(ChatLevel.quick)
                    Text("Full").tag(ChatLevel.full)
                }
            } footer: {
                Text("Quick messages: the premade messages below and automatic status updates (going, here). Full is the same as Quick for now.")
            }
            Section {
                ForEach(edit.catalogue.all, id: \.code) { entry in
                    let checked = edit.isChecked(entry.code)
                    Button { edit.toggle(entry.code) } label: {
                        HStack {
                            Text(entry.text).foregroundStyle(.primary)
                            Spacer()
                            Image(systemName: "checkmark").foregroundStyle(Color.accentColor).opacity(checked ? 1 : 0).accessibilityHidden(true)
                        }
                    }
                    .tint(.primary)
                    .accessibilityAddTraits(checked ? .isSelected : [])
                }
            } header: {
                Text("Premade messages")
            } footer: {
                if !edit.canSave { Text("Keep at least one message on.") }
            }
            if let failure {
                Section { Label(failure, systemImage: "xmark.octagon").font(.footnote).foregroundStyle(.red) }
            } else if let notice {
                Section { Label(notice, systemImage: "clock").font(.footnote).foregroundStyle(.secondary) }
            }
        }
        .disabled(saving || !model.isOwner)
        .navigationTitle("Mesh settings")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if model.isOwner {
                ToolbarItem(placement: .confirmationAction) {
                    if saving {
                        ProgressView()
                    } else {
                        Button("Save", action: save).disabled(!edit.canSave || !edit.isChanged(from: model.meshConfig))
                    }
                }
            }
        }
        // Another device's save (or the console's) arrives here; an edit in progress is not overwritten.
        .onChange(of: model.meshConfig) { old, new in
            if !edit.isChanged(from: old) { edit = MeshConfigEdit(new) }
        }
    }

    private func save() {
        let config = edit.config
        saving = true
        failure = nil
        notice = nil
        Task {
            do {
                if try await !model.saveMeshConfig(config) { notice = "Still saving; it applies when the phone is back online." }
            } catch {
                failure = "Couldn't save that: " + error.localizedDescription
            }
            saving = false
        }
    }
}
