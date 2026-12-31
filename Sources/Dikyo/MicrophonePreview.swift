import AVFoundation
import Foundation
import SwiftUI

@MainActor
final class MicrophonePreview: ObservableObject {
    @Published private(set) var devices: [MicrophoneDevice] = []
    @Published var selection: String = UserDefaults.standard.string(forKey: "microphoneUID") ?? "" {
        didSet {
            UserDefaults.standard.set(selection, forKey: "microphoneUID")
            if oldValue != selection {
                stop(message: "Micrófono cambiado.")
                message = disconnected ? "Micrófono desconectado. Elige otro." : "Micrófono seleccionado. Puedes comprobar su nivel."
            }
        }
    }
    @Published private(set) var state: MicrophonePreviewState = .idle
    @Published private(set) var level = 0.0
    @Published private(set) var message = "Pulsa Probar para verificar el nivel de entrada."
    private let capture = AudioCapture()
    private var generation = UUID()
    private var timer: Timer?
    private var started: TimeInterval = 0

    var active: Bool { state != .idle }
    var disconnected: Bool { !selection.isEmpty && !devices.contains { $0.id == selection } }

    func refresh() {
        let wasDisconnected = disconnected
        let current = MicrophoneDevices.available()
        if devices != current { devices = current }
        if disconnected && active { stop(message: "El micrófono seleccionado se desconectó.") }
        else if disconnected && message != "Micrófono desconectado. Elige otro." {
            message = "Micrófono desconectado. Elige otro."
        } else if !disconnected && wasDisconnected {
            message = "Micrófono disponible. Puedes comprobar su nivel."
        }
    }

    func start(dictationIdle: Bool) {
        guard MicrophonePreviewPolicy.mayStart(preview: state, dictationIdle: dictationIdle) else { return }
        refresh()
        guard !disconnected else { message = "Micrófono desconectado. Elige otro."; return }
        state = .requesting
        message = "Comprobando permiso del micrófono…"
        let token = UUID()
        generation = token
        Task { @MainActor [weak self] in
            let authorized = await AVCaptureDevice.requestAccess(for: .audio)
            guard let self, MicrophonePreviewPolicy.acceptsAuthorization(state: self.state, generation: self.generation, token: token) else { return }
            guard authorized else { self.stop(message: "Permite el micrófono en Ajustes del Sistema."); return }
            do {
                try self.capture.start(device: self.selection, preview: true)
                self.started = ProcessInfo.processInfo.systemUptime
                self.state = .listening
                self.message = "Habla normalmente. Solo se calcula el nivel de entrada."
                self.timer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
                    Task { @MainActor in
                        guard let self, self.generation == token, self.state == .listening else { return }
                        if self.capture.hasInterrupted() {
                            self.stop(message: "Se perdió la señal del micrófono. Intenta de nuevo.")
                        } else if MicrophonePreviewPolicy.expired(start: self.started, now: ProcessInfo.processInfo.systemUptime) {
                            self.stop(message: "Prueba finalizada (30 segundos).")
                        } else {
                            self.level = self.capture.meterLevel()
                        }
                    }
                }
            } catch {
                self.stop(message: error.localizedDescription)
            }
        }
    }

    func stop(message: String = "Prueba finalizada.") {
        let wasListening = state == .listening
        let wasActive = active
        generation = UUID()
        timer?.invalidate(); timer = nil
        if wasListening { state = .stopping; _ = capture.stop() }
        level = 0
        state = .idle
        if wasActive { self.message = message }
        else if disconnected { self.message = "Micrófono desconectado. Elige otro." }
    }
}
