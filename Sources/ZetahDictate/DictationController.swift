import ApplicationServices
import AppKit
import AVFoundation
import SwiftUI
import Translation

enum OutputLanguage: String, CaseIterable, Identifiable {
    case original, spanish = "es", english = "en"
    var id: String { rawValue }
    var title: String {
        switch self {
        case .original: return "Mismo idioma"
        case .spanish: return "Español"
        case .english: return "English"
        }
    }
}

@MainActor
final class DictationController: ObservableObject {
    enum Phase: Equatable { case idle, requesting, recording, processing }
    @Published private(set) var phase: Phase = .idle
    @Published var status = "Listo para dictar"
    @Published var lastText = ""
    @Published var accessibilityGranted = AXIsProcessTrusted()
    @Published var microphoneGranted = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
    @Published var language: DictationLanguage = DictationLanguage(rawValue: UserDefaults.standard.string(forKey: "language") ?? "") ?? .spanish {
        didSet { UserDefaults.standard.set(language.rawValue, forKey: "language") }
    }
    @Published var output: OutputLanguage = OutputLanguage(rawValue: UserDefaults.standard.string(forKey: "output") ?? "") ?? .original {
        didSet { UserDefaults.standard.set(output.rawValue, forKey: "output") }
    }
    @Published var insertAutomatically: Bool = UserDefaults.standard.object(forKey: "autoInsert") as? Bool ?? true {
        didSet { UserDefaults.standard.set(insertAutomatically, forKey: "autoInsert") }
    }
    @Published private(set) var elapsed = 0
    @Published var shortcutAvailable = true
    var onPhaseChange: ((Phase) -> Void)?
    private let capture = AudioCapture()
    private let recognizer: Recognizer
    private var target: InsertionTarget?
    private var timer: Timer?
    private var startedAt = Date()
    private var generation = UUID()
    private var lastToggle = Date.distantPast

    init(resources: URL) { recognizer = Recognizer(resources: resources) }

    func warm() {
        Task { 
            do { try await recognizer.warm() }
            catch { if phase == .idle { status = error.localizedDescription } }
        }
    }

    func refreshPermissions() {
        accessibilityGranted = AXIsProcessTrusted()
        microphoneGranted = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
    }

    func requestAccessibility() {
        let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        accessibilityGranted = AXIsProcessTrustedWithOptions(opts)
        if !accessibilityGranted { status = "Autoriza Zetah Dictate en Accesibilidad." }
    }

    func requestMicrophone() {
        Task {
            microphoneGranted = await AVCaptureDevice.requestAccess(for: .audio)
            status = microphoneGranted ? "Micrófono autorizado" : "Activa el acceso al micrófono en Ajustes del Sistema."
        }
    }

    private func setPhase(_ next: Phase) { phase = next; onPhaseChange?(next) }

    func toggle() {
        guard Date().timeIntervalSince(lastToggle) > 0.25 else { return }
        lastToggle = Date()
        if phase == .recording { finish() }
        else if phase == .idle { start() }
    }

    func start() {
        guard phase == .idle else { return }
        refreshPermissions()
        let originalTarget = InsertionTarget.capture()
        generation = UUID()
        let current = generation
        setPhase(.requesting)
        status = "Preparando micrófono…"
        Task { [self] in
            let allowed = await AVCaptureDevice.requestAccess(for: .audio)
            guard current == generation, phase == .requesting else { return }
            microphoneGranted = allowed
            guard allowed else {
                status = "Permite el micrófono en Ajustes del Sistema."
                setPhase(.idle); return
            }
            do {
                try capture.start()
                target = originalTarget
                elapsed = 0; startedAt = Date()
                status = "Escuchando…"
                setPhase(.recording)
                timer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
                    Task { @MainActor in
                        guard let self, self.phase == .recording else { return }
                        self.elapsed = Int(Date().timeIntervalSince(self.startedAt))
                        if self.elapsed >= Int(AudioCapture.durationLimit) { self.finish() }
                    }
                }
            } catch {
                status = "No se pudo iniciar: " + error.localizedDescription
                setPhase(.idle)
            }
        }
    }

    func finish() {
        guard phase == .recording else { return }
        timer?.invalidate(); timer = nil
        let recording = capture.stop(), destination = target
        target = nil
        let sourceLanguage = language, requestedOutput = output
        let shouldInsert = insertAutomatically
        let current = generation
        setPhase(.processing)
        status = "Transcribiendo localmente…"
        Task {
            do {
                let pcm = try await Task.detached(priority: .userInitiated) { try recording.pcm16k() }.value
                let text = try await recognizer.transcribe(pcm, language: sourceLanguage)
                guard current == generation else { return }
                guard !text.isEmpty else {
                    status = "No se detectó voz. Intenta de nuevo."
                    setPhase(.idle); return
                }
                var final = text
                if requestedOutput != .original, requestedOutput.rawValue != sourceLanguage.rawValue {
                    if #available(macOS 26.0, *) {
                        do {
                            let session = TranslationSession(installedSource: .init(identifier: sourceLanguage.rawValue),
                                                             target: .init(identifier: requestedOutput.rawValue))
                            status = "Traduciendo en el Mac…"
                            final = try await session.translate(text).targetText
                        } catch {
                            guard current == generation else { return }
                            lastText = text
                            status = "Traducción no disponible. Se conservó el texto original; prepara los idiomas."
                            setPhase(.idle); return
                        }
                    } else {
                        lastText = text; status = "La traducción requiere macOS 26."; setPhase(.idle); return
                    }
                }
                guard current == generation else { return }
                lastText = final
                if shouldInsert && destination?.paste(final) == true { status = "Texto insertado" }
                else { status = "Texto listo. Puedes copiarlo desde aquí." }
                setPhase(.idle)
            } catch {
                guard current == generation else { return }
                status = "No se pudo transcribir: " + error.localizedDescription
                setPhase(.idle)
            }
        }
    }

    func cancel() {
        generation = UUID()
        timer?.invalidate(); timer = nil
        if phase == .recording { _ = capture.stop() }
        target = nil
        status = "Dictado cancelado"
        setPhase(.idle)
    }

    func copy() {
        guard !lastText.isEmpty else { return }
        InsertionTarget.copy(lastText)
        status = "Copiado al portapapeles"
    }

    func clear() { lastText = ""; status = "Listo para dictar" }
}
