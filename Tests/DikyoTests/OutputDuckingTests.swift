import XCTest
@testable import Dikyo

final class OutputDuckingTests: XCTestCase {
    private final class FakeOutput: OutputDucking.VolumeAccess {
        let left = OutputDucking.Control(device: 1, uid: "test", selector: 1, element: 1)
        let right = OutputDucking.Control(device: 1, uid: "test", selector: 1, element: 2)
        var values: [OutputDucking.Control: Float] = [:]
        var writes = 0
        var supportsVolume = true
        func outputControls() -> [OutputDucking.Control] { supportsVolume ? [left, right] : [] }
        func read(_ control: OutputDucking.Control) -> Float? { values[control] }
        func write(_ volume: Float, to control: OutputDucking.Control) -> Bool {
            guard values[control] != nil else { return false }
            writes += 1
            values[control] = volume
            return true
        }
    }

    func testDuckAndRestorePreservingChannelBalance() {
        let output = FakeOutput()
        output.values = [output.left: 0.8, output.right: 0.4]
        let duck = OutputDucking(access: output)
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
        let duck = OutputDucking(access: output)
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
        let duck = OutputDucking(access: output)
        duck.begin(fraction: 0.15)
        duck.end()
        XCTAssertEqual(output.writes, 0)
    }

    func testDisconnectedOutputDoesNotAlterNewDevice() {
        let output = FakeOutput()
        output.values = [output.left: 0.6]
        let duck = OutputDucking(access: output)
        duck.begin(fraction: 0.15)
        output.values.removeAll()
        duck.end()
        XCTAssertEqual(output.writes, 1)
    }
}
