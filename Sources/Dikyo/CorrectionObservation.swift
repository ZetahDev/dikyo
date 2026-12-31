import Foundation
import CryptoKit

/// The surrounding field is never retained, only the inserted text and hashes
/// that prove the prefix and suffix did not change. A changed anchor ends observation.
struct CorrectionScope {
    private let prefixLength: Int
    private let suffixLength: Int
    private let prefixDigest: SHA256Digest
    private let suffixDigest: SHA256Digest
    let original: String

    static func make(field: String, inserted: String) -> Self? {
        let normalized = field.precomposedStringWithCanonicalMapping
        let original = inserted.precomposedStringWithCanonicalMapping
        guard original.count >= 2, original.count <= 4000, normalized.count <= 50_000,
              let range = normalized.range(of: original),
              normalized.range(of: original, range: range.upperBound..<normalized.endIndex) == nil else { return nil }
        let prefix = normalized[..<range.lowerBound], suffix = normalized[range.upperBound...]
        return .init(prefixLength: prefix.count, suffixLength: suffix.count,
                     prefixDigest: Self.digest(prefix), suffixDigest: Self.digest(suffix), original: original)
    }

    func extract(from field: String) -> String? {
        let normalized = field.precomposedStringWithCanonicalMapping
        guard normalized.count <= 50_000, normalized.count >= prefixLength + suffixLength else { return nil }
        let left = normalized.index(normalized.startIndex, offsetBy: prefixLength)
        let right = normalized.index(normalized.endIndex, offsetBy: -suffixLength)
        guard Self.digest(normalized[..<left]) == prefixDigest,
              Self.digest(normalized[right...]) == suffixDigest else { return nil }
        let fragment = String(normalized[left..<right])
        guard fragment.count <= 4_000 else { return nil }
        return fragment
    }

    private static func digest(_ substring: Substring) -> SHA256Digest { SHA256.hash(data: Data(substring.utf8)) }
}

@MainActor
final class CorrectionObserver {
    private var task: Task<Void, Never>?
    func stop() { task?.cancel(); task = nil }

    func begin(scope: CorrectionScope, target: InsertionTarget, seconds: Int,
               onSuggestion: @escaping (CorrectionSuggestion) -> Void) {
        stop()
        task = Task {
            let deadline = ContinuousClock.now.advanced(by: .seconds(min(max(seconds, 15), 30)))
            var baseline = scope.original, candidate = scope.original
            var changedAt = ContinuousClock.now
            while !Task.isCancelled, ContinuousClock.now < deadline {
                try? await Task.sleep(for: .milliseconds(400))
                guard !Task.isCancelled,
                      let fragment = target.readCorrectionFragment(scope), !fragment.isEmpty else { break }
                if fragment != candidate {
                    candidate = fragment
                    changedAt = .now
                } else if candidate != baseline, changedAt.duration(to: .now) >= .milliseconds(800) {
                    if let suggestion = CorrectionHeuristics.suggestion(original: baseline, revised: candidate) {
                        onSuggestion(suggestion)
                        baseline = candidate
                    } else if CorrectionHeuristics.tokens(baseline).map(\.word) == CorrectionHeuristics.tokens(candidate).map(\.word) {
                        // A punctuation-only edit is not a vocabulary correction.
                        baseline = candidate
                    }
                }
            }
        }
    }

    deinit { task?.cancel() }
}
