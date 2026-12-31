import Carbon
import Foundation

// Register only a system shortcut, not a keylogger/event tap.
final class HotKey {
    private var eventHandler: EventHandlerRef?
    private var hotKey: EventHotKeyRef?
    private let callback: () -> Void
    init(callback: @escaping () -> Void) { self.callback = callback }

    func register() -> OSStatus {
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let status = InstallEventHandler(GetApplicationEventTarget(), { _, event, data in
            guard let data, let event else { return OSStatus(eventNotHandledErr) }
            var id = EventHotKeyID()
            let result = GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
                                           MemoryLayout<EventHotKeyID>.size, nil, &id)
            guard result == noErr, id.signature == 0x5A445443, id.id == 1 else { return OSStatus(eventNotHandledErr) }
            Unmanaged<HotKey>.fromOpaque(data).takeUnretainedValue().callback()
            return noErr
        }, 1, &spec, Unmanaged.passUnretained(self).toOpaque(), &eventHandler)
        guard status == noErr else { return status }
        let result = RegisterEventHotKey(UInt32(kVK_Space), UInt32(controlKey | optionKey), EventHotKeyID(signature: 0x5A445443, id: 1),
                                         GetApplicationEventTarget(), 0, &hotKey)
        if result != noErr, let eventHandler { RemoveEventHandler(eventHandler); self.eventHandler = nil }
        return result
    }

    deinit {
        if let hotKey { UnregisterEventHotKey(hotKey) }
        if let eventHandler { RemoveEventHandler(eventHandler) }
    }
}
