import XCTest
@testable import FestyCore

final class MeshConfigEditTests: XCTestCase {
    let all = Set(PremadeCatalogue.starter.all.map(\.code))

    func testNilPremadeShowsEveryLineChecked() {
        let edit = MeshConfigEdit(MeshConfig(premade: nil))
        XCTAssertEqual(edit.premade, all)
        XCTAssertTrue(PremadeCatalogue.starter.all.allSatisfy { edit.isChecked($0.code) })
        XCTAssertEqual(PremadeCatalogue.starter.all.count, 12)
    }

    func testEveryLineCheckedWritesNil() {
        var edit = MeshConfigEdit(MeshConfig(premade: [1, 2]))
        for code in all.subtracting([1, 2]) { edit.toggle(code) }
        XCTAssertNil(edit.config.premade)
    }

    func testSubsetWritesTheCheckedCodes() {
        var edit = MeshConfigEdit(MeshConfig(premade: nil))
        edit.toggle(3)
        XCTAssertEqual(edit.config.premade, all.subtracting([3]))
        edit.toggle(3)
        XCTAssertNil(edit.config.premade)
    }

    func testSaveWritesZeroUpdatedAtAndTheToggles() {
        var edit = MeshConfigEdit(MeshConfig(enabled: true, chat: .quick, relay: true, updatedAt: 99))
        edit.enabled = false
        edit.chat = .full
        edit.relay = false
        XCTAssertEqual(edit.config, MeshConfig(enabled: false, chat: .full, relay: false, premade: nil, updatedAt: 0))
    }

    func testNothingCheckedCannotBeSaved() {
        var edit = MeshConfigEdit(MeshConfig(premade: [5]))
        XCTAssertTrue(edit.canSave)
        edit.toggle(5)
        XCTAssertFalse(edit.canSave)
    }

    func testOnlyUnknownCodesLeftCannotBeSaved() {
        // A code from a newer catalogue is kept but can't be unchecked here, and alone it can't carry the save.
        var edit = MeshConfigEdit(MeshConfig(premade: [4, 900]))
        XCTAssertTrue(edit.canSave)
        edit.toggle(4)
        XCTAssertFalse(edit.canSave)
        XCTAssertEqual(edit.config.premade, [900])
    }

    func testChangedIgnoresUpdatedAtAndAllVersusNil() {
        let current = MeshConfig(enabled: true, chat: .quick, relay: true, premade: nil, updatedAt: 1234)
        var edit = MeshConfigEdit(current)
        XCTAssertFalse(edit.isChanged(from: current))
        // Every code listed explicitly is the same setting as nil.
        XCTAssertFalse(edit.isChanged(from: MeshConfig(premade: all, updatedAt: 5)))
        edit.relay = false
        XCTAssertTrue(edit.isChanged(from: current))
        edit.relay = true
        edit.toggle(1)
        XCTAssertTrue(edit.isChanged(from: current))
        edit.toggle(1)
        XCTAssertFalse(edit.isChanged(from: current))
    }
}

final class MeshKeyScanTests: XCTestCase {
    let a = "festymesh://join?v=1&id=0a1b2c3d&k=AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA&n=Crew"
    let aRenamed = "festymesh://join?v=1&id=0a1b2c3d&k=AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA&n=Other"
    let b = "festymesh://join?v=1&id=ffffffff&k=BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBB&n=Crew"
    let c = "festymesh://join?v=1&id=12345678&k=CCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCC&n=Crew"

    func testNoLocalKeyAdoptsForAnyone() {
        XCTAssertEqual(MeshKeyScan.decide(scanned: a, local: nil, cloud: nil, isOwner: false), .adopt)
        XCTAssertEqual(MeshKeyScan.decide(scanned: a, local: "  ", cloud: aRenamed, isOwner: true), .adopt)
    }

    func testNoLocalKeyRefusesAScanThatIsNotTheKnownCrewKey() {
        XCTAssertEqual(MeshKeyScan.decide(scanned: b, local: nil, cloud: a, isOwner: false), .notCrewKey)
        XCTAssertEqual(MeshKeyScan.decide(scanned: b, local: "", cloud: a, isOwner: true), .notCrewKey)
    }

    func testSameKeyIsAlreadyJoinedEvenRenamed() {
        XCTAssertEqual(MeshKeyScan.decide(scanned: aRenamed, local: a, cloud: a, isOwner: false), .alreadyJoined)
        XCTAssertEqual(MeshKeyScan.decide(scanned: a, local: a, cloud: nil, isOwner: true), .alreadyJoined)
    }

    func testOwnerNeverReplacesByScan() {
        XCTAssertEqual(MeshKeyScan.decide(scanned: b, local: a, cloud: b, isOwner: true), .ownerKeeps)
        XCTAssertEqual(MeshKeyScan.decide(scanned: b, local: a, cloud: nil, isOwner: true), .ownerKeeps)
    }

    func testMemberWithUnknownCloudMustConfirm() {
        XCTAssertEqual(MeshKeyScan.decide(scanned: b, local: a, cloud: nil, isOwner: false), .confirmReplace)
        XCTAssertEqual(MeshKeyScan.decide(scanned: b, local: a, cloud: "", isOwner: false), .confirmReplace)
    }

    func testMemberScanOfTheCrewKeyAdoptsIt() {
        XCTAssertEqual(MeshKeyScan.decide(scanned: b, local: a, cloud: b, isOwner: false), .adopt)
    }

    func testMemberScanOfAThirdKeyIsRefused() {
        XCTAssertEqual(MeshKeyScan.decide(scanned: c, local: a, cloud: b, isOwner: false), .notCrewKey)
    }
}

final class MeshKeyConflictTests: XCTestCase {
    func testOptionsFollowTheCreateOnceRule() {
        XCTAssertEqual(MeshKeyConflict.options(isOwner: false, cloudHasKey: true), [.useCrewKey, .keepMine])
        XCTAssertEqual(MeshKeyConflict.options(isOwner: true, cloudHasKey: true), [.useCrewKey, .keepMine])
        XCTAssertEqual(MeshKeyConflict.options(isOwner: true, cloudHasKey: false), [.keepMine])
        XCTAssertEqual(MeshKeyConflict.options(isOwner: false, cloudHasKey: false), [.keepMine])
        XCTAssertTrue(MeshKeyConflict.ownerMustDeleteFirst(isOwner: true, cloudHasKey: true))
        XCTAssertFalse(MeshKeyConflict.ownerMustDeleteFirst(isOwner: false, cloudHasKey: true))
        XCTAssertFalse(MeshKeyConflict.ownerMustDeleteFirst(isOwner: true, cloudHasKey: false))
    }

    func testShortIdShowsFourHexDigitsAndNothingElse() {
        let a = "festymesh://join?v=1&id=0a1b2c3d&k=AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA&n=Crew"
        XCTAssertEqual(MeshKeyConflict.shortId(a), "0a1b")
        XCTAssertEqual(MeshKeyConflict.shortId("not an invite"), "?")
        XCTAssertEqual(MeshKeyConflict.shortId("festymesh://join?v=1&k=AAAA"), "?")
        XCTAssertEqual(MeshKeyConflict.shortId("festymesh://join?v=1&id=zzzzzzzz&k=AAAA"), "?")
    }
}

final class MeshSaveDeadlineTests: XCTestCase {
    /// An operation that never returns and ignores cancellation, as an SDK write waiting for the server does.
    private final class Stuck: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<Void, Never>?
        func wait() async { await withCheckedContinuation { c in lock.withLock { continuation = c } } }
        func release() { lock.withLock { continuation?.resume(); continuation = nil } }
    }

    func testANeverReturningOperationTimesOut() async throws {
        let stuck = Stuck()
        let start = Date()
        let outcome = try await MeshSaveDeadline.race(seconds: 0.2) { await stuck.wait(); return 1 }
        XCTAssertEqual(outcome, .timedOut)
        XCTAssertLessThan(Date().timeIntervalSince(start), 1)
        stuck.release()
    }

    func testAnOperationThatFinishesFirstWins() async throws {
        let outcome = try await MeshSaveDeadline.race(seconds: 5) { 7 }
        XCTAssertEqual(outcome, .finished(7))
    }

    func testARefusalStillThrows() async {
        struct Refused: Error {}
        do {
            _ = try await MeshSaveDeadline.race(seconds: 5) { () async throws -> Int in throw Refused() }
            XCTFail("expected the refusal")
        } catch {
            XCTAssertTrue(error is Refused)
        }
    }
}
