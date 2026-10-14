import AVFoundation
import CoreImage
import CoreImage.CIFilterBuiltins
import SwiftUI
import MeshKit
import FestyCore

/// The crew key as a QR code, the offline way into the crew's channel: "Show" draws this phone's invite (hidden until
/// asked, like the MeshKit demo's `InviteReveal`), "Scan" reads a friend's with the camera and hands it to
/// `MeshKeyService.adoptScanned`. The invite lives only in this view's state while shown; it is never logged, never
/// in an accessibility label, and never shown as text.
struct MeshKeyQRView: View {
    enum Mode: Hashable { case show, scan }

    let keys: MeshKeyService
    let mode: Mode

    var body: some View {
        Form {
            switch mode {
            case .show: KeyReveal(keys: keys)
            case .scan: KeyScan(keys: keys)
            }
        }
        .navigationTitle(mode == .show ? "Show crew key" : "Scan crew key")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// Hidden until the user asks: shown while "Hold to show" is held, or for 30 s after "Show QR"; hidden again when the
/// app leaves the foreground or the page goes away.
private struct KeyReveal: View {
    let keys: MeshKeyService
    @Environment(\.scenePhase) private var scenePhase
    @State private var invite: String?
    @State private var sticky = false
    @State private var holding = false
    @State private var unavailable = false
    @State private var task: Task<Void, Never>?

    private let autoHideSeconds: UInt64 = 30

    var body: some View {
        Section {
            if let invite {
                QRCodeImage(text: invite)
                    .frame(maxWidth: 260)
                    .frame(maxWidth: .infinity)
                Text("Hides by itself after 30 seconds.").font(.footnote).foregroundStyle(.secondary)
            } else {
                Label(unavailable ? "This phone has no crew key yet." : "The code is hidden.", systemImage: "qrcode")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 120)
            }
            HStack {
                Button(sticky && invite != nil ? "Hide QR" : "Show QR") {
                    if sticky && invite != nil { hide() } else { reveal(sticky: true) }
                }
                .buttonStyle(.bordered)
                Spacer()
                Label("Hold to show", systemImage: "hand.tap")
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(Color.accentColor.opacity(0.15), in: Capsule())
                    .onLongPressGesture(minimumDuration: 60, maximumDistance: 80, perform: {}, onPressingChanged: { pressing in
                        if pressing {
                            holding = true
                            if !sticky { reveal(sticky: false) }
                        } else {
                            holding = false
                            if !sticky { hide() }
                        }
                    })
                    .accessibilityLabel("Hold to show the crew key QR code")
                    .accessibilityAddTraits(.isButton)
                    .accessibilityAction { reveal(sticky: true) }
            }
        } footer: {
            // iOS gives an app no way to block a screenshot of its own screen.
            Text("Anyone who scans this code can join your crew's mesh channel. Show it only to your crew, and don't screenshot or share it: screenshots can't be blocked.")
        }
        .onChange(of: scenePhase) { _, phase in
            if InviteHidePolicy.shouldHide(isActive: phase == .active, isBackground: phase == .background, sharing: false) { hide() }
        }
        .onDisappear { hide() }
    }

    private func reveal(sticky wantsSticky: Bool) {
        task?.cancel()
        if wantsSticky { sticky = true }
        task = Task {
            let text = await keys.revealInvite()
            guard !Task.isCancelled, wantsSticky || holding else { return }
            invite = text
            unavailable = text == nil
            if wantsSticky {
                try? await Task.sleep(nanoseconds: autoHideSeconds * 1_000_000_000)
                guard !Task.isCancelled else { return }
                hide()
            }
        }
    }

    private func hide() {
        task?.cancel()
        task = nil
        invite = nil
        sticky = false
        holding = false
    }
}

/// The camera scanner, the result of the last scan, and the confirm before a different key replaces this phone's.
private struct KeyScan: View {
    let keys: MeshKeyService
    @State private var cameraProblem: String?
    @State private var result: MeshKeyService.ScanResult?
    /// The scanned invite waiting for the replace confirm; never shown.
    @State private var pending: CrewInvite?
    @State private var busy = false
    /// A new scanner after each result, so "Scan again" starts the camera afresh.
    @State private var round = 0
    #if DEBUG
    @State private var pasted = ""
    #endif

    var body: some View {
        Section {
            if let cameraProblem {
                Label(cameraProblem, systemImage: "camera").foregroundStyle(.secondary)
            } else if result == nil {
                QRScannerView(onCode: { text in Task { await handle(text) } },
                              onUnavailable: { cameraProblem = $0 })
                    .id(round)
                    .frame(height: 280)
                    .listRowInsets(EdgeInsets())
                    .accessibilityLabel("Camera viewfinder")
            }
            if busy { HStack { ProgressView(); Text("Checking the key…").padding(.leading, 8) } }
        } footer: {
            Text("Scan the crew key QR on a friend's Mesh screen. It works without signal.")
        }
        .confirmationDialog("Replace this phone's crew key?",
                            isPresented: Binding(get: { pending != nil }, set: { if !$0 { cancelPending() } }),
                            titleVisibility: .visible) {
            Button("Replace", role: .destructive) {
                guard let invite = pending else { return }
                pending = nil
                Task { await adopt(invite, confirmed: true) }
            }
        } message: {
            Text("Friends' nodes set up with the old key will stop matching.")
        }
        if let result {
            Section {
                ResultRow(result: result)
                if cameraProblem == nil {
                    Button("Scan again") { self.result = nil; round += 1 }
                }
            }
        }
        #if DEBUG
        Section {
            SecureField("festymesh://join?…", text: $pasted)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            Button("Use pasted invite") {
                let text = pasted
                pasted = ""
                Task { await handle(text) }
            }
            .disabled(pasted.isEmpty || busy)
        } header: {
            Text("Paste invite (debug)")
        }
        .task {
            // `-mockMeshScan`: wait for the key service to have read the crew's key, as a real scan would find it.
            guard let invite = MockMeshWorld.scannedInvite else { return }
            let deadline = Date().addingTimeInterval(10)
            while !keys.cloudKnown, Date() < deadline { try? await Task.sleep(nanoseconds: 200_000_000) }
            await adopt(invite, confirmed: false)
        }
        #endif
    }

    /// The dialog went away without "Replace" (which clears `pending` first): a new scanner, since the last one
    /// stopped at its code and no result row offers "Scan again".
    private func cancelPending() {
        guard pending != nil else { return }
        pending = nil
        round += 1
    }

    private func handle(_ text: String) async {
        do {
            let invite = try CrewInvite(parsing: text.trimmingCharacters(in: .whitespacesAndNewlines))
            await adopt(invite, confirmed: false)
        } catch {
            // The explanation names the kind of problem, never the text.
            result = .failed(FailureExplainer.explain(error))
        }
    }

    private func adopt(_ invite: CrewInvite, confirmed: Bool) async {
        busy = true
        let outcome = await keys.adoptScanned(invite: invite, confirmed: confirmed)
        busy = false
        if outcome == .needsConfirm {
            pending = invite
        } else {
            result = outcome
        }
    }
}

private struct ResultRow: View {
    let result: MeshKeyService.ScanResult

    var body: some View {
        switch result {
        case .joined:
            MeshExplanationView(explanation: Explanation(
                title: "Crew key saved",
                detail: "This phone now uses the scanned crew key.",
                advice: ["If your node was set up with another key, set it up again below"]), kind: .info)
        case .alreadyJoined:
            MeshExplanationView(explanation: Explanation(
                title: "Already joined", detail: "This phone already has this crew key."), kind: .info)
        case .needsConfirm:
            EmptyView()
        case .ownerKeeps:
            MeshExplanationView(explanation: Explanation(
                title: "You own this crew",
                detail: "The key on this phone is the crew's key, so a scan never replaces it.",
                advice: ["Show your QR to friends instead"]), kind: .warning)
        case .notCrewKey:
            MeshExplanationView(explanation: Explanation(
                title: "Not this crew's key",
                detail: "The scanned code is a different key from the one your crew uses.",
                advice: ["Scan the QR on the Mesh screen of someone in this crew"]), kind: .warning)
        case .failed(let explanation):
            MeshExplanationView(explanation: explanation)
        }
    }
}

/// Draws `text` as a QR code. The caller owns the text and decides how long it stays on screen.
private struct QRCodeImage: View {
    let text: String

    var body: some View {
        if let image = Self.render(text) {
            Image(decorative: image, scale: 1)
                .interpolation(.none)
                .resizable()
                .scaledToFit()
                .padding(8)
                .background(Color.white)
                .privacySensitive()
                .accessibilityElement()
                .accessibilityLabel("Crew key QR code")
        } else {
            Text("The key is too long for a QR code.").font(.footnote)
        }
    }

    static func render(_ text: String) -> CGImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage else { return nil }
        let scaled = output.transformed(by: CGAffineTransform(scaleX: 8, y: 8))
        return CIContext().createCGImage(scaled, from: scaled.extent)
    }
}

/// Scans one QR code with the camera and hands its text to `onCode`; the text is never shown or logged here. Without a
/// camera (the simulator) or without permission it calls `onUnavailable` with a plain sentence.
private struct QRScannerView: UIViewControllerRepresentable {
    var onCode: (String) -> Void
    var onUnavailable: (String) -> Void

    func makeUIViewController(context: Context) -> QRScannerController {
        let controller = QRScannerController()
        controller.onCode = onCode
        controller.onUnavailable = onUnavailable
        return controller
    }

    func updateUIViewController(_ controller: QRScannerController, context: Context) {}
}

private final class QRScannerController: UIViewController, AVCaptureMetadataOutputObjectsDelegate {
    var onCode: (String) -> Void = { _ in }
    var onUnavailable: (String) -> Void = { _ in }

    private let session = AVCaptureSession()
    private let sessionQueue = DispatchQueue(label: "festy.qr-scanner")
    private var preview: AVCaptureVideoPreviewLayer?
    private var delivered = false

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        // No camera at all (the simulator): say so before asking for a permission that could never be used.
        guard AVCaptureDevice.default(for: .video) != nil else { return unavailable(denied: false) }
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            configureAndStart()
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { granted in
                DispatchQueue.main.async {
                    if granted { self.configureAndStart() } else { self.unavailable(denied: true) }
                }
            }
        default:
            unavailable(denied: true)
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        preview?.frame = view.bounds
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        stop()
    }

    private func configureAndStart() {
        guard let device = AVCaptureDevice.default(for: .video),
              let input = try? AVCaptureDeviceInput(device: device),
              session.canAddInput(input)
        else { return unavailable(denied: false) }
        session.addInput(input)
        let output = AVCaptureMetadataOutput()
        guard session.canAddOutput(output) else { return unavailable(denied: false) }
        session.addOutput(output)
        output.setMetadataObjectsDelegate(self, queue: .main)
        output.metadataObjectTypes = [.qr]
        let layer = AVCaptureVideoPreviewLayer(session: session)
        layer.videoGravity = .resizeAspectFill
        layer.frame = view.bounds
        view.layer.addSublayer(layer)
        preview = layer
        let session = self.session
        sessionQueue.async { session.startRunning() }
    }

    private func stop() {
        let session = self.session
        sessionQueue.async { if session.isRunning { session.stopRunning() } }
    }

    /// Reported on the next main-queue turn: `viewDidLoad` runs inside a SwiftUI update, which must not change state.
    private func unavailable(denied: Bool) {
        #if DEBUG
        let fallback = " Use the paste field below."
        #else
        let fallback = ""
        #endif
        let text = denied
            ? "Camera access is off for Festy. Allow it in Settings to scan a crew key." + fallback
            : "No camera is available here." + fallback
        DispatchQueue.main.async { self.onUnavailable(text) }
    }

    func metadataOutput(_ output: AVCaptureMetadataOutput, didOutput metadataObjects: [AVMetadataObject],
                        from connection: AVCaptureConnection) {
        guard !delivered,
              let code = metadataObjects.compactMap({ ($0 as? AVMetadataMachineReadableCodeObject)?.stringValue }).first
        else { return }
        delivered = true
        stop()
        onCode(code)
    }
}
