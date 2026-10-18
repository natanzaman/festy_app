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
        XCTAssertEqual(MeshDiagnostics.radioClockLine("wait_restart"), "mesh radio_clock wait_restart")
        XCTAssertEqual(MeshDiagnostics.radioClockLine("failed"), "mesh radio_clock failed")
    }

    /// Coordinates never reach the log, whatever the inputs.
    func testNoCoordinatesInAnyLine() {
        let now: Int64 = 1_800_000_000_000
        let lines = [
            MeshDiagnostics.linkLine(state: "reconnecting", attempt: 3, downForMs: 9_000),
            MeshDiagnostics.handshakeLine(nodeNum: 0x5e95, downForMs: 9_000, first: true),
            MeshDiagnostics.noteLine(code: "position_without_fix", nodeNum: 0x5e95, error: "a.b"),
            MeshDiagnostics.positionLine(nodeNum: 0x5e95, own: true, origin: "replayed", fixTimeMs: now - 1, gpsTimestampMs: now,
                                         receivedAtMs: now, nowMs: now, precisionBits: 32, sats: 4),
            MeshDiagnostics.restoreLine(adopted: true, waitedMs: 10),
            MeshDiagnostics.radioClockLine("wait_reread"),
        ]
        for line in lines {
            XCTAssertFalse(line.contains("lat"), line)
            XCTAssertFalse(line.contains("lng"), line)
            XCTAssertTrue(line.hasPrefix("mesh "), line)
        }
    }
}
