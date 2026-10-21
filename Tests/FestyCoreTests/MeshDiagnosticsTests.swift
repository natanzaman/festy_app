import XCTest
@testable import FestyCore

final class MeshDiagnosticsTests: XCTestCase {
    func testNodeTagPadsAndTruncates() {
        XCTAssertEqual(MeshDiagnostics.nodeTag(0x5e95), "5e95")
        XCTAssertEqual(MeshDiagnostics.nodeTag(0x0a), "000a")
        XCTAssertEqual(MeshDiagnostics.nodeTag(0), "0000")
        XCTAssertEqual(MeshDiagnostics.nodeTag(0xdeadbeef), "beef")
        XCTAssertEqual(MeshDiagnostics.nodeTag(0x1234_00ff), "00ff")
        XCTAssertEqual(MeshDiagnostics.nodeTag(UInt32.max), "ffff")
    }

    func testLinkLine() {
        XCTAssertEqual(MeshDiagnostics.linkLine(state: "ready", attempt: nil, downForMs: nil), "mesh link state=ready")
        XCTAssertEqual(MeshDiagnostics.linkLine(state: "reconnecting", attempt: 2, downForMs: nil),
                       "mesh link state=reconnecting attempt=2")
        XCTAssertEqual(MeshDiagnostics.linkLine(state: "reconnecting", attempt: 2, downForMs: 37_400),
                       "mesh link state=reconnecting attempt=2 down=37s")
        XCTAssertEqual(MeshDiagnostics.linkLine(state: "ready", attempt: nil, downForMs: 41_000), "mesh link state=ready down=41s")
    }

    func testHandshakeLine() {
        XCTAssertEqual(MeshDiagnostics.handshakeLine(nodeNum: 0xabcd5e95, downForMs: 41_000, first: false),
                       "mesh handshake node=5e95 first=0 down=41s")
        XCTAssertEqual(MeshDiagnostics.handshakeLine(nodeNum: 0x5e95, downForMs: nil, first: true),
                       "mesh handshake node=5e95 first=1")
    }

    func testNoteLine() {
        XCTAssertEqual(MeshDiagnostics.noteLine(code: "link_down", nodeNum: 0x11115e95, error: "transport.disconnected"),
                       "mesh note code=link_down node=5e95 error=transport.disconnected")
        XCTAssertEqual(MeshDiagnostics.noteLine(code: "heartbeat_failed", nodeNum: nil, error: nil), "mesh note code=heartbeat_failed")
        XCTAssertEqual(MeshDiagnostics.noteLine(code: "connect_failed", nodeNum: nil, error: "x.y"), "mesh note code=connect_failed error=x.y")
    }

    func testPositionLine() {
        let now: Int64 = 1_800_000_000_000
        XCTAssertEqual(MeshDiagnostics.positionLine(nodeNum: 0x9a5e95, own: true, origin: "packet", fixTimeMs: now - 3_200,
                                                    gpsTimestampMs: now - 3_000, receivedAtMs: now, nowMs: now,
                                                    precisionBits: 32, sats: 7),
                       "mesh pos node=5e95 own=1 origin=packet fix=3s gps=3s rx=0s prec=32 sats=7")
    }

    func testPositionLineWithoutFixGpsOrSats() {
        let now: Int64 = 1_800_000_000_000
        XCTAssertEqual(MeshDiagnostics.positionLine(nodeNum: 0x0012, own: false, origin: "nodeInfo", fixTimeMs: 0,
                                                    gpsTimestampMs: nil, receivedAtMs: now - 125_000, nowMs: now,
                                                    precisionBits: 13, sats: nil),
                       "mesh pos node=0012 own=0 origin=nodeInfo fix=none gps=none rx=125s prec=13")
    }

    /// A NodeDB copy may carry no receive time: `rx=none`, not an age since 1970.
    func testPositionLineWithoutReceiveTime() {
        let now: Int64 = 1_800_000_000_000
        let line = MeshDiagnostics.positionLine(nodeNum: 0x5e95, own: false, origin: "nodeInfo", fixTimeMs: now - 1_000,
                                                gpsTimestampMs: nil, receivedAtMs: 0, nowMs: now, precisionBits: 32, sats: nil)
        XCTAssertEqual(line, "mesh pos node=5e95 own=0 origin=nodeInfo fix=1s gps=none rx=none prec=32")
    }

    /// A node clock ahead of the phone shows as a negative age: F1/F2 read the skew from it.
    func testPositionLineKeepsNegativeAges() {
        let now: Int64 = 1_800_000_000_000
        let line = MeshDiagnostics.positionLine(nodeNum: 0x5e95, own: false, origin: "packet", fixTimeMs: now + 42_000,
                                                gpsTimestampMs: now + 5_000, receivedAtMs: now, nowMs: now,
                                                precisionBits: 32, sats: 0)
        XCTAssertEqual(line, "mesh pos node=5e95 own=0 origin=packet fix=-42s gps=-5s rx=0s prec=32 sats=0")
    }

    func testRestoreLine() {
        XCTAssertEqual(MeshDiagnostics.restoreLine(adopted: true, waitedMs: 1_200), "mesh restore adopted=1 waited=1.2s")
        XCTAssertEqual(MeshDiagnostics.restoreLine(adopted: false, waitedMs: 0), "mesh restore adopted=0 waited=0.0s")
        XCTAssertEqual(MeshDiagnostics.restoreLine(adopted: false, waitedMs: 3_049), "mesh restore adopted=0 waited=3.0s")
    }

    func testRadioClockLine() {
        XCTAssertEqual(MeshDiagnostics.radioClockLine("wait_restart"), "mesh radio_clock result=wait_restart")
        XCTAssertEqual(MeshDiagnostics.radioClockLine("failed"), "mesh radio_clock result=failed")
    }

    /// A gps time of 0 is "no GPS time", like nil, not an age since 1970.
    func testPositionLineGpsZeroIsNone() {
        let now: Int64 = 1_800_000_000_000
        let line = MeshDiagnostics.positionLine(nodeNum: 0x5e95, own: true, origin: "packet", fixTimeMs: now - 1_000,
                                                gpsTimestampMs: 0, receivedAtMs: now, nowMs: now, precisionBits: 32, sats: 5)
        XCTAssertEqual(line, "mesh pos node=5e95 own=1 origin=packet fix=1s gps=none rx=0s prec=32 sats=5")
    }

    func testLogsReconnectRateLimit() {
        for attempt in 1...5 { XCTAssertTrue(MeshDiagnostics.logsReconnect(attempt: attempt), "\(attempt)") }
        for attempt in 6...9 { XCTAssertFalse(MeshDiagnostics.logsReconnect(attempt: attempt), "\(attempt)") }
        XCTAssertTrue(MeshDiagnostics.logsReconnect(attempt: 10))
        XCTAssertFalse(MeshDiagnostics.logsReconnect(attempt: 11))
        XCTAssertTrue(MeshDiagnostics.logsReconnect(attempt: 20))
        XCTAssertTrue(MeshDiagnostics.logsReconnect(attempt: 0))
        XCTAssertTrue(MeshDiagnostics.logsReconnect(attempt: -3))
    }

    func testLogsLinkStateDecisions() {
        typealias D = MeshDiagnostics
        // A first connect (link not down) is logged whatever the state.
        for kind in [D.LinkStateKind.connecting, .handshaking, .reconnecting] {
            XCTAssertTrue(D.logsLinkState(kind, linkDown: false, attempt: 7, lastAttempt: 7), "\(kind)")
        }
        // The first reconnecting after a link down is logged at any attempt.
        XCTAssertTrue(D.logsLinkState(.reconnecting, linkDown: false, attempt: 8, lastAttempt: 0))
        // Attempts 6-9 and their connecting/handshaking lines are silent.
        for n in 6...9 {
            XCTAssertFalse(D.logsLinkState(.reconnecting, linkDown: true, attempt: n, lastAttempt: n - 1), "\(n)")
            XCTAssertFalse(D.logsLinkState(.connecting, linkDown: true, attempt: 0, lastAttempt: n), "\(n)")
            XCTAssertFalse(D.logsLinkState(.handshaking, linkDown: true, attempt: 0, lastAttempt: n), "\(n)")
        }
        // Attempt 10 and its connecting line are logged.
        XCTAssertTrue(D.logsLinkState(.reconnecting, linkDown: true, attempt: 10, lastAttempt: 9))
        XCTAssertTrue(D.logsLinkState(.connecting, linkDown: true, attempt: 0, lastAttempt: 10))
        XCTAssertTrue(D.logsLinkState(.handshaking, linkDown: true, attempt: 0, lastAttempt: 3))
        // Ready and stopped always.
        for down in [true, false] {
            XCTAssertTrue(D.logsLinkState(.ready, linkDown: down, attempt: 0, lastAttempt: 50))
            XCTAssertTrue(D.logsLinkState(.stopped, linkDown: down, attempt: 0, lastAttempt: 50))
        }
    }

    func testDeniedOnErrorNeedsDeniedStatus() {
        XCTAssertFalse(LocationAuth.deniedOnError(isDeniedError: true, isDeniedStatus: false))
        XCTAssertTrue(LocationAuth.deniedOnError(isDeniedError: true, isDeniedStatus: true))
        XCTAssertFalse(LocationAuth.deniedOnError(isDeniedError: false, isDeniedStatus: true))
        XCTAssertFalse(LocationAuth.deniedOnError(isDeniedError: false, isDeniedStatus: false))
    }

    /// Every line is `mesh <word>` then key=value pairs of plain characters (values may hold capitals: origin=nodeInfo), and never carries a coordinate.
    func testEveryLineHasTheSameShape() throws {
        let now: Int64 = 1_800_000_000_000
        var lines: [String] = []
        for attempt in [nil, 0, 3, 40] as [Int?] {
            for down in [nil, -5_000, 0, 37_400] as [Int64?] {
                for state in ["stopped", "connecting", "handshaking", "ready", "reconnecting"] {
                    lines.append(MeshDiagnostics.linkLine(state: state, attempt: attempt, downForMs: down))
                }
            }
        }
        for node in [UInt32(0), 0x5e95, .max] {
            for down in [nil, -2_000, 41_000] as [Int64?] {
                for first in [true, false] { lines.append(MeshDiagnostics.handshakeLine(nodeNum: node, downForMs: down, first: first)) }
            }
            for error in [nil, "transport.disconnected", "a.b.c"] as [String?] {
                lines.append(MeshDiagnostics.noteLine(code: "link_down", nodeNum: node, error: error))
                lines.append(MeshDiagnostics.noteLine(code: "heartbeat_failed", nodeNum: nil, error: error))
            }
            for fix in [0, now - 3_000, now + 42_000] as [Int64] {
                for gps in [nil, 0, now - 1_000, now + 5_000] as [Int64?] {
                    for rx in [0, now, now + 9_000] as [Int64] {
                        for sats in [nil, 0, 7] as [UInt32?] {
                          for origin in ["packet", "replayed", "nodeInfo"] {
                            lines.append(MeshDiagnostics.positionLine(nodeNum: node, own: sats == nil, origin: origin, fixTimeMs: fix,
                                                                      gpsTimestampMs: gps, receivedAtMs: rx, nowMs: now,
                                                                      precisionBits: 13, sats: sats))
                          }
                        }
                    }
                }
            }
        }
        for waited in [Int64(-5), 0, 1_200, 3_049] as [Int64] {
            lines.append(MeshDiagnostics.restoreLine(adopted: waited > 0, waitedMs: waited))
        }
        for outcome in ["wait_restart", "wait_reread", "failed"] { lines.append(MeshDiagnostics.radioClockLine(outcome)) }

        let shape = try NSRegularExpression(pattern: "^mesh [a-z_]+( [a-z_]+=[-0-9a-zA-Z._]+)*$")
        for line in lines {
            let whole = NSRange(line.startIndex..., in: line)
            XCTAssertNotNil(shape.firstMatch(in: line, range: whole), line)
            XCTAssertFalse(line.contains("lat"), line)
            XCTAssertFalse(line.contains("lng"), line)
        }
    }
}
