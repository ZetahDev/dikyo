import XCTest
@testable import Dikyo

final class OutputDuckingTests: XCTestCase {
    private final class FakeJournal: OutputDucking.Journal {
        var records: [OutputDucking.Recovery] = []
        var failNext = false
        var failOnSave: Int?
        var saves = 0
        func load() throws -> [OutputDucking.Recovery] { records }
        func save(_ records: [OutputDucking.Recovery]) throws {
            saves += 1
            if failNext || saves == failOnSave { failNext = false; throw CocoaError(.fileWriteUnknown) }
            self.records = records
        }
    }

    private final class FakeOutput: OutputDucking.VolumeAccess {
        let left = OutputDucking.Control(device: 1, uid: "test", selector: 1, element: 1)
        let right = OutputDucking.Control(device: 1, uid: "test", selector: 1, element: 2)
        var values: [OutputDucking.Control: Float] = [:]
        var writes = 0
        var supportsVolume = true
        var failRestore = false
        var rounding = false
        var beforeWrite: (() -> Void)?
        func outputControls() -> [OutputDucking.Control] { supportsVolume ? [left, right] : [] }
        func read(_ control: OutputDucking.Control) -> Float? { values[control] }
        func write(_ volume: Float, to control: OutputDucking.Control) -> Bool {
            guard values[control] != nil, !(failRestore && volume > 0.15) else { return false }
            beforeWrite?()
            writes += 1
            values[control] = rounding && volume < 0.15 ? 0.1 : volume
            return true
        }
    }

    func testDuckAndRestorePreservingChannelBalance() {
        let output = FakeOutput()
        output.values = [output.left: 0.8, output.right: 0.4]
        let duck = OutputDucking(access: output, journal: FakeJournal())
        duck.begin(fraction: 0.15)
        XCTAssertEqual(output.values[output.left] ?? -1, 0.12, accuracy: 0.00001)
        XCTAssertEqual(output.values[output.right] ?? -1, 0.06, accuracy: 0.00001)
        duck.begin(fraction: 0.15) // no nested volume reduction
        duck.end()
        XCTAssertEqual(output.values[output.left], 0.8)
        XCTAssertEqual(output.values[output.right], 0.4)
        XCTAssertEqual(output.writes, 4)
        duck.end()
        XCTAssertEqual(output.writes, 4)
    }

    func testRespectsManualChangesAndSilentOutput() {
        let output = FakeOutput()
        output.values = [output.left: 0.6, output.right: 0]
        let duck = OutputDucking(access: output, journal: FakeJournal())
        duck.begin(fraction: 0.15)
        output.values[output.left] = 0.3
        duck.end()
        XCTAssertEqual(output.values[output.left], 0.3)
        XCTAssertEqual(output.values[output.right], 0)
        XCTAssertEqual(output.writes, 1)
    }

    func testUnsupportedOutputRemainsUntouched() {
        let output = FakeOutput()
        output.values = [output.left: 0.6]
        output.supportsVolume = false
        let duck = OutputDucking(access: output, journal: FakeJournal())
        duck.begin(fraction: 0.15)
        duck.end()
        XCTAssertEqual(output.writes, 0)
    }

    func testDisconnectedOutputDoesNotAlterNewDevice() {
        let output = FakeOutput()
        output.values = [output.left: 0.6]
        let duck = OutputDucking(access: output, journal: FakeJournal())
        duck.begin(fraction: 0.15)
        output.values.removeAll()
        duck.end()
        XCTAssertEqual(output.writes, 1)
    }
    func testWriteAheadAndCrashRecoveryRequiresChoice() {
        let output = FakeOutput()
        output.values = [output.left: 0.8, output.right: 0]
        let journal = FakeJournal()
        let running = OutputDucking(access: output, journal: journal)
        output.beforeWrite = { XCTAssertEqual(journal.records.count, 1) }
        running.begin(fraction: 0.15)
        output.beforeWrite = nil
        let afterCrash = FakeJournal()
        afterCrash.records = journal.records // simulate persistence across a process death
        let reopened = OutputDucking(access: output, journal: afterCrash)
        XCTAssertTrue(reopened.hasPendingRecovery)
        XCTAssertEqual(output.values[output.left]!, 0.12, accuracy: 0.00001)
        reopened.begin(fraction: 0.15)
        XCTAssertEqual(output.writes, 1)
        XCTAssertTrue(reopened.recover(restore: true))
        XCTAssertEqual(output.values[output.left], 0.8)
        XCTAssertTrue(afterCrash.records.isEmpty)
    }

    func testKeepAndManualAdjustmentAreNotOverwritten() {
        for restore in [false, true] {
            let output = FakeOutput()
            let journal = FakeJournal()
            journal.records = [.init(uid: "test", selector: 1, element: 1, original: 0.8, lowered: 0.12)]
            output.values = [output.left: restore ? 0.44 : 0.12]
            let reopened = OutputDucking(access: output, journal: journal)
            XCTAssertTrue(reopened.recover(restore: restore))
            XCTAssertEqual(output.writes, 0)
            XCTAssertTrue(journal.records.isEmpty)
        }
    }

    func testFailedWriteAheadLeavesOutputAloneAndFailedRestoreRemainsRecoverable() {
        let output = FakeOutput()
        output.values = [output.left: 0.8]
        let journal = FakeJournal()
        let duck = OutputDucking(access: output, journal: journal)
        journal.failNext = true
        duck.begin(fraction: 0.15)
        XCTAssertEqual(output.writes, 0)
        XCTAssertTrue(journal.records.isEmpty)
        duck.begin(fraction: 0.15)
        output.failRestore = true
        duck.end()
        XCTAssertTrue(duck.hasPendingRecovery)
        XCTAssertFalse(duck.recover(restore: true))
        output.failRestore = false
        XCTAssertTrue(duck.recover(restore: true))
        XCTAssertEqual(output.values[output.left], 0.8)
        XCTAssertTrue(journal.records.isEmpty)
    }

    func testUnavailableDeviceRemainsPendingWithoutChangingAnotherDevice() {
        let output = FakeOutput()
        output.values = [output.left: 0.12]
        let journal = FakeJournal()
        journal.records = [.init(uid: "different-device", selector: 1, element: 1, original: 0.8, lowered: 0.12)]
        let reopened = OutputDucking(access: output, journal: journal)
        XCTAssertFalse(reopened.recover(restore: true))
        XCTAssertEqual(output.writes, 0)
        XCTAssertTrue(reopened.hasPendingRecovery)
        XCTAssertTrue(reopened.recover(restore: false))
        XCTAssertTrue(journal.records.isEmpty)
    }
    func testFileJournalRoundTripExclusiveLockAndAtomicReplacement() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let record = OutputDucking.Recovery(uid: "test", selector: 1, element: 1, original: 0.8, lowered: 0.12)
        do {
            let journal = FileVolumeJournal(directory: directory)
            try journal.save([record])
            let second = FileVolumeJournal(directory: directory)
            XCTAssertThrowsError(try second.load())
            XCTAssertThrowsError(try second.save([]))
            XCTAssertEqual(try journal.load(), [record])
        }
        let reopened = FileVolumeJournal(directory: directory)
        XCTAssertEqual(try reopened.load(), [record])
        let rounded = OutputDucking.Recovery(uid: "test", selector: 1, element: 1, original: 0.8, lowered: 0.1)
        try reopened.save([rounded])
        XCTAssertEqual(try reopened.load(), [rounded])
        try reopened.save([])
        XCTAssertTrue(try reopened.load().isEmpty)
    }
    func testRoundedVolumeSurvivesTransientJournalAndRestoreFailure() {
        let output = FakeOutput()
        output.values = [output.left: 0.8]
        output.rounding = true
        output.failRestore = true
        let journal = FakeJournal()
        journal.failOnSave = 2
        let duck = OutputDucking(access: output, journal: journal)
        duck.begin(fraction: 0.15)
        XCTAssertEqual(output.values[output.left], 0.1)
        XCTAssertEqual(journal.records.first?.lowered, 0.1)
        output.failRestore = false
        duck.end()
        XCTAssertEqual(output.values[output.left], 0.8)
        XCTAssertTrue(journal.records.isEmpty)
    }
}
