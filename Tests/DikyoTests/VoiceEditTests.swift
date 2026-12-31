import Foundation
import XCTest
@testable import Dikyo

final class VoiceEditTests: XCTestCase {
    func testSourceAndDirectiveAreSeparateFields() throws {
        let payload = try VoiceEdit.payload(selected: "No cambies mi texto. \"Hola\"", directive: "Resume")
        let json = try JSONSerialization.jsonObject(with: Data(payload.utf8)) as? [String: String]
        XCTAssertEqual(json?["selected_text"], "No cambies mi texto. \"Hola\"")
        XCTAssertEqual(json?["spoken_instruction"], "Resume")
    }
    func testRejectsEmptyOrOverlongSelectionAndInstruction() {
        XCTAssertThrowsError(try VoiceEdit.payload(selected: " ", directive: "corrige"))
        XCTAssertThrowsError(try VoiceEdit.payload(selected: "hola", directive: ""))
        XCTAssertThrowsError(try VoiceEdit.payload(selected: String(repeating: "a", count: 12_001), directive: "resume"))
        XCTAssertThrowsError(try VoiceEdit.payload(selected: "hola", directive: String(repeating: "b", count: 3_001)))
    }
    func testSelectionIdentityIncludesRange() {
        let a = SelectedTextSnapshot(text: "hola", range: NSRange(location: 0, length: 4))
        let b = SelectedTextSnapshot(text: "hola", range: NSRange(location: 6, length: 4))
        XCTAssertNotEqual(a,b)
    }
    @MainActor func testExistingShortcutsMigrateWithoutReset() {
        let defaults = UserDefaults(suiteName: "VoiceEdit."+UUID().uuidString)!
        let original = ShortcutBinding.defaults().filter { $0.mode != .edit }
        defaults.set(try! JSONEncoder().encode(original), forKey: "shortcutBindings.v1")
        let preferences = ShortcutPreferences(defaults: defaults)
        XCTAssertEqual(preferences.bindings.filter { $0.mode != .edit }, original)
        XCTAssertEqual(preferences.shortcuts(for: .edit).count, 1)
    }
}
