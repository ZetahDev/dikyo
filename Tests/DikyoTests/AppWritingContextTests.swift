import XCTest
import Foundation
@testable import Dikyo

final class AppWritingContextTests: XCTestCase {
    func testKnownCategoriesAndUnknownDefault() {
        XCTAssertEqual(AppWritingContext.style(for: "  COM.APPLE.MobileSMS ", overrides: [:]), .personalChat)
        XCTAssertEqual(AppWritingContext.style(for: "com.tinyspeck.slackmacgap", overrides: [:]), .workChat)
        XCTAssertEqual(AppWritingContext.style(for: "com.microsoft.Outlook", overrides: [:]), .email)
        XCTAssertEqual(AppWritingContext.style(for: "com.microsoft.VSCode", overrides: [:]), .developer)
        XCTAssertEqual(AppWritingContext.style(for: "com.google.Chrome", overrides: [:]), .general)
        XCTAssertEqual(AppWritingContext.style(for: nil, overrides: [:]), .general)
        XCTAssertNil(AppWritingContext.identifier("/Users/example/private/app"))
    }

    func testOverrideGeneralCanDisableBuiltinAndAddUnknown() {
        let overrides = AppWritingContext.validatedOverrides([
            " COM.APPLE.Mail ": "general",
            "com.example.private": "email",
            "com.example.invalid": "not-a-style",
            "/private/path": "workChat"
        ])
        XCTAssertEqual(overrides.count, 2)
        XCTAssertEqual(AppWritingContext.style(for: "com.apple.mail", overrides: overrides), .general)
        XCTAssertEqual(AppWritingContext.style(for: "com.example.private", overrides: overrides), .email)
        XCTAssertEqual(AppWritingContext.style(for: "com.example.invalid", overrides: overrides), .general)
    }

    func testDisabledDoesNotReadIdentity() {
        var called = false
        let style = AppWritingContext.capture(enabled: false, overrides: [:]) {
            called = true
            return "com.alice.private"
        }
        XCTAssertFalse(called)
        XCTAssertEqual(style, .general)
    }

    func testFixedPromptContainsNoAppIdentityAndStillRejectsChangedNumbers() async throws {
        let privateApp = "com.alice.private"
        let style = AppWritingContext.capture(enabled: true, overrides: [privateApp: .email]) { privateApp }
        let model = LocalTextModel { request in
            switch request.url!.path {
            case "/api/status": return (Data(#"{"cloud":{"disabled":true}}"#.utf8), 200)
            case "/api/tags": return (Data(#"{"models":[{"name":"test:latest","size":99}]}"#.utf8), 200)
            case "/api/chat":
                let body = String(decoding: request.httpBody!, as: UTF8.self)
                XCTAssertFalse(body.contains(privateApp))
                let payload = try JSONSerialization.jsonObject(with: request.httpBody!) as! [String: Any]
                let messages = payload["messages"] as! [[String: String]]
                XCTAssertEqual(messages[0]["content"], LocalTextModel.polishInstruction + "\n" + WritingStyle.email.instruction)
                XCTAssertEqual(messages[1]["content"], "Tengo 30 pesos.")
                return (Data(#"{"message":{"role":"assistant","content":"Tengo 300 pesos."},"done":true,"done_reason":"stop"}"#.utf8), 200)
            default: throw LocalTextError.invalidResponse
            }
        }
        do {
            _ = try await model.polish("Tengo 30 pesos.", model: "test:latest", style: style)
            XCTFail("Must reject changed numbers even with style")
        } catch LocalTextError.invalidResponse { }
    }
}
