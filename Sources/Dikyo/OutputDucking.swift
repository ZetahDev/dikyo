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

    struct Recovery: Codable, Equatable {
        let uid: String
        let selector: UInt32
        let element: UInt32
        let original: Float
        let lowered: Float

        var valid: Bool {
            !uid.isEmpty && original.isFinite && lowered.isFinite &&
                (0...1).contains(lowered) && lowered < original && original <= 1
        }
    }

    protocol VolumeAccess {
        func outputControls() -> [Control]
        func resolve(_ recovery: Recovery) -> Control?
        func read(_ control: Control) -> Float?
        func write(_ volume: Float, to control: Control) -> Bool
    }

    protocol Journal {
        func load() throws -> [Recovery]
        func save(_ records: [Recovery]) throws
    }

    private let access: any VolumeAccess
    private let journal: any Journal
    private var changes: [Recovery] = []

    init(access: any VolumeAccess = CoreAudioVolume(), journal: any Journal = FileVolumeJournal()) {
        self.access = access
        self.journal = journal
    }

    var hasPendingRecovery: Bool {
        guard changes.isEmpty else { return false }
        return (try? journal.load().isEmpty == false) ?? false
    }

    /// A crash leaves a write-ahead record. The next instance requires an explicit decision.
    @discardableResult
    func recover(restore: Bool) -> Bool {
        guard changes.isEmpty, let records = try? journal.load() else { return false }
        do {
            let unresolved = restore ? recoverableRemainder(records) : []
            try journal.save(unresolved)
            return unresolved.isEmpty
        } catch { return false }
    }

    /// Never change a device unless the write-ahead record has been persisted first.
    func begin(fraction: Float) {
        guard changes.isEmpty, fraction.isFinite, (0..<1).contains(fraction),
              let records = try? journal.load(), records.isEmpty else { return }
        for control in access.outputControls() {
            guard let original = access.read(control), original.isFinite, original > 0, original <= 1 else { continue }
            let lowered = original * fraction
            let record = Recovery(uid: control.uid, selector: control.selector, element: control.element,
                                  original: original, lowered: lowered)
            do { try journal.save(changes + [record]) } catch { break }
            changes.append(record)
            guard access.write(lowered, to: control) else { continue }
            // If the driver quantizes, update the record with the verified actual level.
            if let applied = access.read(control), applied.isFinite, (0...1).contains(applied) {
                if abs(applied - original) < 0.0005 {
                    changes.removeLast()
                    try? journal.save(changes)
                } else if applied < original {
                    let actual = Recovery(uid: record.uid, selector: record.selector, element: record.element,
                                          original: original, lowered: applied)
                    let updated = Array(changes.dropLast()) + [actual]
                    do {
                        try journal.save(updated)
                        changes = updated
                    } catch {
                        // If the new applied level cannot be journaled, undo it now, if still owned.
                        if let current = access.read(control), abs(current - applied) < 0.0005 {
                            if access.write(original, to: control) {
                                changes.removeLast()
                                try? journal.save(changes)
                            }
                        }
                        break
                    }
                }
            }
        }
    }

    func end() {
        guard !changes.isEmpty else { return }
        let unresolved = recoverableRemainder(changes)
        changes.removeAll()
        try? journal.save(unresolved)
    }

    private func recoverableRemainder(_ records: [Recovery]) -> [Recovery] {
        records.filter { record in
            guard record.valid else { return false }
            guard let control = access.resolve(record), let actual = access.read(control), actual.isFinite else { return true }
            // A manually changed level, including the original level, is never overwritten.
            guard abs(actual - record.lowered) < 0.0005 else { return false }
            guard access.write(record.original, to: control),
                  let restored = access.read(control), restored.isFinite else { return true }
            return abs(restored - record.lowered) < 0.0005
        }
    }

    deinit { end() }
}

extension OutputDucking.VolumeAccess {
    func resolve(_ recovery: OutputDucking.Recovery) -> OutputDucking.Control? {
        outputControls().first { $0.uid == recovery.uid && $0.selector == recovery.selector && $0.element == recovery.element }
    }
}

/// An atomic file replacement leaves either the previous complete record or the next one.
final class FileVolumeJournal: OutputDucking.Journal {
    private let url: URL
    private var lockFD: Int32 = -1

    init(directory support: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Dikyo", isDirectory: true)) {
        url = support.appendingPathComponent("volume-recovery.json")
        do {
            try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
            lockFD = open(support.appendingPathComponent("volume-recovery.lock").path, O_CREAT | O_RDWR, S_IRUSR | S_IWUSR)
            if lockFD >= 0 && flock(lockFD, LOCK_EX | LOCK_NB) != 0 { close(lockFD); lockFD = -1 }
        } catch { }
    }

    func load() throws -> [OutputDucking.Recovery] {
        guard lockFD >= 0 else { throw CocoaError(.fileReadNoPermission) }
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        let data = try Data(contentsOf: url)
        guard data.count <= 64 * 1024 else { throw CocoaError(.fileReadCorruptFile) }
        let records = try JSONDecoder().decode([OutputDucking.Recovery].self, from: data)
        guard records.allSatisfy(\.valid), records.count <= 2 else { throw CocoaError(.fileReadCorruptFile) }
        return records
    }

    func save(_ records: [OutputDucking.Recovery]) throws {
        guard lockFD >= 0 else { throw CocoaError(.fileWriteNoPermission) }
        if records.isEmpty {
            if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
        } else {
            try JSONEncoder().encode(records).write(to: url, options: .atomic)
        }
    }

    deinit { if lockFD >= 0 { close(lockFD) } }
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

    func resolve(_ recovery: OutputDucking.Recovery) -> Control? {
        let supported = recovery.selector == kAudioDevicePropertyVolumeScalar && recovery.element <= 2 ||
            recovery.selector == kAudioHardwareServiceDeviceProperty_VirtualMainVolume && recovery.element == kAudioObjectPropertyElementMain
        guard supported else { return nil }
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices,
                                                  mScope: kAudioObjectPropertyScopeGlobal,
                                                  mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        let system = AudioObjectID(kAudioObjectSystemObject)
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr,
              size > 0 else { return nil }
        var devices = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.stride)
        let status = devices.withUnsafeMutableBytes { bytes in
            AudioObjectGetPropertyData(system, &address, 0, nil, &size, bytes.baseAddress!)
        }
        guard status == noErr, let device = devices.first(where: { uid(of: $0) == recovery.uid }) else { return nil }
        return Control(device: device, uid: recovery.uid, selector: recovery.selector, element: recovery.element)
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
