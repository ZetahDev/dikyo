import XCTest
@testable import ZetahDictate

final class TranscriptTests: XCTestCase {
    func testWordsAndPunctuation() {
        XCTAssertEqual(Transcript.render([.init(text: "Hola", join: nil), .init(text: ",", join: true), .init(text: "mundo.", join: nil)]), "Hola, mundo.")
    }
    func testParagraphs() {
        XCTAssertEqual(Transcript.render([.init(text: "Uno.", join: nil), .init(text: "\n\n", join: true), .init(text: "Dos.", join: nil)]), "Uno.\n\nDos.")
    }
    func testSilence() { XCTAssertEqual(Transcript.render([]), "") }
    func testResampling() throws {
        let recording = Recording(samples: Array(repeating: 0.1, count: 48000), sampleRate: 48000)
        let samples = try recording.pcm16k()
        XCTAssertEqual(samples.count, 16000, accuracy: 64)
    }
    func testPasteConfirmationRequiresObservedChange() {
        let empty = PasteSnapshot(value: "", characterCount: 0)
        let inserted = PasteSnapshot(value: "Hola mundo", characterCount: 10)
        XCTAssertTrue(PasteSnapshot.confirmsInsertion(before: empty, after: inserted, transcript: "Hola mundo"))
        XCTAssertFalse(PasteSnapshot.confirmsInsertion(before: empty, after: empty, transcript: "Hola mundo"))
        XCTAssertFalse(PasteSnapshot.confirmsInsertion(before: inserted, after: inserted, transcript: "Hola mundo"))
        XCTAssertFalse(PasteSnapshot.confirmsInsertion(before: empty, after: PasteSnapshot(value: nil, characterCount: 10), transcript: "Hola mundo"))
    }
    func testTranslationTargetNeverMatchesSource() {
        XCTAssertEqual(OutputLanguage.translationTarget(source: .spanish, preferred: .original), .english)
        XCTAssertEqual(OutputLanguage.translationTarget(source: .english, preferred: .english), .spanish)
        XCTAssertEqual(OutputLanguage.translationTarget(source: .portuguese, preferred: .spanish), .spanish)
        XCTAssertNotEqual(DictationMode.dictate.modifiers, DictationMode.translate.modifiers)
    }
    func testShortcutPreferencesValidation() {
        let defaults = ShortcutBinding.defaults()
        XCTAssertNil(ShortcutBinding.validate(defaults))
        XCTAssertNotNil(ShortcutBinding.validate([defaults[0]]))
        let duplicate = ShortcutBinding(id: UUID(), mode: .translate, keyCode: defaults[0].keyCode, modifiers: defaults[0].modifiers, keyLabel: "Espacio")
        XCTAssertNotNil(ShortcutBinding.validate(defaults + [duplicate]))
        let validExtra = ShortcutBinding(id: UUID(), mode: .dictate, keyCode: 12, modifiers: defaults[0].modifiers, keyLabel: "Q")
        XCTAssertNil(ShortcutBinding.validate(defaults + [validExtra]))
        let decoded = try? JSONDecoder().decode([ShortcutBinding].self, from: JSONEncoder().encode(defaults))
        XCTAssertEqual(decoded, defaults)
    }
}
