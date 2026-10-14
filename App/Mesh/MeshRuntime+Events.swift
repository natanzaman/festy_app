import Foundation
import MeshKit
import FestyCore

// MeshKit streams in, runtime state out.

extension MeshRuntime {
    // MARK: Session

    func handle(_ event: SessionEvent, _ ctx: MeshContext) async {
        guard context === ctx else { return }
        switch event {
        case .state(let state):
            ctx.sessionState = state
            if case .waitingToReconnect = state, ctx.firstHandshakePending {
                // A first connect that fails ends the pairing attempt with the reason (wrong PIN, a node used over
                // USB, out of range); only an established link retries on its own.
                await failPairing(ctx)
                return
            }
            if case .waitingToReconnect(let attempt) = state {
                if ctx.linkDownSinceMs == nil { ctx.linkDownSinceMs = clock.nowMs() }
                ctx.lastReconnectAttempt = max(1, attempt)
            }
            if case .ready = state { ctx.linkDownSinceMs = nil } else {
                // Every state but ready ends the announce run (Reconnect stops and starts the session without a
                // reconnect state): the next ready with the match announces again and rewrites my roster entry.
                ctx.crewReadyAnnounced = false
                announcer.disconnect()
            }
            if case .stopped = state { ctx.linkDownSinceMs = nil }
            publishLink(ctx)
            await refreshStatus()
        case .handshakeComplete(let summary):
            ctx.myNum = summary.nodeNum
            if ctx.firstHandshakePending {
                ctx.firstHandshakePending = false
                appState.pairedPeripheralId = ctx.nodeID
                appState.pairedNodeName = ctx.displayName
            }
            if appState.pairedNodeNum != summary.nodeNum { appState.pairedNodeNum = summary.nodeNum }
            persistState()
            pairedNodeName = appState.pairedNodeName
            pairedNodeNum = summary.nodeNum
            publishLink(ctx)
            await seedPositions(ctx)
            await refreshPinState()
            await refreshStatus()
        case .log(let message):
            ctx.lastLog = message                    // kept only to classify a failed pairing; never shown or logged
        case .nodeUpdated, .nodesReloaded, .position, .note, .packet, .queueStatus, .debugText:
            break
        }
    }

    func publishLink(_ ctx: MeshContext) {
        switch ctx.sessionState {
        // A live context only reads `.stopped` in the middle of `reconnect()` (stop, then start again): the paired
        // node keeps its card instead of the sheet flipping to the scan list for a moment.
        case .stopped: link = isPaired ? .connecting : .idle
        // A retry after a lost link is still "reconnecting" to the user.
        case .connecting, .handshaking: link = ctx.linkDownSinceMs == nil ? .connecting : .reconnecting(attempt: ctx.lastReconnectAttempt)
        case .ready: link = .ready
        case .waitingToReconnect(let attempt): link = .reconnecting(attempt: max(1, attempt))
        }
    }

    func failPairing(_ ctx: MeshContext) async {
        let explanation = failureExplanation(ctx)
        context = nil
        await stopContext(ctx)
        resetNodeDerivedState()
        link = .error(explanation)
    }

    /// Why the last connect did not work, in words (a node used over USB refuses pairing).
    func failureExplanation(_ ctx: MeshContext) -> Explanation {
        if let error = ctx.probe?.lastConnectError { return FailureExplainer.explain(error) }
        if ctx.lastLog?.hasPrefix("handshake timed out") == true {
            return Explanation(title: "The node did not answer", detail: "The node connected but did not send its settings in time.",
                               advice: ["Check the node is switched on and in range", FailureExplainer.pairingAdvice])
        }
        return FailureExplainer.explain(TransportError.connectFailed(""))
    }

    // MARK: Executor

    func handle(executorStatus status: NodeConfigStatus, _ ctx: MeshContext) async {
        guard context === ctx else { return }
        ctx.executorStatus = status
        if ctx.applyRunning {
            setup = .applying(restarting: status.nodeRestarting)
            setupNote = status.nodeRestarting ? "Node restarting, about a minute." : nil
        }
        await refreshStatus()
    }

    func handle(guardEvent event: NodeConfigGuardEvent, _ ctx: MeshContext) async {
        guard context === ctx else { return }
        switch event {
        case .removed:
            setBanner(MeshBanner(id: "guard.removed", kind: .info, explanation: Explanation(
                title: "Removed an extra channel",
                detail: "Your node had a channel besides the crew channel (left over from an SOS). It was removed.")))
        case .notConfiguredForCrew:
            // A dump that lost its slot-0 frame keeps the send gate shut and looks like "not configured", so the first
            // time on a connection the banner also offers Reconnect; if it shows again after that, the node is blamed.
            if await ctx.session.crewMatchHolds() == true { return }
            nodeNeedsSetup = true
            let base = FailureExplainer.explain(NodeConfigError.notConfiguredForCrew)
            if reconnectOfferedFor != ctx.nodeID {
                reconnectOfferedFor = ctx.nodeID
                setBanner(MeshBanner(id: "node.notConfigured", kind: .warning, explanation: Explanation(
                    title: base.title, detail: base.detail,
                    advice: ["If you just set this node up, try Reconnect first: its settings may have been read incompletely"] + base.advice),
                    persistent: true))
            } else {
                setBanner(MeshBanner(id: "node.notConfigured", kind: .warning, explanation: base, persistent: true))
            }
        case .failed(let error):
            setBanner(MeshBanner(id: "guard.failed", kind: .error, explanation: FailureExplainer.explain(error)))
        }
    }

    // MARK: Delivery

    /// Roster announces feed the announce driver and `CrewModel`'s roster. Texts and receipts are not kept; events
    /// (`.incomingEvent` / `.outboundEvent`) are Phase 8's.
    func handle(_ update: DeliveryUpdate, _ ctx: MeshContext) {
        guard context === ctx else { return }
        switch update {
        case .memberHeard(let node, _):
            // Before this envelope's own update: the stranger rule must see the roster as it was.
            announcer.heard(node: node)
        case .roster(let fromNode, let announce):
            announcer.recordKnown(node: fromNode)
            onRosterAnnounce?(fromNode, announce.uid, announce.sentAtMs)
        case .outbound, .outboundEvent, .incomingText, .incomingEvent, .dropped, .receiptsSent, .receiptsReceived:
            break
        }
    }

    // MARK: Status

    /// Re-reads what the node says about the crew: the match, and whether my node is ready for the crew.
    func refreshStatus() async {
        guard let ctx = context else {
            crewMatch = nil
            return
        }
        let match = await ctx.session.crewMatchHolds()
        guard context === ctx else { return }
        var sessionReady = false
        if case .ready = ctx.sessionState { sessionReady = true }
        // Re-reading (Check node): the session is handshaking and holds no match; keep the last one.
        crewMatch = CrewMatchDisplay.shown(fresh: match, previous: crewMatch, rereading: setup == .checking, sessionReady: sessionReady)
        if match == true {
            nodeNeedsSetup = false
            removeBanner(id: "node.notConfigured")
            if sessionReady, !ctx.crewReadyAnnounced, let num = ctx.myNum {
                ctx.crewReadyAnnounced = true
                onCrewReady?(num)
                announcer.ready()
            }
        }
    }
}
