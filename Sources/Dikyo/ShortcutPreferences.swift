import AppKit
import Carbon
import SwiftUI

@MainActor
final class ShortcutPreferences: ObservableObject {
    struct Edit: Equatable {
        let mode: DictationMode
        let id: UUID?
    }
    @Published private(set) var bindings: [ShortcutBinding]
    @Published var behavior: ShortcutBehavior {
        didSet {
            guard behavior != oldValue else { return }
            defaults.set(behavior.rawValue, forKey: "shortcutBehavior")
            hotKey?.cancelHold()
        }
    }
    @Published private(set) var editing: Edit?
    @Published private(set) var message: String?
    @Published private(set) var available: Set<UUID> = []
    private let defaults: UserDefaults
    private var hotKey: HotKey?
    private var localMonitor: Any?
    private weak var captureWindow: NSWindow?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        behavior = ShortcutBehavior(rawValue: defaults.string(forKey: "shortcutBehavior") ?? "") ?? .toggle
        if let data = defaults.data(forKey: "shortcutBindings.v1"),
           let saved = try? JSONDecoder().decode([ShortcutBinding].self, from: data),
           ShortcutBinding.validate(saved) == nil {
            var migrated = saved
            if !saved.contains(where: { $0.mode == .edit }),
               let edit = ShortcutBinding.defaults().first(where: { $0.mode == .edit }),
               !saved.contains(where: { $0.combination == edit.combination }) {
                migrated.append(edit)
            }
            bindings = migrated
        } else { bindings = ShortcutBinding.defaults() }
    }

    func bind(to hotKey: HotKey) {
        self.hotKey = hotKey
        restoreRegistration()
    }

    func shortcuts(for mode: DictationMode) -> [ShortcutBinding] {
        bindings.filter { $0.mode == mode }
    }

    func isAvailable(_ binding: ShortcutBinding) -> Bool { available.contains(binding.id) }

    private func restoreRegistration() {
        let statuses = hotKey?.register(bindings) ?? [:]
        available = Set(bindings.filter { statuses[$0.id] == noErr }.map(\.id))
    }

    func begin(mode: DictationMode, editing id: UUID? = nil, window: NSWindow?) {
        cancel()
        guard let window, window.isKeyWindow else { message = "Activa la ventana de Configuración."; return }
        editing = Edit(mode: mode, id: id)
        message = nil
        captureWindow = window
        // Pause our shortcuts only while the user is actively choosing a combination.
        hotKey?.unregisterAll()
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            // A local AppKit event monitor runs on the main thread. Return a
            // Boolean across the actor boundary, not the non-Sendable NSEvent.
            let handled = MainActor.assumeIsolated {
                guard let self, self.editing != nil, self.captureWindow?.isKeyWindow == true else { return false }
                if !event.isARepeat { self.capture(event) }
                return true
            }
            return handled ? nil : event
        }
    }

    func cancel() {
        guard editing != nil || localMonitor != nil else { return }
        stopCapture()
        restoreRegistration()
    }

    private func stopCapture() {
        if let localMonitor { NSEvent.removeMonitor(localMonitor) }
        localMonitor = nil
        editing = nil
        captureWindow = nil
    }

    private func capture(_ event: NSEvent) {
        guard let edit = editing else { return }
        if event.keyCode == UInt16(kVK_Escape) { cancel(); message = "Cambio cancelado."; return }
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        var modifiers: UInt32 = 0
        if flags.contains(.control) { modifiers |= UInt32(controlKey) }
        if flags.contains(.option) { modifiers |= UInt32(optionKey) }
        if flags.contains(.shift) { modifiers |= UInt32(shiftKey) }
        if flags.contains(.command) { modifiers |= UInt32(cmdKey) }
        guard modifiers & UInt32(controlKey | optionKey | cmdKey) != 0 else {
            message = "Incluye Control, Opción o Comando con una tecla."
            return
        }
        let binding = ShortcutBinding(id: edit.id ?? UUID(), mode: edit.mode, keyCode: UInt32(event.keyCode),
                                      modifiers: modifiers, keyLabel: Self.keyLabel(for: event))
        var candidate = bindings
        if let id = edit.id, let index = candidate.firstIndex(where: { $0.id == id }) { candidate[index] = binding }
        else { candidate.append(binding) }
        if let error = ShortcutBinding.validate(candidate) { message = error; return }
        stopCapture()
        apply(candidate)
    }

    func remove(_ binding: ShortcutBinding) {
        guard editing == nil else { return }
        apply(bindings.filter { $0.id != binding.id })
    }

    func reset() {
        cancel()
        apply(ShortcutBinding.defaults())
    }

    private func apply(_ candidate: [ShortcutBinding]) {
        if let error = ShortcutBinding.validate(candidate) { message = error; restoreRegistration(); return }
        let statuses = hotKey?.register(candidate) ?? [:]
        guard candidate.allSatisfy({ statuses[$0.id] == noErr }) else {
            let failed = candidate.first { statuses[$0.id] != noErr }
            restoreRegistration()
            message = "El atajo \(failed?.display ?? "") está ocupado o no disponible. Conservamos los anteriores."
            return
        }
        bindings = candidate
        available = Set(candidate.map(\.id))
        if let data = try? JSONEncoder().encode(candidate) { defaults.set(data, forKey: "shortcutBindings.v1") }
        message = "Atajos guardados."
    }

    private static func keyLabel(for event: NSEvent) -> String {
        let labels: [UInt16: String] = [
            UInt16(kVK_Space): "Espacio", UInt16(kVK_Return): "Intro", UInt16(kVK_Tab): "Tab",
            UInt16(kVK_Delete): "⌫", UInt16(kVK_ForwardDelete): "⌦",
            UInt16(kVK_LeftArrow): "←", UInt16(kVK_RightArrow): "→",
            UInt16(kVK_UpArrow): "↑", UInt16(kVK_DownArrow): "↓",
            UInt16(kVK_F1): "F1", UInt16(kVK_F2): "F2", UInt16(kVK_F3): "F3", UInt16(kVK_F4): "F4",
            UInt16(kVK_F5): "F5", UInt16(kVK_F6): "F6", UInt16(kVK_F7): "F7", UInt16(kVK_F8): "F8",
            UInt16(kVK_F9): "F9", UInt16(kVK_F10): "F10", UInt16(kVK_F11): "F11", UInt16(kVK_F12): "F12"
        ]
        if let label = labels[event.keyCode] { return label }
        if let characters = event.charactersIgnoringModifiers,
           !characters.isEmpty, characters.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) && $0.value < 0xF700 }) {
            return characters.uppercased()
        }
        return "Tecla \(event.keyCode)"
    }
}
