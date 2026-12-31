import Foundation

enum ShortcutBehavior: String, CaseIterable, Identifiable {
    case toggle, hold

    var id: String { rawValue }
    var title: String {
        self == .toggle ? "Pulsar para iniciar o finalizar" : "Mantener pulsado para dictar"
    }
}

enum ShortcutAction: Equatable {
    case toggle(DictationMode)
    case begin(DictationMode)
    case end
    case cancel
}

/// Tracks only registered hotkey presses, never arbitrary typing. Hold ownership is
/// separate from press state so Escape, overlay actions and timeouts cannot cause a
/// late key-up (or a repeat while the key is still pressed) to affect another session.
struct ShortcutGesture {
    private(set) var pressed: [UInt32: UInt32] = [:] // registration ID -> primary key
    private var owner: UInt32?

    mutating func press(id: UInt32, key: UInt32, mode: DictationMode,
                        behavior: ShortcutBehavior, canBegin: Bool, keyDown: Bool) -> ShortcutAction? {
        guard !pressed.values.contains(key) else { return nil } // also suppress a changed modifier chord
        pressed[id] = key
        switch behavior {
        case .toggle:
            return owner == nil ? .toggle(mode) : nil
        case .hold:
            guard owner == nil, canBegin, keyDown else { return nil }
            owner = id
            return .begin(mode)
        }
    }

    mutating func release(id: UInt32, keyDown: Bool) -> ShortcutAction? {
        guard !keyDown, pressed.removeValue(forKey: id) != nil, owner == id else { return nil }
        owner = nil
        return .end
    }

    /// The session is already ending; preserve physical press state until actual key-up.
    mutating func sessionEnded() { owner = nil }

    /// Keep the key suppressed until physical release, even when behavior changes.
    mutating func cancelHold() -> ShortcutAction? {
        let action: ShortcutAction? = owner != nil ? .cancel : nil
        owner = nil
        return action
    }

    /// A binding may be registered while its key is still held (e.g. in the editor).
    mutating func suppressPress(id: UInt32, key: UInt32) { pressed[id] = key }

    /// Lost registration or termination.
    mutating func reset() -> ShortcutAction? {
        let action = cancelHold()
        pressed.removeAll()
        return action
    }
}
