import Foundation
import CTinyASR

enum DictationLanguage: String, CaseIterable, Identifiable, Sendable {
    case spanish = "es", english = "en", portuguese = "pt", italian = "it"
    var id: String { rawValue }
    var title: String {
        switch self {
        case .spanish: return "Español"
        case .english: return "English"
        case .portuguese: return "Português"
        case .italian: return "Italiano"
        }
    }
}

enum DictationError: LocalizedError {
    case model(String), decoding(String), audio(String)
    var errorDescription: String? {
        switch self {
        case .model(let message), .decoding(let message), .audio(let message): return message
        }
    }
}

struct RecognizedWord: Decodable, Equatable {
    let text: String
    let join: Bool?
}
enum Transcript {
    static func render(_ words: [RecognizedWord]) -> String {
        var result = ""
        for word in words where !word.text.isEmpty {
            if !result.isEmpty && word.join != true && !word.text.hasPrefix("\n") && !result.hasSuffix("\n") {
                result += " "
            }
            result += word.text
        }
        return result.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

// TinyASR objects are confined to this serial queue, including destruction.
final class Recognizer: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.zetah.dictate.asr", qos: .userInitiated)
    private var model: OpaquePointer?
    private let resources: URL
    init(resources: URL) { self.resources = resources }
    deinit { if let model { tinyasr_free(model) } }

    private func load() throws -> OpaquePointer {
        if let model { return model }
        var error = [CChar](repeating: 0, count: 512)
        let pack = resources.appendingPathComponent("en-es-it-pt.tzf").path
        let vad = resources.appendingPathComponent("silero_vad.onnx").path
        guard let loaded = tinyasr_load_file(pack, vad, &error, error.count) else {
            throw DictationError.model("No se pudo cargar TinyASR: " + String(cString: error))
        }
        tinyasr_set_threads(loaded, 4)
        let paragraph = resources.appendingPathComponent("tinypar.tpar").path
        if FileManager.default.fileExists(atPath: paragraph),
           tinyasr_set_para_file(loaded, paragraph, &error, error.count) != 1 {
            tinyasr_free(loaded)
            throw DictationError.model("No se pudo cargar el formateador: " + String(cString: error))
        }
        model = loaded
        return loaded
    }

    func warm() async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            queue.async { do { _ = try self.load(); continuation.resume() } catch { continuation.resume(throwing: error) } }
        }
    }

    func transcribe(_ pcm: [Float], language: DictationLanguage, vocabulary: String = "") async throws -> String {
        try await withCheckedThrowingContinuation { continuation in
            queue.async {
                do { continuation.resume(returning: try self.decode(pcm, language: language, vocabulary: vocabulary)) }
                catch { continuation.resume(throwing: error) }
            }
        }
    }

    func transcribeSynchronously(_ pcm: [Float], language: DictationLanguage, vocabulary: String = "") throws -> String {
        try queue.sync { try decode(pcm, language: language, vocabulary: vocabulary) }
    }

    private func decode(_ pcm: [Float], language: DictationLanguage, vocabulary: String) throws -> String {
        guard pcm.count >= 1600 else { return "" }
        let model = try load()
        var error = [CChar](repeating: 0, count: 512)
        guard let file = tinyasr_file_new(model, language.rawValue, 4, &error, error.count) else {
            throw DictationError.decoding(String(cString: error))
        }
        defer { tinyasr_file_free(file) }
        if !vocabulary.isEmpty {
            tinyasr_file_set_context(file, vocabulary, nil, nil, 1.5)
        }
        var words: [RecognizedWord] = []
        func drain() throws {
            while let chunk = tinyasr_file_next(file) {
                let data = Data(String(cString: chunk).utf8)
                words.append(contentsOf: try JSONDecoder().decode([RecognizedWord].self, from: data))
            }
        }
        try pcm.withUnsafeBufferPointer { samples in
            guard let base = samples.baseAddress else { return }
            var offset = 0
            while offset < samples.count {
                let count = min(16000 * 4, samples.count - offset)
                tinyasr_file_push(file, base.advanced(by: offset), count)
                try drain()
                offset += count
            }
        }
        tinyasr_file_finish(file)
        try drain()
        return Transcript.render(words)
    }
}
