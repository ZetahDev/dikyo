import Foundation

/// File format shared by the native macOS and Windows clients. It contains only
/// authored/approved dictionary rules, not settings, IDs, or usage history.
enum PortableDictionary {
    static let format = "dikyo.dictionary"
    static let version = 1
    static let maximumEntries = 500
    static let maximumBytes = 1_048_576

    struct Rule: Codable, Equatable {
        let spokenForm: String
        let spelling: String
    }

    struct Merge {
        let entries: [VocabularyEntry]
        let added: Int
        let skipped: Int
    }

    private struct Document: Codable {
        let format: String
        let version: Int
        let entries: [Rule]
    }

    enum Failure: LocalizedError {
        case tooLarge, invalidFormat, invalidEntry, duplicate, capacity

        var errorDescription: String? {
            switch self {
            case .tooLarge: return "El archivo del diccionario supera 1 MiB."
            case .invalidFormat: return "El archivo no es un diccionario Dikyo compatible (versión 1)."
            case .invalidEntry: return "Hay una palabra o frase inválida. Usa hasta 64 caracteres y no incluyas saltos de línea."
            case .duplicate: return "El archivo contiene formas reconocidas duplicadas."
            case .capacity: return "El diccionario admite hasta 500 entradas."
            }
        }
    }

    /// NFC plus a simple uppercase mapping per Unicode scalar (no expansions).
    /// Accents are intentionally significant.
    static func key(_ value: String) -> String {
        let normalized = value.precomposedStringWithCanonicalMapping
        let mapped = normalized.unicodeScalars.map { scalar -> String in
            let upper = String(scalar).uppercased()
            return upper.unicodeScalars.count == 1 ? upper : String(scalar)
        }.joined()
        return mapped.precomposedStringWithCanonicalMapping
    }

    static func validatedRule(spokenForm: String, spelling: String) throws -> Rule {
        func term(_ value: String) throws -> String {
            guard !value.unicodeScalars.contains(where: {
                $0.value < 32 || (127...159).contains($0.value) || $0.value == 0x2028 || $0.value == 0x2029
            }) else { throw Failure.invalidEntry }
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines).precomposedStringWithCanonicalMapping
            guard trimmed.count <= 64, trimmed.utf16.count <= 256,
                  trimmed.unicodeScalars.contains(where: isWordStart) else { throw Failure.invalidEntry }
            return trimmed
        }
        return try Rule(spokenForm: term(spokenForm), spelling: term(spelling))
    }

    /// Work in Unicode scalars, not UTF-16 units, so supplementary-plane
    /// letters and numbers are accepted consistently by both clients.
    private static func isWordStart(_ scalar: UnicodeScalar) -> Bool {
        if scalar == "_" { return true }
        switch scalar.properties.generalCategory {
        case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter,
             .decimalNumber, .letterNumber, .otherNumber:
            return true
        default:
            return false
        }
    }

    private static func validated(_ rules: [Rule]) throws -> [Rule] {
        guard rules.count <= maximumEntries else { throw Failure.capacity }
        var seen = Set<String>()
        return try rules.map {
            let rule = try validatedRule(spokenForm: $0.spokenForm, spelling: $0.spelling)
            guard seen.insert(key(rule.spokenForm)).inserted else { throw Failure.duplicate }
            return rule
        }
    }

    static func decode(_ bytes: Data) throws -> [Rule] {
        guard bytes.count <= maximumBytes else { throw Failure.tooLarge }
        guard let document = try? JSONDecoder().decode(Document.self, from: bytes),
              document.format == format, document.version == version else { throw Failure.invalidFormat }
        return try validated(document.entries)
    }

    static func encode(_ entries: [VocabularyEntry]) throws -> Data {
        let rules = try validated(entries.map { Rule(spokenForm: $0.spokenForm, spelling: $0.spelling) })
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(Document(format: format, version: version, entries: rules))
        guard data.count <= maximumBytes else { throw Failure.tooLarge }
        return data
    }

    /// Never changes local entries or their IDs/learned provenance. Duplicates
    /// against the local dictionary are skipped, even if their spelling differs.
    static func merge(_ imported: [Rule], into existing: [VocabularyEntry]) throws -> Merge {
        let rules = try validated(imported)
        var seen = Set(existing.map { key($0.spokenForm) })
        var additions: [VocabularyEntry] = []
        for rule in rules where seen.insert(key(rule.spokenForm)).inserted {
            additions.append(VocabularyEntry(spokenForm: rule.spokenForm, spelling: rule.spelling))
        }
        guard existing.count + additions.count <= maximumEntries else { throw Failure.capacity }
        return Merge(entries: existing + additions, added: additions.count, skipped: rules.count - additions.count)
    }

    static func read(from url: URL) throws -> [Rule] {
        guard try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
            throw Failure.invalidFormat
        }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        // Bound the actual read, not just a metadata size check.
        let bytes = try handle.read(upToCount: maximumBytes + 1) ?? Data()
        return try decode(bytes)
    }

    static func write(_ entries: [VocabularyEntry], to url: URL) throws {
        try encode(entries).write(to: url, options: .atomic)
    }
}
