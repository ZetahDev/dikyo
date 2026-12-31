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
}
