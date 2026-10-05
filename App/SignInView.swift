import SwiftUI

/// Phone-number sign-in: enter a number, then the 6-digit code that was texted to it.
struct SignInView: View {
    let model: CrewModel
    @State private var phone = ""
    @State private var code = ""
    @State private var busy = false

    var body: some View {
        NavigationStack {
            Form {
                if !model.codeSent {
                    Section {
                        TextField("Phone number", text: $phone)
                            .keyboardType(.phonePad)
                            .textContentType(.telephoneNumber)
                        Button("Send code") { run { await model.sendCode(phone: phone) } }
                            .disabled(phone.filter(\.isNumber).count < 10)
                    } header: {
                        Text("Sign in with your phone")
                    } footer: {
                        Text("We text you a code so your crew knows who's who. Standard message rates may apply.")
                    }
                } else {
                    Section {
                        TextField("6-digit code", text: $code)
                            .keyboardType(.numberPad)
                            .textContentType(.oneTimeCode)
                        Button("Verify") { run { await model.verify(code: code) } }
                            .disabled(code.filter(\.isNumber).count < 6)
                        Button("Use a different number") { code = ""; model.resetPhoneEntry() }
                    } header: {
                        Text("Enter the code we texted you")
                    }
                }
                if let status = model.status {
                    Section { Text(status).foregroundStyle(.red) }
                }
            }
            .navigationTitle("Festy")
            .disabled(busy)
        }
    }

    private func run(_ work: @escaping () async -> Void) {
        busy = true
        Task { await work(); busy = false }
    }
}
