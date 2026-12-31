import XCTest
@testable import Dikyo

final class PortableDictionaryTests: XCTestCase {
    private func fixture(_ name: String) throws -> Data {
        try Data(contentsOf: URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures").appendingPathComponent(name))
    }

    func testSharedFixtureAndRoundTrip() throws {
        let fixture = try PortableDictionary.decode(fixture("dictionary-v1.json"))
        XCTAssertEqual(fixture.count, 7)
        XCTAssertEqual(fixture[0].spelling, "TinyASR")
        XCTAssertEqual(fixture[2].spelling, "C++")
        XCTAssertEqual(fixture[4].spelling, "Hola ☀️")
        XCTAssertEqual(fixture[5].spelling, "𝐀𝐈")
        XCTAssertEqual(fixture[6].spokenForm, "𝐀𝐈")
        let rules = try PortableDictionary.merge(fixture, into: []).entries
        XCTAssertEqual(VocabularyRules.apply(rules, to: "bold AI y 𝐀𝐈 y X𝐀𝐈X y 𝐁𝐀𝐈"), "𝐀𝐈 y AI y X𝐀𝐈X y 𝐁𝐀𝐈")
        let existing = VocabularyEntry(spokenForm: "TINI A SR", spelling: "Mi palabra", learned: true)
        let plan = try PortableDictionary.merge(fixture, into: [existing])
        XCTAssertEqual(plan.added, 6)
        XCTAssertEqual(plan.skipped, 1)
        XCTAssertEqual(plan.entries.first, existing)
        XCTAssertFalse(plan.entries[1].learned)
        let bytes = try PortableDictionary.encode(plan.entries)
        let reloaded = try PortableDictionary.decode(bytes)
        XCTAssertEqual(reloaded.map(\.spelling), plan.entries.map(\.spelling))
        let keys = try XCTUnwrap(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        XCTAssertEqual(Set(keys.keys), ["format", "version", "entries"])
        let objects = try XCTUnwrap(keys["entries"] as? [[String: Any]])
        XCTAssertTrue(objects.allSatisfy { Set($0.keys) == ["spokenForm", "spelling"] })
        XCTAssertEqual(try PortableDictionary.merge(reloaded, into: plan.entries).added, 0)
    }

    func testRejectsInvalidSharedFixtures() throws {
        for name in ["dictionary-duplicate.json", "dictionary-duplicate-greek.json", "dictionary-invalid-version.json", "dictionary-invalid-entry.json"] {
            XCTAssertThrowsError(try PortableDictionary.decode(fixture(name)), name)
        }
        XCTAssertEqual(PortableDictionary.key("ᾀ"), PortableDictionary.key("ᾈ"))
        XCTAssertEqual(PortableDictionary.key("ᾀ"), "ᾈ")
        XCTAssertEqual(PortableDictionary.key("ß"), "ß")
        XCTAssertThrowsError(try PortableDictionary.decode(Data("{".utf8)))
        XCTAssertThrowsError(try PortableDictionary.decode(Data(count: PortableDictionary.maximumBytes + 1)))
        XCTAssertThrowsError(try PortableDictionary.validatedRule(spokenForm: "hola", spelling: String(repeating: "a", count: 65)))
        XCTAssertThrowsError(try PortableDictionary.validatedRule(spokenForm: "   ", spelling: "hola"))
        XCTAssertThrowsError(try PortableDictionary.validatedRule(spokenForm: "hola", spelling: "hola\u{2028}mundo"))
    }

    func testCapacityDoesNotPartiallyImport() throws {
        let existing = (0..<500).map { VocabularyEntry(spokenForm: "T\($0)", spelling: "T\($0)") }
        XCTAssertThrowsError(try PortableDictionary.merge([.init(spokenForm: "extra", spelling: "extra")], into: existing))
        XCTAssertEqual(existing.count, 500)
        let duplicates = try PortableDictionary.merge([.init(spokenForm: "t0", spelling: "replacement")], into: existing)
        XCTAssertEqual(duplicates.entries, existing)
        XCTAssertEqual(duplicates.skipped, 1)
    }

    @MainActor
    func testStoreFileImportPersistsWithoutChangingSettings() throws {
        let suite = "DikyoPortableTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = VocabularyStore(defaults: defaults)
        store.learnCorrections = true
        store.observationSeconds = 15
        XCTAssertTrue(store.add(spelling: "Mi palabra", alias: "Tini A SR", learned: true))
        let original = store.entries
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let bad = folder.appendingPathComponent("bad.json")
        try fixture("dictionary-invalid-entry.json").write(to: bad)
        store.importDictionary(from: bad)
        XCTAssertEqual(store.entries, original)
        let valid = folder.appendingPathComponent("valid.json")
        try fixture("dictionary-v1.json").write(to: valid)
        store.importDictionary(from: valid)
        XCTAssertEqual(store.entries.count, 7)
        XCTAssertEqual(store.entries[0], original[0])
        let reloaded = VocabularyStore(defaults: defaults)
        XCTAssertEqual(reloaded.entries, store.entries)
        XCTAssertTrue(reloaded.learnCorrections)
        XCTAssertEqual(reloaded.observationSeconds, 15)
        let exported = folder.appendingPathComponent("export.json")
        store.exportDictionary(to: exported)
        XCTAssertEqual(try PortableDictionary.read(from: exported).count, 7)
    }
}
