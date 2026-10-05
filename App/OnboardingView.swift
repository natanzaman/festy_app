import SwiftUI

/// Shown when I'm signed in but not in a crew: pick a name, then create a crew or join with a code.
struct OnboardingView: View {
    @Bindable var model: CrewModel
    @State private var crewName = ""
    @State private var code = ""
    @State private var busy = false

    var body: some View {
        NavigationStack {
            Form {
                Section("Your name") {
                    TextField("What should friends call you?", text: $model.displayName)
                        .textInputAutocapitalization(.words)
                }
                Section("Start a crew") {
                    TextField("Crew name, e.g. Saturday crew", text: $crewName)
                    Button("Create crew") { run { await model.createCrew(name: crewName.trimmingCharacters(in: .whitespaces)) } }
                        .disabled(crewName.trimmingCharacters(in: .whitespaces).isEmpty || nameMissing)
                }
                Section("Join a friend's crew") {
                    TextField("6-character code", text: $code)
                        .textInputAutocapitalization(.characters)
                        .autocorrectionDisabled()
                    Button("Join crew") { run { await model.joinCrew(code: code) } }
                        .disabled(code.trimmingCharacters(in: .whitespaces).count != 6 || nameMissing)
                }
                if nameMissing {
                    Section { Text("Enter your name first.").foregroundStyle(.secondary) }
                }
                if let status = model.status {
                    Section { Text(status).foregroundStyle(.red) }
                }
            }
            .navigationTitle("Festy")
            .toolbar { Button("Sign out") { Task { await model.signOut() } } }
            .disabled(busy)
        }
    }

    private var nameMissing: Bool { model.displayName.trimmingCharacters(in: .whitespaces).isEmpty }

    private func run(_ work: @escaping () async -> Void) {
        busy = true
        Task { await work(); busy = false }
    }
}
