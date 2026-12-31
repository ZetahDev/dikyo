import Carbon
import Foundation

enum DictationMode: UInt32, CaseIterable, Codable, Identifiable {
    case dictate = 1
    case translate = 2
    case edit = 3
    var id: UInt32 { rawValue }
    var title: String { switch self { case .dictate: return "Dictar"; case .translate: return "Traducir"; case .edit: return "Editar selección" } }
    var shortcut: String { switch self { case .dictate: return "⌃ ⌥ Espacio"; case .translate: return "⌃ ⌥ ⇧ Espacio"; case .edit: return "⌃ ⌥ E" } }
    var modifiers: UInt32 { UInt32(controlKey | optionKey | (self == .translate ? shiftKey : 0)) }
    var defaultKey: UInt32 { self == .edit ? UInt32(kVK_ANSI_E) : UInt32(kVK_Space) }
    var defaultLabel: String { self == .edit ? "E" : "Espacio" }
}

struct ShortcutBinding: Identifiable, Codable, Equatable {
    let id: UUID
    let mode: DictationMode
    let keyCode: UInt32
    let modifiers: UInt32
    let keyLabel: String

    var combination: String { "\(keyCode):\(modifiers)" }
    var display: String {
        var parts: [String] = []
        if modifiers & UInt32(controlKey) != 0 { parts.append("⌃") }
        if modifiers & UInt32(optionKey) != 0 { parts.append("⌥") }
        if modifiers & UInt32(shiftKey) != 0 { parts.append("⇧") }
        if modifiers & UInt32(cmdKey) != 0 { parts.append("⌘") }
        return (parts + [keyLabel]).joined(separator: " ")
    }
    static func defaults() -> [Self] {
        DictationMode.allCases.map { Self(id: UUID(), mode: $0, keyCode: $0.defaultKey, modifiers: $0.modifiers, keyLabel: $0.defaultLabel) }
    }

    static func validate(_ bindings: [Self]) -> String? {
        guard [DictationMode.dictate, .translate].allSatisfy({ mode in bindings.contains { $0.mode == mode } }) else {
            return "Cada acción necesita al menos un atajo."
        }
        guard Set(bindings.map(\.id)).count == bindings.count else { return "Los identificadores de atajos deben ser únicos." }
        guard Set(bindings.map(\.combination)).count == bindings.count else { return "Esa combinación ya está asignada." }
        guard bindings.allSatisfy({ $0.modifiers & UInt32(controlKey | optionKey | cmdKey) != 0 }) else {
            return "Incluye Control, Opción o Comando."
        }
        return nil
    }
}

// Only registers explicitly configured system shortcuts. No global keyboard monitor.
final class HotKey {
    private var eventHandler: EventHandlerRef?
    private var hotKeys: [EventHotKeyRef] = []
    private var modeByID: [UInt32: DictationMode] = [:]
    private var escapeKey: EventHotKeyRef?
    private let onCancel: () -> Void
    private let callback: (DictationMode) -> Void

    init(onCancel: @escaping () -> Void = {}, callback: @escaping (DictationMode) -> Void) {
        self.onCancel = onCancel
        self.callback = callback
    }

    /// Plain Esc belongs to Dikyo only during active recording.
    @discardableResult
    func setEscapeEnabled(_ enabled: Bool) -> OSStatus {
        if !enabled {
            guard let escapeKey else { return noErr }
            let status = UnregisterEventHotKey(escapeKey)
            if status == noErr { self.escapeKey = nil }
            return status
        }
        if escapeKey != nil { return noErr }
        let status = ensureHandler()
        guard status == noErr else { return status }
        return RegisterEventHotKey(UInt32(kVK_Escape), 0, EventHotKeyID(signature: 0x5A445443, id: 0),
                                   GetApplicationEventTarget(), 0, &escapeKey)
    }

    private func ensureHandler() -> OSStatus {
        if eventHandler != nil { return noErr }
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        return InstallEventHandler(GetApplicationEventTarget(), { _, event, data in
            guard let data, let event else { return OSStatus(eventNotHandledErr) }
            var id = EventHotKeyID()
            let result = GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
                                           MemoryLayout<EventHotKeyID>.size, nil, &id)
            guard result == noErr, id.signature == 0x5A445443 else { return OSStatus(eventNotHandledErr) }
            let owner = Unmanaged<HotKey>.fromOpaque(data).takeUnretainedValue()
            if id.id == 0, owner.escapeKey != nil {
                owner.onCancel()
                return noErr
            }
            guard let mode = owner.modeByID[id.id] else { return OSStatus(eventNotHandledErr) }
            owner.callback(mode)
            return noErr
        }, 1, &spec, Unmanaged.passUnretained(self).toOpaque(), &eventHandler)
    }

    func unregisterAll() {
        for hotKey in hotKeys { UnregisterEventHotKey(hotKey) }
        hotKeys.removeAll(); modeByID.removeAll()
    }

    /// Try all combinations, reporting conflicts without changing stored preferences.
    func register(_ bindings: [ShortcutBinding]) -> [UUID: OSStatus] {
        unregisterAll()
        let status = ensureHandler()
        guard status == noErr else { return Dictionary(uniqueKeysWithValues: bindings.map { ($0.id, status) }) }
        var statuses: [UUID: OSStatus] = [:]
        for (index, binding) in bindings.enumerated() {
            let id = UInt32(index + 1)
            var hotKey: EventHotKeyRef?
            let result = RegisterEventHotKey(binding.keyCode, binding.modifiers, EventHotKeyID(signature: 0x5A445443, id: id),
                                             GetApplicationEventTarget(), 0, &hotKey)
            if result == noErr, let hotKey {
                hotKeys.append(hotKey)
                modeByID[id] = binding.mode
            }
            statuses[binding.id] = result
        }
        return statuses
    }

    deinit {
        setEscapeEnabled(false)
        unregisterAll()
        if let eventHandler { RemoveEventHandler(eventHandler) }
    }
}
