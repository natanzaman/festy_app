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
            // A long outage retries for hours: log ready, stopped and the first attempts, then every 10th, and the
            // connecting/handshaking lines of a retry only when that attempt was logged.
            let down = ctx.linkDownSinceMs != nil
            let logLine: Bool
            switch state {
            case .waitingToReconnect(let attempt): logLine = MeshDiagnostics.logsLinkState(.reconnecting, linkDown: down, attempt: attempt, lastAttempt: ctx.lastReconnectAttempt)
            case .connecting: logLine = MeshDiagnostics.logsLinkState(.connecting, linkDown: down, attempt: 0, lastAttempt: ctx.lastReconnectAttempt)
            case .handshaking: logLine = MeshDiagnostics.logsLinkState(.handshaking, linkDown: down, attempt: 0, lastAttempt: ctx.lastReconnectAttempt)
            case .ready: logLine = MeshDiagnostics.logsLinkState(.ready, linkDown: down, attempt: 0, lastAttempt: ctx.lastReconnectAttempt)
            case .stopped: logLine = MeshDiagnostics.logsLinkState(.stopped, linkDown: down, attempt: 0, lastAttempt: ctx.lastReconnectAttempt)
            }
            if logLine { DiagnosticsLog.write(Self.linkLine(state, downForMs: ctx.linkDownSinceMs.map { clock.nowMs() - $0 })) }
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
                announcer.disconnect()
            }
            if case .stopped = state { ctx.linkDownSinceMs = nil }
            publishLink(ctx)
            await refreshStatus()
        case .handshakeComplete(let summary):
            // MeshKit emits this before `.ready`, so the down time is still set here.
            DiagnosticsLog.write(MeshDiagnostics.handshakeLine(nodeNum: summary.nodeNum, downForMs: ctx.linkDownSinceMs.map { clock.nowMs() - $0 }, first: ctx.firstHandshakePending))
            ctx.myNum = summary.nodeNum
            if ctx.firstHandshakePending {
                ctx.firstHandshakePending = false
                pairing.pairedPeripheralId = ctx.nodeID
                pairing.pairedNodeName = ctx.displayName
            }
            if pairing.pairedNodeNum != summary.nodeNum { pairing.pairedNodeNum = summary.nodeNum }
            persistState()
            pairedNodeName = pairing.pairedNodeName
            pairedNodeNum = summary.nodeNum
            publishLink(ctx)
            await seedPositions(ctx)
            await refreshPinState()
            await refreshStatus()
        case .log(let message):
            ctx.lastLog = message                    // kept only to classify a failed pairing; never shown or logged
            if let outcome = Self.radioClockOutcome(message) { DiagnosticsLog.write(MeshDiagnostics.radioClockLine(outcome)) }
        case .note(let note):
            if !Self.noisyNotes.contains(note.code) { DiagnosticsLog.write(MeshDiagnostics.noteLine(code: note.code.rawValue, nodeNum: note.node, error: note.error?.rawValue)) }
        case .nodeUpdated, .nodesReloaded, .position, .packet, .queueStatus, .debugText:
            break
        }
    }

    /// Notes that come with every packet or poll; logging them would bury the link story.
    private static let noisyNotes: Set<SessionNote.Code> = [.nodeLogRecord, .emptyFromRadio, .ignoredPacket, .queueProbe]

    /// The radio clock outcome, from MeshKit's fixed log prefixes only: the rest of the message is free text.
    private static func radioClockOutcome(_ message: String) -> String? {
        if message.hasPrefix("radio clock waits for the restart hold") { return "wait_restart" }
        if message.hasPrefix("radio clock waits for the config re-read") { return "wait_reread" }
        if message.hasPrefix("radio clock not set") { return "failed" }
        return nil
    }

    private static func linkLine(_ state: SessionState, downForMs: Int64?) -> String {
        switch state {
        case .stopped: return MeshDiagnostics.linkLine(state: "stopped", attempt: nil, downForMs: downForMs)
        case .connecting: return MeshDiagnostics.linkLine(state: "connecting", attempt: nil, downForMs: downForMs)
        case .handshaking: return MeshDiagnostics.linkLine(state: "handshaking", attempt: nil, downForMs: downForMs)
        case .ready: return MeshDiagnostics.linkLine(state: "ready", attempt: nil, downForMs: downForMs)
        case .waitingToReconnect(let attempt): return MeshDiagnostics.linkLine(state: "reconnecting", attempt: attempt, downForMs: downForMs)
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
        DiagnosticsLog.write("mesh pairing failed")          // no reason: the explanation may carry error text
        let explanation = await failureExplanation(ctx)
        // The context may have been let go of (unpair, a new pair, `stop()`) while the session was asked.
        guard context === ctx else { return }
        context = nil
        await stopContext(ctx)
        // A new `pair()` during the await owns the state now.
        guard context == nil else { return }
        resetNodeDerivedState()
        link = .error(explanation)
    }

    /// Why the last connect did not work, in words (a node used over USB refuses pairing).
    func failureExplanation(_ ctx: MeshContext) async -> Explanation {
        if let error = await ctx.session.lastConnectError() { return MeshWording.explain(error) }
        if ctx.lastLog?.hasPrefix("handshake timed out") == true {
            return MeshWording.festy(Explanation(title: "The node did not answer", detail: "The node connected but did not send its settings in time.",
                                                 advice: ["Check the node is switched on and in range", FailureExplainer.pairingAdvice]))
        }
        return MeshWording.explain(TransportError.connectFailed(""))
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
            let base = MeshWording.explain(NodeConfigError.notConfiguredForCrew)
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
            setBanner(MeshBanner(id: "guard.failed", kind: .error, explanation: MeshWording.explain(error)))
        }
    }

    // MARK: Delivery

    /// Roster announces feed the announce driver and `CrewModel`'s roster; events go to `MeshEvents`. Texts, receipts
    /// and the state of my own outbound events are not kept: the cloud write is the record.
    func handle(_ update: DeliveryUpdate, _ ctx: MeshContext) {
        guard context === ctx else { return }
        switch update {
        case .memberHeard(let node, _):
            // Before this envelope's own update: the stranger rule must see the roster as it was.
            announcer.heard(node: node)
        case .roster(let fromNode, let announce):
            announcer.recordKnown(node: fromNode)
            onRosterAnnounce?(fromNode, announce.uid, announce.sentAtMs)
        case .record(.incomingEvent(let incoming)):
            onIncomingEvent?(incoming.fromNode, incoming)
        case .record(.outbound), .record(.incomingText), .dropped, .receiptsSent, .receiptsReceived, .receiptsRequeued:
            break
        }
    }

    // MARK: Events out

    /// One status change on the air, with the same `sentAtMs` as the cloud write so both copies reconcile on one clock.
    /// Nothing is reported back: the cloud write is the source of truth and the engine retries on its own.
    func sendEvent(_ plan: MeshEventPlan, sentAtMs: Int64) async {
        guard let kind = Self.wireKind(plan.kind) else { return }
        await send(kind: kind, ref: plan.ref, code: nil, etaMin: plan.etaMin.map { UInt32($0) }, sentAtMs: sentAtMs)
    }

    func sendMessage(code: Int, ref: String?, sentAtMs: Int64) async {
        await send(kind: .message, ref: ref, code: UInt32(code), etaMin: nil, sentAtMs: sentAtMs)
    }

    func sendSharing(paused: Bool, sentAtMs: Int64) async {
        await send(kind: paused ? .sharingPaused : .sharingResumed, ref: nil, code: nil, etaMin: nil, sentAtMs: sentAtMs,
                   requireReady: false)
    }

    /// `requireReady`: statuses and messages go only while the node is ready for the crew (the cloud is their record);
    /// a sharing pause is queued whenever there is an engine, so it goes out as soon as the link is back.
    private func send(kind: EventKind, ref: String?, code: UInt32?, etaMin: UInt32?, sentAtMs: Int64,
                      requireReady: Bool = true) async {
        guard let engine = context?.engine, !requireReady || isCrewReady else { return }
        do {
            _ = try await engine.send(event: kind, ref: ref, code: code, etaMin: etaMin, sentAtMs: sentAtMs)
        } catch {
            // `queueFull`, `invalidEvent`, `stopped`: logged and swallowed, never a banner.
            NSLog("[Festy] mesh event %@ not queued: %@", String(describing: kind), String(describing: error))
        }
    }

    /// FestyCore's mirror enum carries the wire ints (spec section 5); the DEBUG check runs once and asserts that every
    /// case maps to a MeshKit case with the same raw value, and back.
    static func wireKind(_ kind: MeshEventKind) -> EventKind? {
        #if DEBUG
        assert(kindsRoundTrip, "MeshEventKind and MeshKit.EventKind disagree")
        #endif
        return EventKind(rawValue: UInt32(kind.rawValue))      // nil: nothing is sent, never a wrong kind
    }

    private static let kindsRoundTrip: Bool = {
        guard MeshEventKind.allCases.count == EventKind.allCases.count else { return false }
        return MeshEventKind.allCases.allSatisfy { mine in
            guard let wire = EventKind(rawValue: UInt32(mine.rawValue)) else { return false }
            return MeshEventKind(rawValue: Int(wire.rawValue)) == mine
        }
    }()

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
            // The announce driver answers "first ready of this connection" (true once, until a non-ready state, a crew
            // change or a stop disconnects it), so `onCrewReady` fires once per connect, not on every status refresh.
            // Needs the engine: `detachCrew` clears it before its awaits, while the old crew's match still holds, so a
            // refresh in that window must not use up the new crew's first-ready signal (its announce would go nowhere
            // and the next one waits for the 24-36 min tick).
            if sessionReady, ctx.engine != nil, let num = ctx.myNum, announcer.ready() {
                onCrewReady?(num)
            }
        }
    }
}
