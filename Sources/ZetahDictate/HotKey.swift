import Carbon
import Foundation

enum DictationMode: UInt32, CaseIterable {
    case dictate = 1
    case translate = 2
    var shortcut: String {
        switch self {
        case .dictate: return "⌃ ⌥ Espacio"
        case .translate: return "⌃ ⌥ ⇧ Espacio"
        }
    }
    var modifiers: UInt32 {
        switch self {
        case .dictate: return UInt32(controlKey | optionKey)
        case .translate: return UInt32(controlKey | optionKey | shiftKey)
        }
    }
}

// Register only the two explicit system shortcuts, not a keylogger/event tap.
final class HotKey {
    private var eventHandler: EventHandlerRef?
    private var hotKeys: [EventHotKeyRef] = []
    private let callback: (DictationMode) -> Void
    init(callback: @escaping (DictationMode) -> Void) { self.callback = callback }

    func register() -> [DictationMode: OSStatus] {
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let status = InstallEventHandler(GetApplicationEventTarget(), { _, event, data in
            guard let data, let event else { return OSStatus(eventNotHandledErr) }
            var id = EventHotKeyID()
            let result = GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
                                           MemoryLayout<EventHotKeyID>.size, nil, &id)
            guard result == noErr, id.signature == 0x5A445443, let mode = DictationMode(rawValue: id.id) else {
                return OSStatus(eventNotHandledErr)
            }
            Unmanaged<HotKey>.fromOpaque(data).takeUnretainedValue().callback(mode)
            return noErr
        }, 1, &spec, Unmanaged.passUnretained(self).toOpaque(), &eventHandler)
        guard status == noErr else { return Dictionary(uniqueKeysWithValues: DictationMode.allCases.map { ($0, status) }) }

        var statuses: [DictationMode: OSStatus] = [:]
        for mode in DictationMode.allCases {
            var hotKey: EventHotKeyRef?
            let result = RegisterEventHotKey(UInt32(kVK_Space), mode.modifiers, EventHotKeyID(signature: 0x5A445443, id: mode.rawValue),
                                             GetApplicationEventTarget(), 0, &hotKey)
            if result == noErr, let hotKey { hotKeys.append(hotKey) }
            statuses[mode] = result
        }
        return statuses
    }

    deinit {
        for hotKey in hotKeys { UnregisterEventHotKey(hotKey) }
        if let eventHandler { RemoveEventHandler(eventHandler) }
    }
}
