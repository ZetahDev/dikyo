import AppKit
import Foundation

enum WritingStyle: String, CaseIterable, Identifiable {
    case general, personalChat, workChat, email, developer
    var id: String { rawValue }

    var title: String {
        switch self {
        case .general: return "General (sin estilo adicional)"
        case .personalChat: return "Chat personal"
        case .workChat: return "Chat de trabajo"
        case .email: return "Correo"
        case .developer: return "Desarrollo"
        }
    }

    /// Fixed instructions only. No app identifiers, names, or ambient context enter the prompt.
    var instruction: String {
        switch self {
        case .general: return ""
        case .personalChat: return "Keep the tone natural and conversational. Avoid adding greetings, emoji, or affection not dictated."
        case .workChat: return "Use a clear, approachable workplace tone. Preserve explicit requests and commitments; do not invent next steps."
        case .email: return "Use clear, professional phrasing and punctuation. Preserve the original level of formality; do not add a subject, salutation, or signature."
        case .developer: return "Keep technical phrasing concise. Preserve code, commands, paths, capitalization, identifiers, and formatting; do not explain or expand them."
        }
    }
}

enum AppWritingContext {
    static let maximumOverrides = 100

    // Exact, case-insensitive desktop bundle IDs. Browsers and other unknown apps intentionally
    // use the general style; their active website, document and window title are never inspected.
    private static let builtIn: [String: WritingStyle] = [
        "com.apple.mobilesms": .personalChat,
        "net.whatsapp.whatsapp": .personalChat, "ru.keepcoder.telegram": .personalChat,
        "com.tdesktop.telegram": .personalChat, "org.whispersystems.signal-desktop": .personalChat,
        "com.hnc.discord": .personalChat,
        "com.tinyspeck.slackmacgap": .workChat, "com.microsoft.teams": .workChat,
        "com.microsoft.teams2": .workChat, "us.zoom.xos": .workChat,
        "com.apple.mail": .email, "com.microsoft.outlook": .email, "org.mozilla.thunderbird": .email,
        "com.readdle.smartemail-macos": .email,
        "com.microsoft.vscode": .developer, "com.microsoft.vscodeinsiders": .developer,
        "com.apple.dt.xcode": .developer, "com.todesktop.230313mzl4w4u92": .developer,
        "com.openai.codex": .developer, "com.apple.terminal": .developer,
        "com.googlecode.iterm2": .developer, "com.jetbrains.intellij": .developer,
        "com.jetbrains.pycharm": .developer, "com.jetbrains.webstorm": .developer,
        "com.jetbrains.rider": .developer, "com.jetbrains.androidstudio": .developer
    ]

    static func identifier(_ raw: String) -> String? {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !value.isEmpty, value.utf8.count <= 200,
              value.range(of: #"^[a-z0-9][a-z0-9._-]*$"#, options: .regularExpression) != nil
        else { return nil }
        return value
    }

    static func validatedOverrides(_ raw: [String: String]) -> [String: WritingStyle] {
        var result: [String: WritingStyle] = [:]
        for (key, value) in raw.sorted(by: { $0.key < $1.key }) {
            guard result.count < maximumOverrides else { break }
            if let key = identifier(key), let style = WritingStyle(rawValue: value) { result[key] = style }
        }
        return result
    }

    static func style(for raw: String?, overrides: [String: WritingStyle]) -> WritingStyle {
        guard let raw, let key = identifier(raw) else { return .general }
        return overrides[key] ?? builtIn[key] ?? .general
    }

    static func capture(enabled: Bool, overrides: [String: WritingStyle],
                        identity: () -> String?) -> WritingStyle {
        guard enabled else { return .general }
        return style(for: identity(), overrides: overrides)
    }

    @MainActor
    static func foregroundIdentity() -> String? {
        guard let application = NSWorkspace.shared.frontmostApplication,
              application.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return nil }
        return application.bundleIdentifier
    }
}
