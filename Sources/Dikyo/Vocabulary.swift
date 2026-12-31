import Foundation
import SwiftUI

struct VocabularyEntry: Identifiable, Codable, Equatable, Sendable {
    let id: UUID
    let spokenForm: String
    let spelling: String
    let learned: Bool

    init(id: UUID = UUID(), spokenForm: String, spelling: String, learned: Bool = false) {
        self.id = id
        self.spokenForm = spokenForm
        self.spelling = spelling
        self.learned = learned
    }
}

struct CorrectionSuggestion: Identifiable, Equatable {
    let id = UUID()
    let original: String
    let corrected: String
}

enum VocabularyRules {
    /// Preserve word boundaries, accents and surrounding prose. Find all matches
    /// against the original transcript so replacements never cascade.
    static func apply(_ entries: [VocabularyEntry], to text: String) -> String {
        let source = text as NSString
        var replacements: [(NSRange, String)] = []
        for entry in entries.sorted(by: { $0.spokenForm.count > $1.spokenForm.count }) {
            let words = CorrectionHeuristics.tokens(entry.spokenForm).map(\.word)
            guard !words.isEmpty else { continue }
            let term = words.count > 1
                ? words.map(NSRegularExpression.escapedPattern(for:)).joined(separator: "[\\s\\p{P}]+")
                : NSRegularExpression.escapedPattern(for: entry.spokenForm)
            let pattern = "(?<![\\p{L}\\p{M}\\p{N}_])" + term + "(?![\\p{L}\\p{M}\\p{N}_])"
            guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { continue }
            for match in regex.matches(in: text, range: NSRange(location: 0, length: source.length)) {
                guard !replacements.contains(where: { NSIntersectionRange($0.0, match.range).length > 0 }) else { continue }
                replacements.append((match.range, entry.spelling))
            }
        }
        let result = NSMutableString(string: text)
        for (range, spelling) in replacements.sorted(by: { $0.0.location > $1.0.location }) {
            result.replaceCharacters(in: range, with: spelling)
        }
        return result as String
    }

    static func hints(_ entries: [VocabularyEntry]) -> String {
        // Separate named terms with punctuation instead of feeding sentence history.
        var seen = Set<String>()
        return entries.reversed().filter { seen.insert($0.spelling.lowercased()).inserted }
            .prefix(80).map(\.spelling).joined(separator: ", ")
    }
}

enum CorrectionHeuristics {
    struct Token {
        let word: String
        let range: NSRange
    }
    static func tokens(_ text: String) -> [Token] {
        let regex = try! NSRegularExpression(pattern: "[\\p{L}\\p{N}_][\\p{L}\\p{M}\\p{N}_]*")
        let source = text as NSString
        return regex.matches(in: text, range: NSRange(location: 0,length: source.length)).map {
            Token(word: source.substring(with: $0.range), range: $0.range)
        }
    }

    /// Only suggest a short, plausible replacement instead of learning prose
    /// edits, additions, deletions, or whole sentences.
    static func suggestion(original: String, revised: String) -> CorrectionSuggestion? {
        let old = tokens(original), new = tokens(revised)
        guard !old.isEmpty, !new.isEmpty else { return nil }
        var prefix = 0, suffix = 0
        while prefix < min(old.count, new.count), old[prefix].word == new[prefix].word { prefix += 1 }
        while suffix < min(old.count - prefix, new.count - prefix),
              old[old.count - 1 - suffix].word == new[new.count - 1 - suffix].word { suffix += 1 }
        let oldEnd = old.count - suffix, newEnd = new.count - suffix
        guard oldEnd > prefix, newEnd > prefix,
              oldEnd - prefix <= 4, newEnd - prefix <= 4 else { return nil }
        func span(_ list: [Token], _ text: String, _ end: Int) -> String {
            let range = NSUnionRange(list[prefix].range, list[end-1].range)
            return (text as NSString).substring(with: range)
        }
        let from = span(old, original, oldEnd), to = span(new, revised, newEnd)
        guard from != to, from.count <= 64, to.count <= 64,
              !from.contains("\n"), !to.contains("\n") else { return nil }
        let a = normalized(from), b = normalized(to)
        guard a.count >= 2, b.count >= 2 else { return nil }
        let distance = levenshtein(Array(a), Array(b))
        // Allow phonetic misspellings and capitalization without interpreting
        // a semantically different word as a new spelling.
        guard Double(distance) / Double(max(a.count, b.count)) <= 0.5 else { return nil }
        return CorrectionSuggestion(original: from, corrected: to)
    }

    private static func normalized(_ value: String) -> String {
        let fold = value.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
        return String(fold.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) })
    }

    private static func levenshtein(_ a: [Character], _ b: [Character]) -> Int {
        var row = Array(0...b.count)
        for (i, first) in a.enumerated() {
            var next = Array(repeating: 0, count: b.count + 1)
            next[0] = i + 1
            for (j, second) in b.enumerated() {
                next[j + 1] = min(row[j + 1] + 1, next[j] + 1, row[j] + (first == second ? 0 : 1))
            }
            row = next
        }
        return row[b.count]
    }
}

@MainActor
final class VocabularyStore: ObservableObject {
    @Published private(set) var entries: [VocabularyEntry] = []
    @Published private(set) var pending: [CorrectionSuggestion] = []
    @Published var learnCorrections: Bool {
        didSet {
            defaults.set(learnCorrections, forKey: "learnCorrections")
            if !learnCorrections { pending.removeAll(); onDisabled?() }
        }
    }
    @Published var observationSeconds: Int {
        didSet { defaults.set(observationSeconds, forKey: "correctionObservationSeconds") }
    }
    @Published private(set) var message = ""
    var onDisabled: (() -> Void)?
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        learnCorrections = defaults.bool(forKey: "learnCorrections")
        let seconds = defaults.integer(forKey: "correctionObservationSeconds")
        observationSeconds = seconds == 15 ? 15 : 30
        if let saved = defaults.data(forKey: "personalVocabulary.v1"),
           let values = try? JSONDecoder().decode([VocabularyEntry].self, from: saved) { entries = values }
    }

    func propose(_ suggestion: CorrectionSuggestion) -> Bool {
        guard learnCorrections, pending.count < 10,
              !entries.contains(where: { $0.spokenForm.caseInsensitiveCompare(suggestion.original) == .orderedSame && $0.spelling == suggestion.corrected }),
              !pending.contains(where: { $0.original.caseInsensitiveCompare(suggestion.original) == .orderedSame && $0.corrected == suggestion.corrected }) else { return false }
        pending.append(suggestion)
        return true
    }

    func accept(_ suggestion: CorrectionSuggestion) {
        guard learnCorrections, pending.contains(where: { $0.id == suggestion.id }) else { return }
        if add(spelling: suggestion.corrected, alias: suggestion.original, learned: true) { dismiss(suggestion) }
    }

    func dismiss(_ suggestion: CorrectionSuggestion) { pending.removeAll { $0.id == suggestion.id } }

    @discardableResult
    func add(spelling: String, alias: String, learned: Bool = false) -> Bool {
        let heard = alias.trimmingCharacters(in: .whitespacesAndNewlines)
        let spoken = heard.isEmpty ? spelling : alias
        guard let rule = try? PortableDictionary.validatedRule(spokenForm: spoken, spelling: spelling) else {
            message = "Introduce una palabra o frase corta (máximo 64 caracteres)."
            return false
        }
        let entry = VocabularyEntry(spokenForm: rule.spokenForm, spelling: rule.spelling, learned: learned)
        if let i = entries.firstIndex(where: { PortableDictionary.key($0.spokenForm) == PortableDictionary.key(rule.spokenForm) }) {
            entries[i] = entry
        } else {
            guard entries.count < PortableDictionary.maximumEntries else { message = "El diccionario admite hasta 500 entradas."; return false }
            entries.append(entry)
        }
        save()
        message = "Palabra guardada."
        return true
    }

    func importDictionary(from url: URL) {
        do {
            let plan = try PortableDictionary.merge(PortableDictionary.read(from: url), into: entries)
            // Validate completely before committing and keep local entries intact.
            entries = plan.entries
            save()
            message = "Importadas: \(plan.added). Existentes conservadas: \(plan.skipped)."
        } catch {
            message = "No se importó: " + error.localizedDescription
        }
    }

    func exportDictionary(to url: URL) {
        do {
            try PortableDictionary.write(entries, to: url)
            message = "Diccionario exportado (\(entries.count) entradas)."
        } catch {
            message = "No se exportó: " + error.localizedDescription
        }
    }

    func remove(_ entry: VocabularyEntry) { entries.removeAll { $0.id == entry.id }; save() }

    private func save() {
        if let data = try? JSONEncoder().encode(entries) { defaults.set(data, forKey: "personalVocabulary.v1") }
    }
}
