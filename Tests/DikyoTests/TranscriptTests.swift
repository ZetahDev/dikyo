import XCTest
@testable import Dikyo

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
    func testVocabularyCorrectionAndBoundaries() {
        let entries = [VocabularyEntry(spokenForm: "Tini A SR", spelling: "TinyASR"),
                       VocabularyEntry(spokenForm: "Tigles", spelling: "Typeless")]
        XCTAssertEqual(VocabularyRules.apply(entries, to: "Uso Tini. A SR y tigles."), "Uso TinyASR y Typeless.")
        XCTAssertEqual(VocabularyRules.apply(entries, to: "TiglesX no cambia."), "TiglesX no cambia.")
        XCTAssertEqual(VocabularyRules.hints(entries), "Typeless, TinyASR")
    }

    func testScopedCorrectionNeverReturnsSurroundingText() {
        let scope = CorrectionScope.make(field: "Previo: uso Tini A SR. Después.", inserted: "uso Tini A SR.")!
        XCTAssertEqual(scope.extract(from: "Previo: uso TinyASR. Después."), "uso TinyASR.")
        XCTAssertNil(scope.extract(from: "Cambié: uso TinyASR. Después."))
        XCTAssertNil(scope.extract(from: "Previo: uso TinyASR. Otra parte."))
        XCTAssertNil(CorrectionScope.make(field: "igual igual", inserted: "igual"))
    }

    func testConservativeCorrectionSuggestion() {
        let suggestion = CorrectionHeuristics.suggestion(original: "Uso Tini. A SR para dictar.", revised: "Uso TinyASR para dictar.")
        XCTAssertEqual(suggestion?.original, "Tini. A SR")
        XCTAssertEqual(suggestion?.corrected, "TinyASR")
        XCTAssertNil(CorrectionHeuristics.suggestion(original: "Uso el motor.", revised: "Uso otro programa."))
        XCTAssertNil(CorrectionHeuristics.suggestion(original: "Hola", revised: "Hola mundo"))
        XCTAssertNil(CorrectionHeuristics.suggestion(original: "Hola mundo", revised: "Hola"))
    }
    @MainActor
    func testVocabularyOnlyPersistsAcceptedSuggestions() async {
        let name = "DikyoVocabularyTests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        let store = VocabularyStore(defaults: defaults)
        let suggestion = CorrectionSuggestion(original: "Tini A SR", corrected: "TinyASR")
        XCTAssertFalse(store.learnCorrections)
        XCTAssertFalse(store.propose(suggestion))
        store.learnCorrections = true
        XCTAssertTrue(store.propose(suggestion))
        XCTAssertTrue(VocabularyStore(defaults: defaults).entries.isEmpty)
        store.accept(suggestion)
        XCTAssertEqual(VocabularyStore(defaults: defaults).entries.first?.spelling, "TinyASR")
        XCTAssertTrue(store.pending.isEmpty)
    }
}
