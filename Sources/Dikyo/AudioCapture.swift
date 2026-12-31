import AVFoundation
import CoreAudio
import Foundation

struct Recording: Sendable {
    let samples: [Float]
    let sampleRate: Double

    func pcm16k() throws -> [Float] {
        guard !samples.isEmpty, sampleRate > 0 else { return [] }
        if sampleRate == 16000 { return samples }
        guard let from = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sampleRate, channels: 1, interleaved: false),
              let to = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16000, channels: 1, interleaved: false),
              let converter = AVAudioConverter(from: from, to: to),
              let input = AVAudioPCMBuffer(pcmFormat: from, frameCapacity: AVAudioFrameCount(samples.count)),
              let output = AVAudioPCMBuffer(pcmFormat: to, frameCapacity: AVAudioFrameCount(ceil(Double(samples.count) * 16000 / sampleRate)) + 1024) else {
            throw DictationError.audio("No se pudo convertir el audio a 16 kHz.")
        }
        input.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { ptr in
            input.floatChannelData![0].update(from: ptr.baseAddress!, count: ptr.count)
        }
        var provided = false
        var error: NSError?
        let status = converter.convert(to: output, error: &error) { _, state in
            if provided { state.pointee = .endOfStream; return nil }
            provided = true; state.pointee = .haveData; return input
        }
        guard status != .error, let data = output.floatChannelData else {
            throw error ?? DictationError.audio("Falló la conversión de audio.") as NSError
        }
        return Array(UnsafeBufferPointer(start: data[0], count: Int(output.frameLength)))
    }

    static func readFile(_ url: URL) throws -> Recording {
        let file = try AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false)
        guard file.length > 0, file.length <= AVAudioFramePosition(file.processingFormat.sampleRate * 600),
              let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)) else {
            throw DictationError.audio("Archivo vacío o superior a 10 minutos.")
        }
        try file.read(into: buffer)
        guard let channels = buffer.floatChannelData else { throw DictationError.audio("Formato de audio no compatible.") }
        let count = Int(buffer.frameLength), c = Int(buffer.format.channelCount)
        let samples = (0..<count).map { index in
            (0..<c).reduce(Float(0)) { $0 + channels[$1][index] } / Float(c)
        }
        return Recording(samples: samples, sampleRate: buffer.format.sampleRate)
    }
}

/// Detects a stopped engine or missing PCM callbacks, including silent microphones.
/// The latter still emit valid buffers; their amplitude is not used to infer health.
struct CaptureWatchdog {
    private(set) var lastFrame: TimeInterval
    static let timeout: TimeInterval = 3

    mutating func receivedFrames(at now: TimeInterval) { lastFrame = now }

    func interrupted(engineRunning: Bool, now: TimeInterval) -> Bool {
        !engineRunning || now - lastFrame >= Self.timeout
    }
}

// The recording buffer is guarded because AVAudioEngine invokes its tap on an audio thread.
final class AudioCapture: @unchecked Sendable {
    private var engine = AVAudioEngine()
    private var selectedDevice: AudioDeviceID?
    private var monitorOnly = false
    private var level = 0.0
    private let lock = NSLock()
    private var samples: [Float] = []
    private var rate: Double = 0
    private var recording = false
    private var maximumFrames = 0
    private var watchdog = CaptureWatchdog(lastFrame: 0)
    static let durationLimit: TimeInterval = 300

    func start(device: String = MicrophoneDevices.systemDefault, preview: Bool = false) throws {
        // A fresh engine follows the current system input; explicit choices are scoped to this engine.
        engine = AVAudioEngine()
        let input = engine.inputNode
        selectedDevice = try MicrophoneDevices.configure(input, selection: device)
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            throw DictationError.audio("No hay un micrófono disponible.")
        }
        lock.lock()
        samples = []; rate = format.sampleRate; monitorOnly = preview; level = 0
        maximumFrames = Int(rate * Self.durationLimit); recording = true
        watchdog = CaptureWatchdog(lastFrame: ProcessInfo.processInfo.systemUptime)
        lock.unlock()
        input.installTap(onBus: 0, bufferSize: 2048, format: format) { [weak self] buffer, _ in
            self?.append(buffer)
        }
        do {
            engine.prepare()
            try engine.start()
        } catch {
            input.removeTap(onBus: 0)
            lock.lock(); recording = false; samples = []; lock.unlock()
            throw error
        }
    }

    private func append(_ buffer: AVAudioPCMBuffer) {
        guard let channels = buffer.floatChannelData else { return }
        let c = Int(buffer.format.channelCount)
        lock.lock(); defer { lock.unlock() }
        guard recording else { return }
        if buffer.frameLength > 0 { watchdog.receivedFrames(at: ProcessInfo.processInfo.systemUptime) }
        if monitorOnly {
            var sum = 0.0
            for ch in 0..<c {
                for i in 0..<Int(buffer.frameLength) {
                    let value = Double(channels[ch][i]); sum += value * value
                }
            }
            level = MicrophoneMeter.level(sumSquares: sum, count: Int(buffer.frameLength) * c)
            return
        }
        let count = min(Int(buffer.frameLength), maximumFrames - samples.count)
        guard count > 0 else { return }
        if c == 1 {
            samples.append(contentsOf: UnsafeBufferPointer(start: channels[0], count: count))
        } else {
            for i in 0..<count {
                var value: Float = 0
                for ch in 0..<c { value += channels[ch][i] }
                samples.append(value / Float(c))
            }
        }
    }

    // Called on the main actor; only frame timestamps are updated on the audio thread.
    func hasInterrupted() -> Bool {
        let running = engine.isRunning && (selectedDevice == nil || MicrophoneDevices.currentDevice(engine.inputNode) == selectedDevice)
        lock.lock(); defer { lock.unlock() }
        return recording && watchdog.interrupted(engineRunning: running, now: ProcessInfo.processInfo.systemUptime)
    }

    func meterLevel() -> Double {
        lock.lock(); defer { lock.unlock() }
        return level
    }

    func stop() -> Recording {
        engine.stop()
        engine.inputNode.removeTap(onBus: 0)
        lock.lock(); defer { lock.unlock() }
        recording = false
        let result = Recording(samples: samples, sampleRate: rate)
        samples = []; level = 0; selectedDevice = nil
        return result
    }
}
