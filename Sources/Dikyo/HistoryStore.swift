import Foundation
import SwiftUI

struct HistoryEntry: Codable, Identifiable, Equatable {
    let id: UUID
    let date: Date
    let text: String
}

/// A conservative local filter, not a guarantee that arbitrary sensitive prose is detectable.
enum HistoryPrivacy {
    private static let sensitive = #"(?i)(password|passcode|passwd|contrase(?:ñ|n)a|clave\s+(?:secreta|de\s+acceso)|api[ _-]?key|token\s*(?:de\s+acceso|[:=])|private\s+key|clave\s+privada|\b(?:pin|otp|passphrase|secret|secreto|bearer)\b|c[oó]digo\s+(?:de\s+)?(?:verificaci[oó]n|seguridad)|\b(?:sk|ghp|gho|xox[baprs])[-_][a-z0-9_-]{12,}|\b(?:\d[ -]?){12,19}\b|^\s*\d{4,8}\s*$|\beyJ[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}\b)"#
    static func permitsTransformation(source: String, output: String) -> Bool { permits(source) && permits(output) }
    static func permits(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return !trimmed.isEmpty && text.utf8.count <= 16_384 &&
            text.range(of: sensitive, options: .regularExpression) == nil
    }
}

@MainActor
final class HistoryStore: ObservableObject {
    static let retentions = [1, 7, 30]
    static let maxCount = 200
    static let maxBytes = 1_048_576

    @Published private(set) var enabled: Bool
    @Published private(set) var retentionDays: Int
    @Published private(set) var entries: [HistoryEntry] = []
    @Published private(set) var message: String?
    private let file: URL
    private let defaults: UserDefaults
    private let now: () -> Date
    private var permission = UUID()

    init(file: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Dikyo", isDirectory: true).appendingPathComponent("History", isDirectory: true).appendingPathComponent("history.json"),
        defaults: UserDefaults = .standard, now: @escaping () -> Date = Date.init) {
        self.file = file; self.defaults = defaults; self.now = now
        enabled = defaults.bool(forKey: "historyEnabled")
        let saved = defaults.integer(forKey: "historyRetentionDays")
        retentionDays = Self.retentions.contains(saved) ? saved : 7
        removeStaleTemps()
        if enabled {
            load()
            prune()
        } else {
            clear()
        }
    }

    func setEnabled(_ value: Bool) {
        guard value != enabled else { return }
        permission = UUID()
        enabled = value
        defaults.set(value, forKey: "historyEnabled")
        // Disabling removes all entries, rather than secretly preserving history.
        // Repeat deletion before re-enable in case a previous disk error blocked it.
        clear()
    }

    func setRetention(_ days: Int) {
        guard Self.retentions.contains(days) else { return }
        retentionDays = days
        defaults.set(days, forKey: "historyRetentionDays")
        prune()
    }

    /// Snapshot at start, so enabling history during an existing dictation is not retroactive.
    func begin(safeTarget: Bool) -> UUID? { enabled && safeTarget ? permission : nil }

    func record(_ text: String, permission ticket: UUID?, safeTarget: Bool) {
        guard enabled, ticket == permission, safeTarget, HistoryPrivacy.permits(text) else { return }
        let entry = HistoryEntry(id: UUID(), date: now(), text: text)
        persist(bounded([entry] + entries))
    }

    func search(_ query: String) -> [HistoryEntry] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return entries.filter { term.isEmpty || $0.text.localizedCaseInsensitiveContains(term) }
    }

    func remove(_ id: UUID) { persist(entries.filter { $0.id != id }) }

    func clear() { persist([]); removeStaleTemps() }

    func prune() {
        let next = enabled ? bounded(entries) : []
        if next != entries || message != nil { persist(next); removeStaleTemps() }
    }

    private func bounded(_ input: [HistoryEntry]) -> [HistoryEntry] {
        let cutoff = now().addingTimeInterval(-Double(retentionDays) * 86_400)
        var next = Array(input.filter { $0.date >= cutoff }
            .sorted { $0.date > $1.date }.prefix(Self.maxCount))
        let encoder = JSONEncoder()
        while let data = try? encoder.encode(next), data.count > Self.maxBytes, !next.isEmpty {
            next.removeLast()
        }
        return next
    }

    private func removeStaleTemps() {
        let folder = file.deletingLastPathComponent()
        guard let files = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) else { return }
        for url in files where url.lastPathComponent.hasPrefix(".history-") && url.pathExtension == "tmp" {
            do { try FileManager.default.removeItem(at: url) }
            catch { message = "No se pudieron eliminar los archivos temporales del historial." }
        }
    }

    private func load() {
        let fm = FileManager.default
        guard fm.fileExists(atPath: file.path) else { return }
        do {
            let attributes = try fm.attributesOfItem(atPath: file.path)
            guard (attributes[.size] as? NSNumber)?.intValue ?? Int.max <= Self.maxBytes else {
                throw CocoaError(.fileReadTooLarge)
            }
            let loaded = try JSONDecoder().decode([HistoryEntry].self, from: Data(contentsOf: file))
            entries = loaded.filter { HistoryPrivacy.permits($0.text) }
            if entries != loaded { persist(entries) }
        } catch {
            // An invalid history is not loaded, and is removed rather than kept indefinitely.
            clear()
            message = "No se pudo leer el historial anterior."
        }
    }

    private func persist(_ next: [HistoryEntry]) {
        let fm = FileManager.default
        do {
            if next.isEmpty {
                if fm.fileExists(atPath: file.path) { try fm.removeItem(at: file) }
            } else {
                let folder = file.deletingLastPathComponent()
                try fm.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                // Write only inside application data with user-only permissions.
                let data = try JSONEncoder().encode(next)
                guard data.count <= Self.maxBytes else { throw CocoaError(.fileWriteOutOfSpace) }
                let temp = folder.appendingPathComponent(".history-\(UUID().uuidString).tmp")
                defer { try? fm.removeItem(at: temp) }
                guard fm.createFile(atPath: temp.path, contents: data, attributes: [.posixPermissions: 0o600]) else {
                    throw CocoaError(.fileWriteUnknown)
                }
                if fm.fileExists(atPath: file.path) {
                    _ = try fm.replaceItemAt(file, withItemAt: temp, options: [.usingNewMetadataOnly])
                } else {
                    try fm.moveItem(at: temp, to: file)
                }
            }
            entries = next
            message = nil
        } catch {
            entries = next
            message = "No se pudo actualizar el historial en disco. Comprueba los permisos y vuelve a intentarlo."
        }
    }
}
