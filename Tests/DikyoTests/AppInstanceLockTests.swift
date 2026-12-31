import Foundation
import XCTest
@testable import Dikyo

final class AppInstanceLockTests: XCTestCase {
    func testOnlyOneGUIHistoryOwnerAndReleaseOnExit() {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        var owner = AppInstanceLock(directory: directory)
        XCTAssertNotNil(owner)
        XCTAssertNil(AppInstanceLock(directory: directory))
        owner = nil
        XCTAssertNil(owner)
        XCTAssertNotNil(AppInstanceLock(directory: directory))
    }
}
