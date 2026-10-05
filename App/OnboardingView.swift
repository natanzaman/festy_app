import SwiftUI
import FestyCore

/// Shown when I'm signed in but not in a crew: pick a name, then create a crew or join with a code.
struct OnboardingView: View {
    @Bindable var model: CrewModel
    @State private var crewName = ""
    @State private var code = ""
    @State private var busy = false
    @State private var festivalId = ""            // "" is no festival
    #if DEBUG
    /// Lets a festival that has already ended be picked (a 2026 bundle is "past" by now), for testing a real map at home.
    @AppStorage("debug.showPastFestivals") private var showPastFestivals = false
    #endif

    var body: some View {
        NavigationStack {
            Form {
                Section("Your name") {
                    TextField("What should friends call you?", text: $model.displayName)
                        .textInputAutocapitalization(.words)
                }
                Section("Start a crew") {
                    TextField("Crew name, e.g. Saturday crew", text: $crewName)
                    if !festivals.isEmpty {
                        Picker("Festival", selection: $festivalId) {
                            Text("No festival").tag("")
                            ForEach(festivals) { Text($0.name).tag($0.id) }
                        }
                    }
                    Button("Create crew") {
                        let chosen = festivals.first { $0.id == festivalId }
                        run { await model.createCrew(name: crewName.trimmingCharacters(in: .whitespaces), festival: chosen) }
                    }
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
                #if DEBUG
                Section("Debug") {
                    Toggle("Show past festivals", isOn: $showPastFestivals)
                }
                #endif
                if let status = model.status {
                    Section { Text(status).foregroundStyle(.red) }
                }
            }
            .navigationTitle("Festy")
            .toolbar { Button("Sign out") { Task { await model.signOut() } } }
            .disabled(busy)
        }
    }

    /// Festivals that are on now or still to come, soonest first; past ones stay hidden.
    private var festivals: [FestivalSummary] {
        let now = Int64(Date().timeIntervalSince1970 * 1000)
        #if DEBUG
        if showPastFestivals { return model.festivals.catalog }
        #endif
        return model.festivals.catalog.filter { $0.endsAt >= now }
    }

    private var nameMissing: Bool { model.displayName.trimmingCharacters(in: .whitespaces).isEmpty }

    private func run(_ work: @escaping () async -> Void) {
        busy = true
        Task { await work(); busy = false }
    }
}
