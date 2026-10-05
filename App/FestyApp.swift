import SwiftUI
import FirebaseAuth
import FirebaseCore
import FestyCore

/// SwiftUI apps have no app delegate, so Firebase phone sign-in can't receive its silent-push and
/// reCAPTCHA callbacks on its own. These forwards are what Firebase Auth documents for that case.
final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        guard FirebaseApp.app() != nil else { return }
        Auth.auth().setAPNSToken(deviceToken, type: .unknown)
    }

    func application(_ application: UIApplication, didReceiveRemoteNotification userInfo: [AnyHashable: Any],
                     fetchCompletionHandler completionHandler: @escaping (UIBackgroundFetchResult) -> Void) {
        if FirebaseApp.app() != nil { _ = Auth.auth().canHandleNotification(userInfo) }
        completionHandler(.noData)
    }

    func application(_ app: UIApplication, open url: URL, options: [UIApplication.OpenURLOptionsKey: Any] = [:]) -> Bool {
        FirebaseApp.app() != nil && Auth.auth().canHandle(url)
    }
}

@main
struct FestyApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var model = CrewModel(makeStore: FestyApp.makeStore)

    /// Without GoogleService-Info.plist Firebase cannot start, so fall back to the mock crew.
    /// `-mock` forces the mock even when the plist exists, so the app can be driven headlessly in the simulator.
    private static func makeStore() -> LocationStore {
        if ProcessInfo.processInfo.arguments.contains("-mock") { return MockLocationStore() }
        guard Bundle.main.path(forResource: "GoogleService-Info", ofType: "plist") != nil else { return MockLocationStore() }
        FirebaseApp.configure()
        return FirebaseLocationStore()
    }

    var body: some Scene {
        WindowGroup {
            RootView(model: model)
                .onOpenURL { if FirebaseApp.app() != nil { _ = Auth.auth().canHandle($0) } }
        }
    }
}

private struct RootView: View {
    let model: CrewModel
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        Group {
            switch model.phase {
            case .loading: ProgressView("Signing in…")
            case .needsSignIn: SignInView(model: model)
            case .needsCrew: OnboardingView(model: model)
            case .inCrew(let crew): CrewMapView(model: model, crew: crew)
            }
        }
        .task { model.start() }
        .onChange(of: scenePhase) { _, phase in model.setForeground(phase == .active) }
    }
}
