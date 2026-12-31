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
    func testCJKPayloadStaysWithinTransportBudget() throws {
        XCTAssertLessThanOrEqual(try VoiceEdit.payload(selected: String(repeating: "汉", count: 4_000), directive: "resume").utf8.count, 24_000)
    }
    func testReplacementUsesExactSelectionInsteadOfOccurrenceCount() {
        let before = PasteSnapshot(value: "hello world! hello", characterCount: nil)
        let selection = SelectedTextSnapshot(text: "hello world", range: NSRange(location: 0, length: 11))
        let expected = PasteSnapshot.replacing(before: before, selection: selection, with: "hello")
        XCTAssertEqual(expected, "hello! hello")
        XCTAssertTrue(PasteSnapshot.confirmsReplacement(expected: expected!, after: .init(value: "hello! hello", characterCount: nil)))
        XCTAssertFalse(PasteSnapshot.confirmsReplacement(expected: expected!, after: .init(value: "hello world! hello", characterCount: nil)))
        XCTAssertNil(PasteSnapshot.replacing(before: before, selection: .init(text: "wrong", range: NSRange(location: 0, length: 5)), with: "hi"))
    }
    func testEditKeepsModelBoundaryWhitespace() async throws {
        let model = LocalTextModel { req in
            switch req.url!.path {
            case "/api/status": return (Data(#"{"cloud":{"disabled":true}}"#.utf8), 200)
            case "/api/tags": return (Data(#"{"models":[{"name":"test","size":1}]}"#.utf8), 200)
            case "/api/chat": return (Data(#"{"message":{"role":"assistant","content":"Hola mundo\n"},"done":true}"#.utf8), 200)
            default: throw LocalTextError.invalidResponse
            }
        }
        let raw = try await model.transform("Hola mundo\n", instruction: VoiceEdit.instruction, model: "test", preserveWhitespace: true)
        XCTAssertEqual(raw, "Hola mundo\n")
        let polished = try await model.transform("Hola mundo\n", instruction: "polish", model: "test")
        XCTAssertEqual(polished, "Hola mundo")
    }
    func testSelectionIdentityIncludesRange() {
        let a = SelectedTextSnapshot(text: "hola", range: NSRange(location: 0, length: 4))
        let b = SelectedTextSnapshot(text: "hola", range: NSRange(location: 6, length: 4))
        XCTAssertNotEqual(a,b)
    }
    @MainActor func testClearDiscardsPendingEditAndNotifiesOverlay() {
        let controller = DictationController(resources: URL(fileURLWithPath: NSTemporaryDirectory()))
        let selection = SelectedTextSnapshot(text: "hola mundo", range: NSRange(location: 0, length: 10))
        controller.presentEditPreview(.init(target: .init(pid: 0, element: nil), selection: selection, result: "Hola"))
        XCTAssertNotNil(controller.editPreview)
        XCTAssertEqual(controller.lastText, "Hola")
        var notified = false
        controller.onPhaseChange = { phase in notified = phase == .idle }
        controller.clear()
        XCTAssertNil(controller.editPreview)
        XCTAssertEqual(controller.lastText, "")
        XCTAssertTrue(notified)
        controller.applyEdit()
        XCTAssertEqual(controller.phase, .idle)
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
