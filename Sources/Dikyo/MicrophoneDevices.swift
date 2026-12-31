import AVFoundation
import CoreAudio
import AudioToolbox
import Foundation

struct MicrophoneDevice: Identifiable, Equatable {
    let id: String
    let name: String
    let deviceID: AudioDeviceID
}

enum MicrophoneDevices {
    static let systemDefault = ""
    static let defaultLabel = "Predeterminado del sistema"

    static func available() -> [MicrophoneDevice] {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        let system = AudioObjectID(kAudioObjectSystemObject)
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr, size > 0 else { return [] }
        var devices = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        let status = devices.withUnsafeMutableBytes {
            AudioObjectGetPropertyData(system, &address, 0, nil, &size, $0.baseAddress!)
        }
        guard status == noErr else { return [] }
        return devices.compactMap { deviceID -> MicrophoneDevice? in
            var input = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreams,
                                                   mScope: kAudioDevicePropertyScopeInput,
                                                   mElement: kAudioObjectPropertyElementMain)
            var bytes: UInt32 = 0
            guard AudioObjectGetPropertyDataSize(deviceID, &input, 0, nil, &bytes) == noErr, bytes > 0,
                  let uid = string(deviceID, selector: kAudioDevicePropertyDeviceUID),
                  let name = string(deviceID, selector: kAudioObjectPropertyName) else { return nil }
            return MicrophoneDevice(id: uid, name: name, deviceID: deviceID)
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    static func resolve(_ selection: String, in devices: [MicrophoneDevice]) throws -> AudioDeviceID? {
        if selection == systemDefault { return nil }
        guard let device = devices.first(where: { $0.id == selection }) else {
            throw DictationError.audio("El micrófono seleccionado no está conectado. Elige otro o reconéctalo.")
        }
        return device.deviceID
    }

    static func configure(_ node: AVAudioInputNode, selection: String) throws -> AudioDeviceID? {
        if selection == systemDefault { return nil }
        guard var device = try resolve(selection, in: available()) else { return nil }
        guard let unit = node.audioUnit else {
            throw DictationError.audio("No se pudo configurar el micrófono seleccionado.")
        }
        let status = AudioUnitSetProperty(unit, kAudioOutputUnitProperty_CurrentDevice,
                                          kAudioUnitScope_Global, 0, &device,
                                          UInt32(MemoryLayout<AudioDeviceID>.size))
        guard status == noErr, currentDevice(node) == device else {
            throw DictationError.audio("No se pudo abrir el micrófono seleccionado. Comprueba que esté conectado.")
        }
        return device
    }

    static func currentDevice(_ node: AVAudioInputNode) -> AudioDeviceID? {
        guard let unit = node.audioUnit else { return nil }
        var device: AudioDeviceID = 0
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        guard AudioUnitGetProperty(unit, kAudioOutputUnitProperty_CurrentDevice,
                                   kAudioUnitScope_Global, 0, &device, &size) == noErr,
              device != 0 else { return nil }
        return device
    }

    private static func string(_ device: AudioDeviceID, selector: AudioObjectPropertySelector) -> String? {
        var address = AudioObjectPropertyAddress(mSelector: selector,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var value: CFString?
        var size = UInt32(MemoryLayout<CFString?>.size)
        let status = withUnsafeMutablePointer(to: &value) {
            AudioObjectGetPropertyData(device, &address, 0, nil, &size, $0)
        }
        guard status == noErr else { return nil }
        return value as String?
    }
}

enum MicrophoneMeter {
    // Normalize RMS from -60 dBFS (silent) to 0 dBFS (full-scale).
    static func level(sumSquares: Double, count: Int) -> Double {
        guard count > 0, sumSquares.isFinite, sumSquares > 0 else { return 0 }
        let rms = sqrt(sumSquares / Double(count))
        return min(1, max(0, (20 * log10(rms) + 60) / 60))
    }
}

enum MicrophonePreviewState: Equatable {
    case idle, requesting, listening, stopping
}

enum MicrophonePreviewPolicy {
    static let timeout: TimeInterval = 30
    static func mayStart(preview: MicrophonePreviewState, dictationIdle: Bool) -> Bool {
        preview == .idle && dictationIdle
    }
    static func acceptsAuthorization(state: MicrophonePreviewState, generation: UUID, token: UUID) -> Bool {
        state == .requesting && generation == token
    }
    static func expired(start: TimeInterval, now: TimeInterval) -> Bool { now - start >= timeout }
}
