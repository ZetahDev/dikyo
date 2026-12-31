import AppKit
import ApplicationServices
import os

enum InsertionResult: String {
    case inserted, noPermission, noField, focusChanged, secureField, disabled, eventUnavailable
    var message: String {
        switch self {
        case .inserted: return "Texto insertado"
        case .noPermission: return "Falta permiso de Accesibilidad"
        case .noField: return "No encontramos un campo de texto"
        case .focusChanged: return "Cambiaste de campo mientras dictabas"
        case .secureField: return "El campo está protegido"
        case .disabled: return "Inserción automática desactivada"
        case .eventUnavailable: return "No se pudo insertar el texto"
        }
    }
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

    static func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    func paste(_ text: String) -> InsertionResult {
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
        // Native field selection first. For web editors, use normal system paste as Typeless does.
        if Self.writableAttribute(current, kAXSelectedTextAttribute as CFString),
           AXUIElementSetAttributeValue(current, kAXSelectedTextAttribute as CFString, text as CFString) == .success {
            return report(.inserted)
        }

        guard CGPreflightPostEventAccess(),
              let source = CGEventSource(stateID: .hidSystemState),
              let down = CGEvent(keyboardEventSource: source, virtualKey: 9, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: 9, keyDown: false) else { return report(.eventUnavailable) }
        // Recheck immediately before the system keyboard event; the overlay never activates the app.
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
              let finalFocus = Self.focused(pid), CFEqual(current, finalFocus) else { return report(.focusChanged) }
        Self.copy(text)
        down.flags = .maskCommand; up.flags = .maskCommand
        down.post(tap: .cghidEventTap); up.post(tap: .cghidEventTap)
        return report(.inserted)
    }
}
