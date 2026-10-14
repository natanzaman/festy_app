import Foundation
import MeshKit

// What the user can do from the Mesh sheet. Each returns what the view can show; none prints a secret.

extension MeshRuntime {
    // MARK: PIN

    /// The paired node's number, the key of its PIN in the Keychain.
    private var pinNode: UInt32? { appState.pairedNodeNum }

    func refreshPinState() async {
        guard let node = pinNode else { pinSaved = false; return }
        pinSaved = ((try? await secrets.loadPIN(forNode: node)) ?? nil) != nil
    }

    /// Six digits typed by the user.
    func savePIN(digits: String) async -> Explanation? {
        guard let node = pinNode else { return Self.pairFirst }
        guard digits.count == 6, digits.allSatisfy(\.isASCII), let pin = Int(digits) else {
            return FailureExplainer.explain(NodeConfigError.badPin)
        }
        return await store(pin: pin, node: node)
    }

    /// Six random digits from the system generator, never the factory 123456.
    func generatePIN() async -> Explanation? {
        guard let node = pinNode else { return Self.pairFirst }
        var rng = SystemRandomNumberGenerator()
        var pin = Int.random(in: 100_000...999_999, using: &rng)
        while pin == 123_456 { pin = Int.random(in: 100_000...999_999, using: &rng) }
        return await store(pin: pin, node: node)
    }

    private func store(pin: Int, node: UInt32) async -> Explanation? {
        do {
            try await secrets.savePIN(pin, forNode: node)
            pinSaved = true
            return nil
        } catch {
            return FailureExplainer.explain(error)
        }
    }

    /// Only on an explicit user action; shown by the view for a few seconds, never stored.
    func revealPIN() async -> String? {
        guard let node = pinNode, let pin = (try? await secrets.loadPIN(forNode: node)) ?? nil else { return nil }
        return String(pin)
    }

    private static let pairFirst = Explanation(
        title: "Pair a node first", detail: "The Bluetooth PIN belongs to a node, and no node is paired.",
        advice: ["Pair your node, then set its PIN"])

    // MARK: Setting up the node

    /// Check-only: compares and writes nothing. Publishes setting ids, never values.
    func checkNode() async {
        guard let ctx = context, let invite else {
            setup = .failed(Explanation(title: "Nothing to check", detail: "Checking needs a paired node and a crew key.",
                                        advice: ["Pair your node and wait for the crew key"]))
            return
        }
        guard let pin = await currentPIN() else {
            setup = .failed(FailureExplainer.explain(NodeConfigError.missingPin))
            return
        }
        setup = .checking
        setupNote = nil
        do {
            let report = try await ctx.executor.check(crewKey: invite.crewKey, options: NodeConfigOptions(blePin: pin))
            guard context === ctx else { return }
            switch SetupCheckOutcome.outcome(for: report) {
            case .matches: setup = .needsApply([])
            case .differences(let ids): setup = .needsApply(ids)
            case .restartAndSetUp:
                // Applying starts with the discard reboot, the only thing that clears an unconfirmed change.
                setup = .failed(FailureExplainer.explain(report: report) ?? Explanation(
                    title: "The node did not confirm an earlier change", detail: "An earlier change may be half-saved.",
                    advice: ["Switch the node off and on, then check again"]))
            case .failed(let explanation): setup = .failed(explanation)
            }
        } catch {
            // The user may have unpaired while this ran: not this node's result.
            guard context === ctx else { return }
            setup = .failed(FailureExplainer.explain(error))
        }
        await refreshStatus()
    }

    /// Writes the crew setup. Only after the user saw the differences: `confirmed` must be the ids being shown.
    func applyNode(confirmed: [String]) async {
        guard let ctx = context, let invite, case .needsApply(let shown) = setup, shown == confirmed, !shown.isEmpty else { return }
        guard let pin = await currentPIN() else {
            setup = .failed(FailureExplainer.explain(NodeConfigError.missingPin))
            return
        }
        ctx.applyRunning = true
        setup = .applying(restarting: false)
        setupNote = nil
        do {
            // `developmentKeepNodePin` stays false: the node always gets the PIN the user set.
            let report = try await ctx.executor.apply(crewKey: invite.crewKey, options: NodeConfigOptions(blePin: pin))
            ctx.applyRunning = false
            guard context === ctx else { return }
            if report.isConfigured {
                setup = .done
                setupNote = FailureExplainer.explain(report: report)?.detail
            } else {
                setup = .failed(FailureExplainer.explain(report: report) ?? Explanation(
                    title: "The node is not fully set up", detail: "Some settings still differ after saving.",
                    advice: ["Check the node again"]))
            }
        } catch {
            ctx.applyRunning = false
            guard context === ctx else { return }
            setup = .failed(FailureExplainer.explain(error))
            setupNote = nil
        }
        await refreshStatus()
    }

    func resetSetup() {
        if setup.isBusy { return }
        setup = .idle
        setupNote = nil
    }

    private func currentPIN() async -> Int? {
        guard let node = pinNode else { return nil }
        return (try? await secrets.loadPIN(forNode: node)) ?? nil
    }
}
