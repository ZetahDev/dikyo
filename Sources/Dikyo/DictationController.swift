import ApplicationServices
import AppKit
import AVFoundation
import SwiftUI
import Translation
import os

enum OutputLanguage: String, CaseIterable, Identifiable {
    case original, spanish = "es", english = "en"
    var id: String { rawValue }
    static func translationTarget(source: DictationLanguage, preferred: OutputLanguage) -> OutputLanguage {
        if preferred != .original, preferred.rawValue != source.rawValue { return preferred }
        return source == .english ? .spanish : .english
    }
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
    @Published var output: OutputLanguage = OutputLanguage(rawValue: UserDefaults.standard.string(forKey: "output") ?? "") ?? .english {
        didSet { UserDefaults.standard.set(output.rawValue, forKey: "output") }
    }
    @Published var insertAutomatically: Bool = UserDefaults.standard.object(forKey: "autoInsert") as? Bool ?? true {
        didSet { UserDefaults.standard.set(insertAutomatically, forKey: "autoInsert") }
    }
    @Published var soundEnabled: Bool = UserDefaults.standard.object(forKey: "soundEnabled") as? Bool ?? true {
        didSet { UserDefaults.standard.set(soundEnabled, forKey: "soundEnabled") }
    }
    @Published var duckAudio: Bool = UserDefaults.standard.object(forKey: "duckAudio") as? Bool ?? true {
        didSet { UserDefaults.standard.set(duckAudio, forKey: "duckAudio") }
    }
    @Published var duckFraction: Double = UserDefaults.standard.object(forKey: "duckFraction") as? Double ?? 0.15 {
        didSet { UserDefaults.standard.set(duckFraction, forKey: "duckFraction") }
    }
    @Published var polishMode: PolishMode = PolishMode(rawValue: UserDefaults.standard.string(forKey: "polishMode") ?? "") ?? .off {
        didSet { UserDefaults.standard.set(polishMode.rawValue, forKey: "polishMode") }
    }
    @Published var polishModel: String = UserDefaults.standard.string(forKey: "polishModel") ?? "" {
        didSet { UserDefaults.standard.set(polishModel, forKey: "polishModel") }
    }
    @Published var appWritingStyles: Bool = UserDefaults.standard.bool(forKey: "appWritingStyles") {
        didSet { UserDefaults.standard.set(appWritingStyles, forKey: "appWritingStyles") }
    }
    @Published private(set) var appStyleOverrides = AppWritingContext.validatedOverrides(
        UserDefaults.standard.dictionary(forKey: "appStyleOverrides") as? [String: String] ?? [:]
    ) {
        didSet { UserDefaults.standard.set(appStyleOverrides.mapValues(\.rawValue), forKey: "appStyleOverrides") }
    }
    private var activeWritingStyle: WritingStyle = .general
    private var activePolishMode: PolishMode = .off
    private var activePolishModel = ""
    private var polishTask: Task<String, Error>?
    private let outputDucking = OutputDucking()
    private var recoveringVolume = false
    @Published private(set) var overlayResult: InsertionResult?
    @Published private(set) var overlayHasText = false
    @Published private(set) var captureInterrupted = false
    @Published private(set) var editPreview: EditPreview?
    private var activeSelection: SelectedTextSnapshot?
    struct EditPreview {
        let target: InsertionTarget
        let selection: SelectedTextSnapshot
        let result: String
    }
    private let sound = SoundFeedback()
    let vocabulary = VocabularyStore()
    let history = HistoryStore()
    private var historyTicket: UUID?
    private let correctionObserver = CorrectionObserver()
    @Published private(set) var activeSuggestion: CorrectionSuggestion?
    @Published private(set) var elapsed = 0
    @Published private(set) var mode: DictationMode = .dictate
    @Published private(set) var activeOutput: OutputLanguage = .original
    @Published private(set) var translationReady = false
    var translationTarget: OutputLanguage { OutputLanguage.translationTarget(source: language, preferred: output) }
    private var activeSource: DictationLanguage = .spanish
    private var activeAutoInsert = true
    var onPhaseChange: ((Phase) -> Void)?
    let microphones = MicrophonePreview()
    private let capture = AudioCapture()
    private let recognizer: Recognizer
    private var target: InsertionTarget?
    private var timer: Timer?
    private var startedAt = Date()
    private var generation = UUID()
    private var lastToggle = Date.distantPast

    init(resources: URL) {
        recognizer = Recognizer(resources: resources)
        vocabulary.onDisabled = { [weak self] in
            guard let self else { return }
            self.correctionObserver.stop()
            self.activeSuggestion = nil
            self.onPhaseChange?(self.phase)
        }
    }

    func offerVolumeRecovery() {
        guard outputDucking.hasPendingRecovery else { return }
        recoveringVolume = true
        defer { recoveringVolume = false }
        let alert = NSAlert()
        alert.messageText = "¿Recuperar el volumen anterior?"
        alert.informativeText = "Dikyo detectó una reducción de volumen pendiente. Solo lo restaurará en el mismo dispositivo si sigue en el nivel reducido por Dikyo. Si lo cambiaste manualmente, no lo modificará."
        alert.addButton(withTitle: "Restaurar")
        alert.addButton(withTitle: "Conservar actual")
        NSApp.activate(ignoringOtherApps: true)
        if !outputDucking.recover(restore: alert.runModal() == .alertFirstButtonReturn) {
            status = "No se pudo completar la recuperación del volumen. Vuelve a abrir Dikyo para intentarlo."
        }
    }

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
        if !accessibilityGranted { status = "Autoriza Dikyo en Accesibilidad." }
    }

    func requestMicrophone() {
        Task {
            microphoneGranted = await AVCaptureDevice.requestAccess(for: .audio)
            status = microphoneGranted ? "Micrófono autorizado" : "Activa el acceso al micrófono en Ajustes del Sistema."
        }
    }

    private func setPhase(_ next: Phase) { phase = next; onPhaseChange?(next) }

    func toggle(mode requestedMode: DictationMode = .dictate) {
        guard Date().timeIntervalSince(lastToggle) > 0.25 else { return }
        lastToggle = Date()
        if phase == .recording { finish() }
        else if phase == .idle { start(mode: requestedMode) }
    }

    func refreshTranslationAvailability() async {
        let source = language
        let target = translationTarget
        let availability = await LanguageAvailability().status(from: .init(identifier: source.rawValue), to: .init(identifier: target.rawValue))
        guard source == language, target == translationTarget else { return }
        translationReady = availability == .installed
    }

    @discardableResult
    func setAppStyleOverride(_ raw: String, to style: WritingStyle) -> Bool {
        guard let key = AppWritingContext.identifier(raw),
              appStyleOverrides[key] != nil || appStyleOverrides.count < AppWritingContext.maximumOverrides
        else { return false }
        appStyleOverrides[key] = style
        return true
    }

    func removeAppStyleOverride(_ key: String) { appStyleOverrides.removeValue(forKey: key) }

    func start(mode requestedMode: DictationMode = .dictate) {
        guard phase == .idle, !recoveringVolume else { return }
        microphones.stop(message: "Prueba detenida para dictar.")
        correctionObserver.stop()
        activeSuggestion = nil; editPreview = nil; activeSelection = nil
        mode = requestedMode
        activeSource = language
        activeOutput = requestedMode == .translate ? translationTarget : .original
        activeAutoInsert = insertAutomatically
        activePolishMode = polishMode; activePolishModel = polishModel
        activeWritingStyle = AppWritingContext.capture(
            enabled: appWritingStyles && polishMode == .localModel && requestedMode == .dictate,
            overrides: appStyleOverrides, identity: AppWritingContext.foregroundIdentity
        )
        refreshPermissions()
        overlayResult = nil; overlayHasText = false; captureInterrupted = false
        let originalTarget = InsertionTarget.capture()
        if requestedMode == .edit {
            guard !polishModel.isEmpty, let selection = originalTarget?.selectedText() else {
                status = polishModel.isEmpty ? "Selecciona un modelo local en Configuración → Redacción." : "Selecciona texto editable antes de usar el atajo."
                captureInterrupted = true
                setPhase(.idle)
                return
            }
            activeSelection = selection
        }
        historyTicket = requestedMode != .edit && history.enabled ? history.begin(safeTarget: originalTarget?.permitsHistory() == true) : nil
        generation = UUID()
        let current = generation
        status = "Preparando micrófono…"
        setPhase(.requesting)
        Task { [self] in
            let allowed = await AVCaptureDevice.requestAccess(for: .audio)
            guard current == generation, phase == .requesting else { return }
            microphoneGranted = allowed
            guard allowed else {
                status = "Permite el micrófono en Ajustes del Sistema."
                setPhase(.idle); return
            }
            do {
                if duckAudio { outputDucking.begin(fraction: Float(duckFraction)) }
                try capture.start(device: microphones.selection)
                target = originalTarget
                elapsed = 0; startedAt = Date()
                status = mode == .translate ? "Traducir a \(activeOutput.title)" : (mode == .edit ? "Indica cómo editar el texto…" : "Escuchando…")
                setPhase(.recording)
                if soundEnabled { sound.play(.start) }
                timer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
                    Task { @MainActor in
                        guard let self, self.phase == .recording, current == self.generation else { return }
                        if self.capture.hasInterrupted() {
                            self.interruptCapture()
                            return
                        }
                        self.elapsed = Int(Date().timeIntervalSince(self.startedAt))
                        if self.elapsed >= Int(AudioCapture.durationLimit) { self.finish() }
                    }
                }
            } catch {
                outputDucking.end()
                status = "No se pudo iniciar: " + error.localizedDescription
                setPhase(.idle)
            }
        }
    }

    func finish() {
        guard phase == .recording else { return }
        if capture.hasInterrupted() { interruptCapture(); return }
        timer?.invalidate(); timer = nil
        let recording = capture.stop(), destination = target
        let ticket = historyTicket
        historyTicket = nil
        outputDucking.end()
        if soundEnabled { sound.play(.stop) }
        target = nil
        let sourceLanguage = activeSource, requestedOutput = activeOutput
        let shouldInsert = activeAutoInsert
        let requestedPolish = activePolishMode, model = activePolishModel, writingStyle = activeWritingStyle
        let selection = activeSelection
        activeSelection = nil
        let entries = vocabulary.entries
        let hints = VocabularyRules.hints(entries)
        let current = generation
        status = "Transcribiendo localmente…"
        setPhase(.processing)
        Task { [self] in
            do {
                let pcm = try await Task.detached(priority: .userInitiated) { try recording.pcm16k() }.value
                let rawText = try await recognizer.transcribe(pcm, language: sourceLanguage, vocabulary: hints)
                let text = VocabularyRules.apply(entries, to: rawText)
                guard current == generation else { return }
                guard !text.isEmpty else {
                    status = "No se detectó voz. Intenta de nuevo."
                    setPhase(.idle); return
                }
                if let selection, let destination {
                    status = "Editando con el modelo local…"
                    do {
                        let payload = try VoiceEdit.payload(selected: selection.text, directive: text)
                        let task = Task { try await LocalTextModel().transform(payload, instruction: VoiceEdit.instruction, model: model, preserveWhitespace: true) }
                        polishTask = task
                        let result = try await task.value
                        guard current == generation else { return }
                        polishTask = nil
                        lastText = result
                        if result == selection.text {
                            status = "El modelo no propuso cambios."
                            captureInterrupted = true
                        } else {
                            presentEditPreview(EditPreview(target: destination, selection: selection, result: result))
                        }
                        setPhase(.idle)
                    } catch {
                        guard current == generation else { return }
                        polishTask = nil
                        status = "No se pudo editar con el modelo local. El texto seleccionado sigue intacto."
                        captureInterrupted = true
                        setPhase(.idle)
                    }
                    return
                }
                var final = text
                var polishFallback = false
                if requestedOutput == .original {
                    switch requestedPolish {
                    case .off: break
                    case .light: final = LightPolish.apply(text)
                    case .localModel:
                        status = "Puliendo en el Mac…"
                        let task = Task { try await LocalTextModel().polish(text, model: model, style: writingStyle) }
                        polishTask = task
                        do { final = try await task.value }
                        catch { polishFallback = true }
                        guard current == generation else { return }
                        polishTask = nil
                    }
                }
                if requestedOutput != .original, requestedOutput.rawValue != sourceLanguage.rawValue {
                    if #available(macOS 26.0, *) {
                        do {
                            let session = TranslationSession(installedSource: .init(identifier: sourceLanguage.rawValue),
                                                             target: .init(identifier: requestedOutput.rawValue))
                            status = "Traduciendo en el Mac…"
                            final = try await session.translate(text).targetText
                        } catch {
                            guard current == generation else { return }
                            lastText = text; overlayResult = .eventUnavailable; overlayHasText = true
                            status = "Traducción no disponible. Prepara los idiomas en el menú."
                            setPhase(.idle); return
                        }
                    } else {
                        lastText = text; overlayResult = .eventUnavailable; overlayHasText = true
                        status = "La traducción requiere macOS 26."; setPhase(.idle); return
                    }
                }
                guard current == generation else { return }
                lastText = final
                refreshPermissions()
                let result: InsertionResult
                if !shouldInsert { result = .disabled }
                else if !accessibilityGranted { result = .noPermission }
                else if let destination {
                    var scope: CorrectionScope?
                    let learn = requestedOutput == .original && vocabulary.learnCorrections
                    result = await destination.paste(final, isCurrent: { current == generation },
                                                     onVerified: learn ? { scope = $0 } : nil)
                    if current == generation, let scope, vocabulary.learnCorrections {
                        correctionObserver.begin(scope: scope, target: destination, seconds: vocabulary.observationSeconds) { [weak self] suggestion in
                            guard let self, self.vocabulary.propose(suggestion) else { return }
                            if self.phase == .idle, self.activeSuggestion == nil {
                                self.activeSuggestion = suggestion
                                self.onPhaseChange?(.idle)
                            }
                        }
                    }
                }
                else { result = .noField }
                guard current == generation else { return }
                // Only a successful, non-cancelled recognition in the original
                // verified non-sensitive editor may be stored. No failed translation.
                if ticket != nil, HistoryPrivacy.permitsTransformation(source: rawText, output: final),
                   result != .secureField, result != .focusChanged, result != .noPermission, result != .noField {
                    history.record(final, permission: ticket, safeTarget: destination?.permitsHistory() == true)
                }
                overlayResult = result
                overlayHasText = result != .inserted
                status = polishFallback ? (result == .inserted ? "Texto original insertado (modelo local no disponible)" : result.message + " · Se conservó el original.") : result.message
                Logger(subsystem: "com.zetahdev.ZetahDictate", category: "insertion").notice("Final outcome: \(result.rawValue, privacy: .public)")
                setPhase(.idle)
            } catch {
                guard current == generation else { return }
                status = "No se pudo transcribir: " + error.localizedDescription
                setPhase(.idle)
            }
        }
    }

    private func interruptCapture() {
        guard phase == .recording else { return }
        cleanUpCapture(interrupted: true)
    }

    func cancel() {
        microphones.stop()
        cleanUpCapture(interrupted: false)
    }

    private func cleanUpCapture(interrupted: Bool) {
        generation = UUID()
        polishTask?.cancel(); polishTask = nil
        correctionObserver.stop()
        activeSuggestion = nil; editPreview = nil; activeSelection = nil
        timer?.invalidate(); timer = nil
        let wasRecording = phase == .recording
        if wasRecording { _ = capture.stop() }
        outputDucking.end()
        if wasRecording && soundEnabled { sound.play(.stop) }
        overlayResult = nil; overlayHasText = false
        target = nil
        historyTicket = nil
        captureInterrupted = interrupted
        if interrupted {
            status = "El micrófono se desconectó o dejó de responder. Intenta dictar de nuevo."
        } else {
            status = "Dictado cancelado"
        }
        setPhase(.idle)
    }

    func presentEditPreview(_ edit: EditPreview) {
        editPreview = edit
        lastText = edit.result
        status = "Revisa el resultado antes de reemplazar."
    }

    func applyEdit() {
        guard phase == .idle, let edit = editPreview else { return }
        editPreview = nil
        overlayHasText = true
        guard edit.target.selectedText() == edit.selection else {
            overlayResult = .focusChanged
            status = "La selección cambió. Copia el resultado si lo necesitas."
            onPhaseChange?(.idle)
            return
        }
        let current = UUID()
        generation = current
        status = "Reemplazando selección…"
        setPhase(.processing)
        Task {
            let outcome = await edit.target.paste(edit.result, isCurrent: {
                self.generation == current && edit.target.selectedText() == edit.selection
            }, replacement: edit.selection)
            guard self.generation == current else { return }
            overlayResult = outcome
            overlayHasText = outcome != .inserted
            status = outcome.message
            setPhase(.idle)
        }
    }

    func dismissEdit() {
        editPreview = nil
        overlayHasText = false
        overlayResult = nil
        lastText = ""
        onPhaseChange?(.idle)
    }

    func copy() {
        guard !lastText.isEmpty else { return }
        InsertionTarget.copy(lastText)
        let usedEditPreview = editPreview != nil
        editPreview = nil
        status = "Copiado al portapapeles"
        if usedEditPreview && phase == .idle { onPhaseChange?(.idle) }
    }

    func resolveSuggestion(_ suggestion: CorrectionSuggestion, accept: Bool) {
        if accept { vocabulary.accept(suggestion) } else { vocabulary.dismiss(suggestion) }
        activeSuggestion = vocabulary.pending.first
        if activeSuggestion == nil { overlayResult = nil; overlayHasText = false }
        onPhaseChange?(phase)
    }

    func clear() {
        editPreview = nil
        lastText = ""
        overlayHasText = false
        overlayResult = nil
        captureInterrupted = false
        status = "Listo para dictar"
        if phase == .idle { onPhaseChange?(.idle) }
    }
}
