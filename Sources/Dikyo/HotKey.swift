import Carbon
import CoreGraphics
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
    private var bindingByID: [UInt32: ShortcutBinding] = [:]
    private var nextID: UInt32 = 1
    private var gesture = ShortcutGesture()
    private var releaseTimer: Timer?
    private var escapeKey: EventHotKeyRef?
    private let onCancel: () -> Void
    private let behavior: () -> ShortcutBehavior
    private let canBegin: () -> Bool
    private let callback: (ShortcutAction) -> Void

    init(onCancel: @escaping () -> Void = {},
         behavior: @escaping () -> ShortcutBehavior,
         canBegin: @escaping () -> Bool,
         callback: @escaping (ShortcutAction) -> Void) {
        self.onCancel = onCancel
        self.behavior = behavior
        self.canBegin = canBegin
        self.callback = callback
    }

    func sessionEnded() { gesture.sessionEnded() }

    func cancelHold() {
        if let action = gesture.cancelHold() { callback(action) }
    }

    func resetPresses() {
        releaseTimer?.invalidate()
        releaseTimer = nil
        if let action = gesture.reset() { callback(action) }
    }

    // Quartz reports the state of only this registered primary key. Carbon
    // provides the press/release edges, but a chord's modifiers may change
    // before its primary key is released. Observe that one key only while
    // the press exists so modifier changes, lost key-up and key repeat are safe.
    private func keyDown(_ key: UInt32) -> Bool {
        CGEventSource.keyState(.combinedSessionState, key: CGKeyCode(key))
    }

    private func press(id: UInt32, binding: ShortcutBinding) {
        let action = gesture.press(id: id, key: binding.keyCode, mode: binding.mode,
                                   behavior: behavior(), canBegin: canBegin(), keyDown: keyDown(binding.keyCode))
        watchRelease()
        if let action { callback(action) }
    }

    private func watchRelease() {
        guard !gesture.pressed.isEmpty, releaseTimer == nil else { return }
        let timer = Timer(timeInterval: 0.03, repeats: true) { [weak self] _ in self?.pollRelease() }
        releaseTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func release(id: UInt32) {
        guard let key = gesture.pressed[id] else { return }
        if let action = gesture.release(id: id, keyDown: keyDown(key)) { callback(action) }
        if gesture.pressed.isEmpty {
            releaseTimer?.invalidate()
            releaseTimer = nil
        }
    }

    private func pollRelease() {
        // Copy the keys because the callback may clear the gesture via phase change.
        for id in Array(gesture.pressed.keys) { release(id: id) }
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
        var specs = [EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)),
                     EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased))]
        return InstallEventHandler(GetApplicationEventTarget(), { _, event, data in
            guard let data, let event else { return OSStatus(eventNotHandledErr) }
            var id = EventHotKeyID()
            let result = GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
                                           MemoryLayout<EventHotKeyID>.size, nil, &id)
            guard result == noErr, id.signature == 0x5A445443 else { return OSStatus(eventNotHandledErr) }
            let owner = Unmanaged<HotKey>.fromOpaque(data).takeUnretainedValue()
            let pressed = GetEventKind(event) == UInt32(kEventHotKeyPressed)
            if id.id == 0, owner.escapeKey != nil {
                if pressed { owner.onCancel() }
                return noErr
            }
            guard let binding = owner.bindingByID[id.id] else { return OSStatus(eventNotHandledErr) }
            if pressed { owner.press(id: id.id, binding: binding) }
            else { owner.release(id: id.id) }
            return noErr
        }, specs.count, &specs, Unmanaged.passUnretained(self).toOpaque(), &eventHandler)
    }

    func unregisterAll() {
        for hotKey in hotKeys { UnregisterEventHotKey(hotKey) }
        hotKeys.removeAll(); bindingByID.removeAll()
        resetPresses()
    }

    /// Try all combinations, reporting conflicts without changing stored preferences.
    func register(_ bindings: [ShortcutBinding]) -> [UUID: OSStatus] {
        unregisterAll()
        let status = ensureHandler()
        guard status == noErr else { return Dictionary(uniqueKeysWithValues: bindings.map { ($0.id, status) }) }
        var statuses: [UUID: OSStatus] = [:]
        for binding in bindings {
            let id = nextID
            nextID &+= 1
            if nextID == 0 { nextID = 1 }
            var hotKey: EventHotKeyRef?
            let result = RegisterEventHotKey(binding.keyCode, binding.modifiers, EventHotKeyID(signature: 0x5A445443, id: id),
                                             GetApplicationEventTarget(), 0, &hotKey)
            if result == noErr, let hotKey {
                hotKeys.append(hotKey)
                bindingByID[id] = binding
                if keyDown(binding.keyCode) { gesture.suppressPress(id: id, key: binding.keyCode) }
            }
            statuses[binding.id] = result
        }
        watchRelease()
        return statuses
    }

    deinit {
        setEscapeEnabled(false)
        unregisterAll()
        if let eventHandler { RemoveEventHandler(eventHandler) }
    }
}
