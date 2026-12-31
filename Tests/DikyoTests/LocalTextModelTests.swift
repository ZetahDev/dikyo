import XCTest
import Foundation
@testable import Dikyo

final class LocalTextModelTests: XCTestCase {
    func testPolishingCannotRemoveHistoryPrivacyExclusion() {
        XCTAssertFalse(HistoryPrivacy.permitsTransformation(source: "Mi contraseña es una palabra", output: "Una palabra"))
        XCTAssertFalse(HistoryPrivacy.permitsTransformation(source: "Una palabra", output: "Mi contraseña es una palabra"))
        XCTAssertTrue(HistoryPrivacy.permitsTransformation(source: "eh, hola", output: "Hola"))
    }
    func testLightCleanupDoesNotRewriteFacts() {
        XCTAssertEqual(LightPolish.apply("Eh, mmm, TinyASR usa 16 kHz."), "TinyASR usa 16 kHz.")
        XCTAssertEqual(LightPolish.apply("Dijo «eh» y después habló."), "Dijo «eh» y después habló.")
        XCTAssertEqual(LightPolish.apply("mmm"), "mmm")
        XCTAssertFalse(LocalTextModel.acceptablePolish(original: "Tengo 30 pesos.", candidate: "Tengo 300 pesos."))
        XCTAssertFalse(LocalTextModel.acceptablePolish(original: "Saldo -30.", candidate: "Saldo 30."))
        XCTAssertFalse(LocalTextModel.acceptablePolish(original: "Saldo +30.", candidate: "Saldo -30."))
        XCTAssertFalse(LocalTextModel.acceptablePolish(original: "Saldo − 30.", candidate: "Saldo 30."))
        XCTAssertTrue(LocalTextModel.acceptablePolish(original: "Saldo -30.", candidate: "El saldo es -30."))
    }

    func testCloudDisabledGatePreventsSendingText() async {
        var paths: [String] = []
        let model = LocalTextModel { req in
            paths.append(req.url!.path)
            return (Data(#"{"cloud":{"disabled":false}}"#.utf8), 200)
        }
        do {
            _ = try await model.polish("Texto privado", model: "test:latest")
            XCTFail("Cloud enabled should fail")
        } catch { XCTAssertEqual(paths, ["/api/status"]) }
    }

    func testRejectsRemoteModelsBeforeChat() async throws {
        var paths: [String] = []
        let model = LocalTextModel { req in
            paths.append(req.url!.path)
            switch req.url!.path {
            case "/api/status": return (Data(#"{"cloud":{"disabled":true}}"#.utf8), 200)
            case "/api/tags": return (Data(#"{"models":[{"name":"remote:latest","size":42,"remote_host":"https://example.com"},{"name":"foo:cloud","size":42},{"name":"good:latest","size":42}]}"#.utf8), 200)
            default: XCTFail("No chat should be sent"); throw LocalTextError.invalidModel
            }
        }
        let available = try await model.availableModels()
        XCTAssertEqual(available, ["good:latest"])
        do { _ = try await model.transform("private", instruction: "edit", model: "remote:latest"); XCTFail("remote model") }
        catch { XCTAssertFalse(paths.contains("/api/chat")) }
    }

    func testLocalPolishSeparatesInstructionFromText() async throws {
        let client = LocalTextModel { req in
            XCTAssertEqual(req.url?.host, "127.0.0.1")
            switch req.url!.path {
            case "/api/status": return (Data(#"{"cloud":{"disabled":true}}"#.utf8), 200)
            case "/api/tags": return (Data(#"{"models":[{"name":"test:latest","size":99}]}"#.utf8), 200)
            case "/api/chat":
                let payload = try JSONSerialization.jsonObject(with: req.httpBody!) as! [String: Any]
                let messages = payload["messages"] as! [[String: String]]
                XCTAssertEqual(messages.first?["role"], "system")
                XCTAssertEqual(messages.last?["content"], "Eh, tengo 30 pesos")
                XCTAssertEqual(payload["stream"] as? Bool, false)
                return (Data(#"{"message":{"role":"assistant","content":"Tengo 30 pesos."},"done":true,"done_reason":"stop"}"#.utf8), 200)
            default: XCTFail("Unexpected path"); throw LocalTextError.invalidResponse
            }
        }
        let result = try await client.polish("Eh, tengo 30 pesos", model: "test:latest")
        XCTAssertEqual(result, "Tengo 30 pesos.")
    }
}
