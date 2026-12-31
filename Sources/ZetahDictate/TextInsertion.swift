import AppKit
import ApplicationServices

struct InsertionTarget {
    let pid: pid_t
    let element: AXUIElement?
    static func capture() -> InsertionTarget? {
        guard let application = NSWorkspace.shared.frontmostApplication,
              application.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return nil }
        return .init(pid: application.processIdentifier, element: focused(application.processIdentifier))
    }

    private static func focused(_ pid: pid_t) -> AXUIElement? {
        guard AXIsProcessTrusted() else { return nil }
        var value: CFTypeRef?
        let app = AXUIElementCreateApplication(pid)
        guard AXUIElementCopyAttributeValue(app, kAXFocusedUIElementAttribute as CFString, &value) == .success,
              let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }

    private static func isSecure(_ element: AXUIElement) -> Bool {
        var value: CFTypeRef?
        if AXUIElementCopyAttributeValue(element, kAXSubroleAttribute as CFString, &value) == .success,
           (value as? String) == kAXSecureTextFieldSubrole as String { return true }
        return false
    }

    var mayInsert: Bool {
        guard AXIsProcessTrusted(), let element, let current = Self.focused(pid),
              NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
              CFEqual(element, current), !Self.isSecure(current) else { return false }
        return true
    }

    // The clipboard is only written as an explicit user action or for an enabled dictation paste.
    static func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    func paste(_ text: String) -> Bool {
        guard mayInsert, let element else { return false }
        // Prefer AX insertion to avoid changing the clipboard.
        var writable: DarwinBoolean = false
        if AXUIElementIsAttributeSettable(element, kAXSelectedTextAttribute as CFString, &writable) == .success,
           writable.boolValue,
           AXUIElementSetAttributeValue(element, kAXSelectedTextAttribute as CFString, text as CFString) == .success { return true }

        guard let source = CGEventSource(stateID: .combinedSessionState),
              let down = CGEvent(keyboardEventSource: source, virtualKey: 9, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: 9, keyDown: false) else { return false }
        // Only post to the original process, and never press Return.
        Self.copy(text)
        down.flags = .maskCommand; up.flags = .maskCommand
        down.postToPid(pid); up.postToPid(pid)
        return true
    }
}
