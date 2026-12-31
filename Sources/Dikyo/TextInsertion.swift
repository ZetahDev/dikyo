import AppKit
import Carbon
import ApplicationServices
import os

enum InsertionResult: String {
    case inserted, unverified, noPermission, noField, focusChanged, secureField, disabled, eventUnavailable, clipboardUnavailable, clipboardRestoreFailed
    var message: String {
        switch self {
        case .inserted: return "Texto insertado"
        case .unverified: return "No pude confirmar el pegado. El texto está disponible."
        case .noPermission: return "Falta permiso de Accesibilidad"
        case .noField: return "No encontramos un campo de texto"
        case .focusChanged: return "Cambiaste de campo mientras dictabas"
        case .secureField: return "El campo está protegido"
        case .disabled: return "Inserción automática desactivada"
        case .eventUnavailable: return "No se pudo insertar el texto"
        case .clipboardUnavailable: return "Protegí tu portapapeles. Puedes copiar el dictado."
        case .clipboardRestoreFailed: return "No pude restaurar el portapapeles. Revisa tu contenido anterior."
        }
    }
}

struct SelectedTextSnapshot: Equatable {
    let text: String
    let range: NSRange
}

struct InsertionTarget {
    let pid: pid_t
    let element: AXUIElement?
    private static let logger = Logger(subsystem: "com.zetahdev.ZetahDictate", category: "insertion")

    static func capture() -> InsertionTarget? {
        guard let application = NSWorkspace.shared.frontmostApplication,
              application.processIdentifier != ProcessInfo.processInfo.processIdentifier else {
            logger.notice("Capture: no external foreground target")
            return nil
        }
        let element = focused(application.processIdentifier)
        logger.notice("Capture: accessibility=\(AXIsProcessTrusted(), privacy: .public), focusedElement=\(element != nil, privacy: .public)")
        return .init(pid: application.processIdentifier, element: element)
    }

    private static func focused(_ pid: pid_t) -> AXUIElement? {
        guard AXIsProcessTrusted() else { return nil }
        // Some web views expose focus through the application object; others through system-wide AX.
        for source in [AXUIElementCreateSystemWide(), AXUIElementCreateApplication(pid)] {
            var value: CFTypeRef?
            guard AXUIElementCopyAttributeValue(source, kAXFocusedUIElementAttribute as CFString, &value) == .success,
                  let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { continue }
            let element = value as! AXUIElement
            var elementPID: pid_t = 0
            if AXUIElementGetPid(element, &elementPID) == .success && elementPID == pid { return element }
        }
        return nil
    }

    private static func stringAttribute(_ element: AXUIElement, _ attribute: CFString) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute, &value) == .success else { return nil }
        return value as? String
    }

    private static func isSecure(_ element: AXUIElement) -> Bool {
        stringAttribute(element, kAXSubroleAttribute as CFString) == kAXSecureTextFieldSubrole as String
    }

    private static func writableAttribute(_ element: AXUIElement, _ attribute: CFString) -> Bool {
        var writable: DarwinBoolean = false
        return AXUIElementIsAttributeSettable(element, attribute, &writable) == .success && writable.boolValue
    }

    private static func isEditable(_ element: AXUIElement) -> Bool {
        let role = stringAttribute(element, kAXRoleAttribute as CFString)
        return role == kAXTextFieldRole as String || role == kAXTextAreaRole as String ||
               role == kAXComboBoxRole as String || writableAttribute(element, kAXSelectedTextAttribute as CFString) ||
               writableAttribute(element, kAXValueAttribute as CFString)
    }

    /// History is more conservative than insertion: refuse unverifiable,
    /// nonstandard, secure or password-like editors even with history enabled.
    @MainActor
    func permitsHistory() -> Bool {
        guard AXIsProcessTrusted(), !IsSecureEventInputEnabled(),
              NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
              let element, let current = Self.focused(pid), CFEqual(element, current),
              !Self.isSecure(current), Self.isEditable(current),
              let role = Self.stringAttribute(current, kAXRoleAttribute as CFString),
              [kAXTextFieldRole, kAXTextAreaRole, kAXComboBoxRole].map({ $0 as String }).contains(role) else { return false }
        let labels = [kAXTitleAttribute, kAXDescriptionAttribute, kAXIdentifierAttribute]
            .compactMap { Self.stringAttribute(current, $0 as CFString) }
        return labels.allSatisfy { label in
            label.isEmpty || HistoryPrivacy.permits(label)
        }
    }

    static func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    private static func textSnapshot(_ element: AXUIElement) -> PasteSnapshot {
        var rawValue: CFTypeRef?
        var rawCount: CFTypeRef?
        let value: String?
        if AXUIElementCopyAttributeValue(element, kAXValueAttribute as CFString, &rawValue) == .success {
            value = (rawValue as? String) ?? (rawValue as? NSAttributedString)?.string
        } else { value = nil }
        let count: Int?
        if AXUIElementCopyAttributeValue(element, kAXNumberOfCharactersAttribute as CFString, &rawCount) == .success {
            count = (rawCount as? NSNumber)?.intValue
        } else { count = nil }
        return PasteSnapshot(value: value, characterCount: count)
    }

    @MainActor
    func selectedText() -> SelectedTextSnapshot? {
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
              let element, let current = Self.focused(pid), CFEqual(current, element),
              !Self.isSecure(current), Self.isEditable(current),
              Self.writableAttribute(current, kAXSelectedTextAttribute as CFString) ||
                Self.writableAttribute(current, kAXValueAttribute as CFString),
              let text = Self.stringAttribute(current, kAXSelectedTextAttribute as CFString),
              !text.isEmpty, text.utf8.count <= 12_000 else { return nil }
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(current, kAXSelectedTextRangeAttribute as CFString, &value) == .success,
              let value, CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        var range = CFRange()
        guard AXValueGetValue(value as! AXValue, .cfRange, &range),
              range.location >= 0, range.length > 0, range.length == text.utf16.count else { return nil }
        return SelectedTextSnapshot(text: text, range: NSRange(location: range.location, length: range.length))
    }

    @MainActor
    func paste(_ text: String, isCurrent: () -> Bool, onVerified: ((CorrectionScope) -> Void)? = nil, replacement: SelectedTextSnapshot? = nil) async -> InsertionResult {
        func report(_ result: InsertionResult) -> InsertionResult {
            Self.logger.notice("Insertion outcome: \(result.rawValue, privacy: .public)")
            return result
        }
        guard AXIsProcessTrusted() else { return report(.noPermission) }
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { return report(.focusChanged) }
        guard let element, let current = Self.focused(pid) else { return report(.noField) }
        guard CFEqual(element, current) else { return report(.focusChanged) }
        guard !Self.isSecure(current) else { return report(.secureField) }
        guard Self.isEditable(current) else { return report(.noField) }

        // Wait until the dictation shortcut is physically released. In particular,
        // avoid accidentally pasting with Control or Option still held down.
        let modifiers: CGEventFlags = [.maskControl, .maskAlternate, .maskCommand, .maskShift]
        for _ in 0..<15 {
            if CGEventSource.flagsState(.hidSystemState).intersection(modifiers).isEmpty { break }
            try? await Task.sleep(for: .milliseconds(40))
        }
        guard isCurrent(),
              CGEventSource.flagsState(.hidSystemState).intersection(modifiers).isEmpty else {
            return report(.eventUnavailable)
        }
        guard CGPreflightPostEventAccess(),
              let source = CGEventSource(stateID: .hidSystemState),
              let down = CGEvent(keyboardEventSource: source, virtualKey: 9, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: 9, keyDown: false) else {
            return report(.eventUnavailable)
        }
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
              let finalFocus = Self.focused(pid), CFEqual(current, finalFocus), !Self.isSecure(finalFocus) else {
            return report(.focusChanged)
        }

        // A successful AXSelectedText setter is not evidence of insertion: some
        // web and custom text editors return success but silently ignore it.
        // Use a real Cmd+V without retaining the transcript in the user's clipboard.
        let before = Self.textSnapshot(finalFocus)
        let expectedReplacement: String?
        if let replacement {
            guard selectedText() == replacement,
                  let expected = PasteSnapshot.replacing(before: before, selection: replacement, with: text) else {
                return report(.focusChanged)
            }
            expectedReplacement = expected
        } else { expectedReplacement = nil }
        guard let clipboard = TemporaryClipboard.begin(text: text) else {
            return report(.clipboardUnavailable)
        }
        func finish(_ result: InsertionResult) -> InsertionResult {
            let restoration = clipboard.restore()
            return report(restoration == .failed ? .clipboardRestoreFailed : result)
        }
        guard isCurrent(), NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
              let pasteFocus = Self.focused(pid), CFEqual(finalFocus, pasteFocus), !Self.isSecure(pasteFocus),
              replacement == nil || selectedText() == replacement else {
            return finish(.focusChanged)
        }
        down.flags = .maskCommand
        up.flags = .maskCommand
        down.post(tap: .cghidEventTap)
        up.post(tap: .cghidEventTap)

        // Confirm visible text change when the editor exposes its value.
        // Do not retry the paste automatically: an unobservable editor could
        // already have inserted it, and retrying could duplicate it.
        for _ in 0..<6 {
            try? await Task.sleep(for: .milliseconds(100))
            guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
                  let updated = Self.focused(pid), CFEqual(finalFocus, updated) else { break }
            let after = Self.textSnapshot(updated)
            let confirmed = expectedReplacement.map { PasteSnapshot.confirmsReplacement(expected: $0, after: after) }
                ?? PasteSnapshot.confirmsInsertion(before: before, after: after, transcript: text)
            if confirmed {
                if let onVerified, let value = after.value, let prior = before.value,
                   !prior.precomposedStringWithCanonicalMapping.contains(text.precomposedStringWithCanonicalMapping),
                   let scope = CorrectionScope.make(field: value, inserted: text) {
                    onVerified(scope)
                }
                return finish(.inserted)
            }
        }
        return finish(.unverified)
    }

    @MainActor
    func readCorrectionFragment(_ scope: CorrectionScope) -> String? {
        // Never query another editor, even if the application stayed the same.
        guard AXIsProcessTrusted(), NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
              let element, let focused = Self.focused(pid), CFEqual(element, focused),
              !Self.isSecure(focused), let field = Self.textSnapshot(focused).value else { return nil }
        // Only the newly inserted region leaves this method; prefix/suffix are
        // checked using hashes, and the complete field is never retained.
        return scope.extract(from: field)
    }

}

/// Ephemeral values of the focused editor only. Never logged or persisted.
struct PasteSnapshot: Equatable {
    let value: String?
    let characterCount: Int?

    static func replacing(before: Self, selection: SelectedTextSnapshot, with replacement: String) -> String? {
        guard let prior = before.value, let range = Range(selection.range, in: prior),
              String(prior[range]) == selection.text else { return nil }
        return prior.replacingCharacters(in: range, with: replacement)
    }

    static func confirmsReplacement(expected: String, after: Self) -> Bool {
        after.value?.precomposedStringWithCanonicalMapping == expected.precomposedStringWithCanonicalMapping
    }

    static func confirmsInsertion(before: Self, after: Self, transcript: String) -> Bool {
        // Count alone is not enough (a separate edit could occur while the paste is pending).
        guard let prior = before.value, let next = after.value, prior != next, !transcript.isEmpty else { return false }
        let phrase = transcript.precomposedStringWithCanonicalMapping
        func occurrences(_ field: String) -> Int {
            field.precomposedStringWithCanonicalMapping.components(separatedBy: phrase).count - 1
        }
        return occurrences(next) > occurrences(prior)
    }
}
