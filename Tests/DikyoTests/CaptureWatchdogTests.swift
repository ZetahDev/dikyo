import XCTest
@testable import Dikyo

final class CaptureWatchdogTests: XCTestCase {
    func testStoppedEngineIsImmediatelyInterrupted() {
        let watchdog = CaptureWatchdog(lastFrame: 100)
        XCTAssertTrue(watchdog.interrupted(engineRunning: false, now: 100.1))
    }

    func testRunningEngineWithoutBuffersTimesOut() {
        let watchdog = CaptureWatchdog(lastFrame: 100)
        XCTAssertFalse(watchdog.interrupted(engineRunning: true, now: 102.9))
        XCTAssertTrue(watchdog.interrupted(engineRunning: true, now: 103))
    }

    func testSilentPCMFramesStillKeepCaptureAlive() {
        var watchdog = CaptureWatchdog(lastFrame: 100)
        watchdog.receivedFrames(at: 102.9)
        XCTAssertFalse(watchdog.interrupted(engineRunning: true, now: 104))
        XCTAssertTrue(watchdog.interrupted(engineRunning: true, now: 106))
    }
}
