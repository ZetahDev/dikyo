import CoreAudio
import AudioToolbox
import Foundation

/// Reduces only the selected output device. Never changes microphone gain or mute.
final class OutputDucking {
    struct Control: Hashable {
        let device: AudioDeviceID
        let uid: String
        let selector: AudioObjectPropertySelector
        let element: AudioObjectPropertyElement
    }

    protocol VolumeAccess {
        func outputControls() -> [Control]
        func read(_ control: Control) -> Float?
        func write(_ volume: Float, to control: Control) -> Bool
    }

    private struct Change {
        let control: Control
        let original: Float
        let lowered: Float
    }
    private let access: any VolumeAccess
    private var changes: [Change] = []

    init(access: any VolumeAccess = CoreAudioVolume()) {
        self.access = access
    }

    /// Fraction of the existing level, not an absolute volume.
    func begin(fraction: Float) {
        guard changes.isEmpty, fraction.isFinite, (0..<1).contains(fraction) else { return }
        for control in access.outputControls() {
            guard let original = access.read(control), original.isFinite, original > 0, original <= 1 else { continue }
            let lowered = original * fraction
            guard access.write(lowered, to: control) else { continue }
            // Some hardware rounds to discrete steps. Remember the applied value.
            let applied = access.read(control) ?? lowered
            changes.append(Change(control: control, original: original, lowered: applied))
        }
    }

    func end() {
        let snapshot = changes
        changes.removeAll()
        for change in snapshot {
            // Do not override a manual volume change or an unrelated output device.
            guard let actual = access.read(change.control),
                  abs(actual - change.lowered) < 0.0005 else { continue }
            if abs(actual - change.original) >= 0.0005 {
                _ = access.write(change.original, to: change.control)
            }
        }
    }

    deinit { end() }
}

private struct CoreAudioVolume: OutputDucking.VolumeAccess {
    typealias Control = OutputDucking.Control

    func outputControls() -> [Control] {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                                                  mScope: kAudioObjectPropertyScopeGlobal,
                                                  mElement: kAudioObjectPropertyElementMain)
        var device = AudioDeviceID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device) == noErr,
              device != kAudioObjectUnknown, let uid = uid(of: device) else { return [] }

        // Prefer a hardware main control, then the virtual main control (retains balance).
        for selector in [kAudioDevicePropertyVolumeScalar, kAudioHardwareServiceDeviceProperty_VirtualMainVolume] {
            let control = Control(device: device, uid: uid, selector: selector, element: kAudioObjectPropertyElementMain)
            if writable(control), read(control) != nil { return [control] }
        }
        // Devices with separate stereo channels are supported without changing their balance.
        let channels = [UInt32(1), UInt32(2)].map {
            Control(device: device, uid: uid, selector: kAudioDevicePropertyVolumeScalar, element: $0)
        }
        guard channels.allSatisfy({ writable($0) && read($0) != nil }) else { return [] }
        return channels
    }

    func read(_ control: Control) -> Float? {
        guard uid(of: control.device) == control.uid else { return nil }
        var property = address(for: control)
        var value: Float32 = 0
        var size = UInt32(MemoryLayout<Float32>.size)
        guard AudioObjectGetPropertyData(control.device, &property, 0, nil, &size, &value) == noErr else { return nil }
        return value
    }

    func write(_ volume: Float, to control: Control) -> Bool {
        guard uid(of: control.device) == control.uid, writable(control) else { return false }
        var property = address(for: control)
        var value = volume
        return AudioObjectSetPropertyData(control.device, &property, 0, nil, UInt32(MemoryLayout<Float32>.size), &value) == noErr
    }

    private func address(for control: Control) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: control.selector, mScope: kAudioDevicePropertyScopeOutput, mElement: control.element)
    }

    private func writable(_ control: Control) -> Bool {
        var property = address(for: control)
        var result: DarwinBoolean = false
        return AudioObjectHasProperty(control.device, &property) &&
            AudioObjectIsPropertySettable(control.device, &property, &result) == noErr && result.boolValue
    }

    private func uid(of device: AudioDeviceID) -> String? {
        var property = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyDeviceUID,
                                                   mScope: kAudioObjectPropertyScopeGlobal,
                                                   mElement: kAudioObjectPropertyElementMain)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(device, &property, 0, nil, &size, &value) == noErr else { return nil }
        return value?.takeRetainedValue() as String?
    }
}
