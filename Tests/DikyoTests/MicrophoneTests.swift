import XCTest
@testable import Dikyo

final class MicrophoneTests: XCTestCase {
    func testMeterLevelFromRMS() {
        XCTAssertEqual(MicrophoneMeter.level(sumSquares: 0, count: 100), 0)
        XCTAssertEqual(MicrophoneMeter.level(sumSquares: 1, count: 100), 2.0 / 3, accuracy: 0.00001)
        XCTAssertEqual(MicrophoneMeter.level(sumSquares: 100, count: 100), 1)
        XCTAssertEqual(MicrophoneMeter.level(sumSquares: .infinity, count: 100), 0)
        XCTAssertEqual(MicrophoneMeter.level(sumSquares: 1, count: 0), 0)
        XCTAssertEqual(MicrophoneMeter.level(sumSquares: 10000, count: 100), 1)
    }

    func testSelectionUsesStableIDAndDoesNotFallBackOnDisconnection() throws {
        let first = MicrophoneDevice(id: "usb-a", name: "USB Mic", deviceID: 8)
        let replacement = MicrophoneDevice(id: "usb-b", name: "USB Mic", deviceID: 8)
        let moved = MicrophoneDevice(id: "usb-a", name: "USB Mic", deviceID: 12)
        XCTAssertNil(try MicrophoneDevices.resolve("", in: []))
        XCTAssertEqual(try MicrophoneDevices.resolve("usb-a", in: [first]), 8)
        XCTAssertEqual(try MicrophoneDevices.resolve("usb-a", in: [replacement, moved]), 12)
        XCTAssertThrowsError(try MicrophoneDevices.resolve("usb-a", in: [replacement]))
    }

    func testPermissionContinuationIsInvalidatedWhenPreviewStops() {
        let request = UUID()
        XCTAssertTrue(MicrophonePreviewPolicy.acceptsAuthorization(state: .requesting, generation: request, token: request))
        XCTAssertFalse(MicrophonePreviewPolicy.acceptsAuthorization(state: .idle, generation: UUID(), token: request))
        XCTAssertFalse(MicrophonePreviewPolicy.acceptsAuthorization(state: .requesting, generation: UUID(), token: request))
        XCTAssertFalse(MicrophonePreviewPolicy.acceptsAuthorization(state: .listening, generation: request, token: request))
    }

    func testPreviewIsExclusiveAndBounded() {
        XCTAssertTrue(MicrophonePreviewPolicy.mayStart(preview: .idle, dictationIdle: true))
        XCTAssertFalse(MicrophonePreviewPolicy.mayStart(preview: .idle, dictationIdle: false))
        for state in [MicrophonePreviewState.requesting, .listening, .stopping] {
            XCTAssertFalse(MicrophonePreviewPolicy.mayStart(preview: state, dictationIdle: true))
        }
        XCTAssertFalse(MicrophonePreviewPolicy.expired(start: 1, now: 30.99))
        XCTAssertTrue(MicrophonePreviewPolicy.expired(start: 1, now: 31))
    }
}
