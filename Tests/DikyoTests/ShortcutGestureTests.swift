import XCTest
@testable import Dikyo

final class ShortcutGestureTests: XCTestCase {
    func testToggleIgnoresRepeatAndRelease() {
        var gesture = ShortcutGesture()
        XCTAssertEqual(gesture.press(id: 1, key: 49, mode: .dictate, behavior: .toggle, canBegin: true, keyDown: true), .toggle(.dictate))
        XCTAssertNil(gesture.press(id: 1, key: 49, mode: .dictate, behavior: .toggle, canBegin: false, keyDown: true))
        XCTAssertNil(gesture.release(id: 1, keyDown: false))
        XCTAssertEqual(gesture.press(id: 1, key: 49, mode: .dictate, behavior: .toggle, canBegin: false, keyDown: true), .toggle(.dictate))
    }

    func testHoldFinishesOnPrimaryReleaseNotModifierChange() {
        var gesture = ShortcutGesture()
        XCTAssertEqual(gesture.press(id: 2, key: 49, mode: .translate, behavior: .hold, canBegin: true, keyDown: true), .begin(.translate))
        XCTAssertNil(gesture.release(id: 2, keyDown: true))
        XCTAssertNil(gesture.press(id: 1, key: 49, mode: .dictate, behavior: .hold, canBegin: false, keyDown: true))
        XCTAssertNil(gesture.release(id: 1, keyDown: false))
        XCTAssertEqual(gesture.release(id: 2, keyDown: false), .end)
        XCTAssertNil(gesture.release(id: 2, keyDown: false))
    }

    func testCancelledOrTimeoutSessionIgnoresLateRelease() {
        var gesture = ShortcutGesture()
        XCTAssertEqual(gesture.press(id: 1, key: 49, mode: .dictate, behavior: .hold, canBegin: true, keyDown: true), .begin(.dictate))
        gesture.sessionEnded()
        XCTAssertNil(gesture.press(id: 1, key: 49, mode: .dictate, behavior: .hold, canBegin: true, keyDown: true))
        XCTAssertNil(gesture.release(id: 1, keyDown: false))
        XCTAssertEqual(gesture.press(id: 1, key: 49, mode: .dictate, behavior: .hold, canBegin: true, keyDown: true), .begin(.dictate))
    }

    func testNoRecordingWhenBusyOrAlreadyReleased() {
        var gesture = ShortcutGesture()
        XCTAssertNil(gesture.press(id: 1, key: 49, mode: .dictate, behavior: .hold, canBegin: true, keyDown: false))
        XCTAssertNil(gesture.release(id: 1, keyDown: false))
        XCTAssertNil(gesture.press(id: 2, key: 50, mode: .dictate, behavior: .hold, canBegin: false, keyDown: true))
        XCTAssertNil(gesture.release(id: 2, keyDown: false))
    }

    func testChangingBehaviorAndRebindingCannotStartWhileHeld() {
        var gesture = ShortcutGesture()
        XCTAssertEqual(gesture.press(id: 1, key: 49, mode: .dictate, behavior: .hold, canBegin: true, keyDown: true), .begin(.dictate))
        XCTAssertEqual(gesture.cancelHold(), .cancel)
        XCTAssertNil(gesture.press(id: 1, key: 49, mode: .dictate, behavior: .toggle, canBegin: true, keyDown: true))
        XCTAssertNil(gesture.reset())
        gesture.suppressPress(id: 4, key: 49)
        XCTAssertNil(gesture.press(id: 4, key: 49, mode: .dictate, behavior: .toggle, canBegin: true, keyDown: true))
        XCTAssertNil(gesture.release(id: 1, keyDown: false))
        XCTAssertNil(gesture.release(id: 4, keyDown: false))
        XCTAssertEqual(gesture.press(id: 4, key: 49, mode: .dictate, behavior: .toggle, canBegin: true, keyDown: true), .toggle(.dictate))
    }

    func testResetCancelsOwnedHoldOnce() {
        var gesture = ShortcutGesture()
        _ = gesture.press(id: 1, key: 49, mode: .dictate, behavior: .hold, canBegin: true, keyDown: true)
        XCTAssertEqual(gesture.reset(), .cancel)
        XCTAssertNil(gesture.reset())
        XCTAssertNil(gesture.release(id: 1, keyDown: false))
        XCTAssertTrue(gesture.pressed.isEmpty)
    }
}
