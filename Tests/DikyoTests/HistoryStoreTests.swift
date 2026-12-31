import Foundation
import XCTest
@testable import Dikyo

final class HistoryStoreTests: XCTestCase {
    @MainActor
    func testOptInAndProtection() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let suite = "history-test-\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let file = root.appendingPathComponent("history.json")
        let history = HistoryStore(file: file, defaults: defaults)
        XCTAssertFalse(history.enabled)
        XCTAssertNil(history.begin(safeTarget: true))
        history.record("Hola mundo", permission: nil, safeTarget: true)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        history.setEnabled(true)
        let ticket = history.begin(safeTarget: true)
        XCTAssertNil(history.begin(safeTarget: false))
        history.record("Hola protegido", permission: ticket, safeTarget: false)
        history.record("Mi contraseña es secreta", permission: ticket, safeTarget: true)
        history.record("", permission: ticket, safeTarget: true)
        history.record("Código OTP 123456", permission: ticket, safeTarget: true)
        history.record("123456", permission: ticket, safeTarget: true)
        XCTAssertTrue(history.entries.isEmpty)
        history.record("Hola mundo", permission: ticket, safeTarget: true)
        XCTAssertEqual(history.entries.map(\.text), ["Hola mundo"])
        let attrs = try FileManager.default.attributesOfItem(atPath: file.path)
        XCTAssertEqual(attrs[.posixPermissions] as? NSNumber, 0o600)
        XCTAssertEqual(HistoryStore(file: file, defaults: defaults).entries.count, 1)
        history.setEnabled(false)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        history.setEnabled(true)
        history.record("Consentimiento anterior", permission: ticket, safeTarget: true)
        XCTAssertTrue(history.entries.isEmpty)
    }

    @MainActor
    func testRetentionSearchAndDelete() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let suite = "history-test-\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let file = root.appendingPathComponent("history.json")
        var now = Date(timeIntervalSince1970: 100000)
        let history = HistoryStore(file: file, defaults: defaults, now: { now })
        history.setEnabled(true)
        history.setRetention(1)
        let ticket = history.begin(safeTarget: true)
        history.record("Abrir reunión", permission: ticket, safeTarget: true)
        now.addTimeInterval(43_200)
        history.record("Cerrar REUNIÓN", permission: ticket, safeTarget: true)
        XCTAssertEqual(history.search("reunión").count, 2)
        now.addTimeInterval(43_201)
        history.prune()
        XCTAssertEqual(history.entries.map(\.text), ["Cerrar REUNIÓN"])
        history.remove(try XCTUnwrap(history.entries.first?.id))
        XCTAssertEqual(history.entries.count, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
    }

    @MainActor
    func testCapsAndMalformedFile() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let suite = "history-test-\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let file = root.appendingPathComponent("history.json")
        let history = HistoryStore(file: file, defaults: defaults)
        history.setEnabled(true)
        let ticket = history.begin(safeTarget: true)
        history.record(String(repeating: "a", count: 16_385), permission: ticket, safeTarget: true)
        XCTAssertTrue(history.entries.isEmpty)
        for _ in 0..<205 { history.record("dictado", permission: ticket, safeTarget: true) }
        XCTAssertEqual(history.entries.count, 200)
        history.clear()
        for _ in 0..<100 { history.record(String(repeating: "a", count: 12_000), permission: ticket, safeTarget: true) }
        XCTAssertLessThan(history.entries.count, 100)
        XCTAssertLessThanOrEqual(try Data(contentsOf: file).count, HistoryStore.maxBytes)
        history.clear()
        try Data("inválido".utf8).write(to: file)
        let reloaded = HistoryStore(file: file, defaults: defaults)
        XCTAssertTrue(reloaded.entries.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
    }
}
