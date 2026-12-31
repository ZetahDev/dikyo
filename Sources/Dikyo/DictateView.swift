import SwiftUI
import AppKit
import Translation

struct DictateView: View {
    @ObservedObject var controller: DictationController
    @ObservedObject var shortcuts: ShortcutPreferences
    let onSettings: () -> Void
    let onQuit: () -> Void
    @State private var translationConfig: TranslationSession.Configuration?
    @State private var translationStatus = ""
    private var busy: Bool { controller.phase != .idle }
    private var isRecording: Bool { controller.phase == .recording }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 11) {
                Image(nsImage: NSApplication.shared.applicationIconImage)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: 50, height: 50)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Dikyo").font(.headline)
                    Text("TinyASR · 100% dictado local").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button(action: onSettings) { Image(systemName: "gearshape") }
                    .buttonStyle(.borderless)
                    .help("Configuración")
                    .accessibilityLabel("Configuración de atajos")
                    .disabled(busy)
                Button(action: onQuit) { Image(systemName: "power") }
                    .buttonStyle(.borderless)
                    .help("Salir")
                    .accessibilityLabel("Salir de Dikyo")
            }
            HStack(spacing: 8) {
                Circle().fill(isRecording ? Color.red : (busy ? .orange : .green)).frame(width: 8, height: 8)
                Text(controller.status).font(.subheadline).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                if isRecording {
                    Text(String(format: "%02d:%02d", controller.elapsed / 60, controller.elapsed % 60)).monospacedDigit().font(.caption)
                }
            }
            .padding(10)
            .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))

            HStack(spacing: 8) {
                Button {
                    controller.toggle()
                } label: {
                    Label(isRecording ? "Transcribir" : "Dictar", systemImage: isRecording ? "stop.fill" : "mic.fill")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent).controlSize(.large)
                .tint(isRecording ? .red : .indigo)
                .disabled(busy && !isRecording)
                if busy {
                    Button("Cancelar") { controller.cancel() }.controlSize(.large)
                } else {
                    Button { controller.toggle(mode: .translate) } label: {
                        Label("Traducir", systemImage: "globe")
                            .frame(maxWidth: .infinity)
                    }.controlSize(.large)
                }
            }
            VStack(spacing: 6) {
                shortcutRow("Dictar", mode: .dictate)
                shortcutRow("Traducir", mode: .translate)
                shortcutRow("Editar selección", mode: .edit)
            }

            Divider()
            VStack(alignment: .leading, spacing: 9) {
                Picker("Hablo en", selection: $controller.language) {
                    ForEach(DictationLanguage.allCases) { language in Text(language.title).tag(language) }
                }
                Picker("Traducir a", selection: Binding(
                    get: { controller.translationTarget },
                    set: { controller.output = $0 }
                )) {
                    ForEach(OutputLanguage.allCases.filter { $0 != .original && $0.rawValue != controller.language.rawValue }) { language in
                        Text(language.title).tag(language)
                    }
                }
                if !controller.translationReady {
                    if #available(macOS 26.0, *) {
                        Button("Preparar idiomas sin conexión") {
                            translationStatus = "Preparando idiomas…"
                            let source = Locale.Language(identifier: controller.language.rawValue)
                            let target = Locale.Language(identifier: controller.translationTarget.rawValue)
                            if translationConfig?.source == source, translationConfig?.target == target { translationConfig?.invalidate() }
                            else { translationConfig = .init(source: source, target: target) }
                        }.buttonStyle(.link).font(.caption)
                    }
                    if !translationStatus.isEmpty { Text(translationStatus).font(.caption).foregroundStyle(.secondary) }
                }
                Toggle("Insertar texto automáticamente", isOn: $controller.insertAutomatically)
                    .font(.subheadline)
                Toggle("Avisos sonoros", isOn: $controller.soundEnabled).font(.subheadline)
                Text("Solo inserta si sigues en el mismo campo. Nunca envía mensajes por ti.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            .disabled(busy)
            if !controller.microphoneGranted || !controller.accessibilityGranted {
                Divider()
                VStack(alignment: .leading, spacing: 8) {
                    Text("Permisos de macOS").font(.caption.bold()).foregroundStyle(.secondary)
                    if !controller.microphoneGranted {
                        Button("Permitir micrófono") { controller.requestMicrophone() }.buttonStyle(.link)
                    }
                    if !controller.accessibilityGranted {
                        Button("Permitir inserción de texto") { controller.requestAccessibility() }.buttonStyle(.link)
                    }
                    Button("Comprobar permisos") { controller.refreshPermissions() }.buttonStyle(.link)
                }
                .disabled(busy)
            }
            Divider()
            HStack {
                Text("Último dictado").font(.caption.bold()).foregroundStyle(.secondary)
                Spacer()
                Button("Copiar") { controller.copy() }.disabled(controller.lastText.isEmpty)
                Button("Limpiar") { controller.clear() }.disabled(controller.lastText.isEmpty)
            }
            ScrollView {
                Text(controller.lastText.isEmpty ? "Aquí aparecerá tu texto." : controller.lastText)
                    .font(.body)
                    .foregroundStyle(controller.lastText.isEmpty ? .secondary : .primary)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
            }
            .frame(height: 99)
            .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
            Text("Nunca se guardan grabaciones. Historial opcional en Configuración.").font(.caption2).foregroundStyle(.secondary)
        }
        .padding(16)
        .frame(width: 365)
        .onAppear { controller.refreshPermissions() }
        .task(id: controller.language.rawValue + controller.translationTarget.rawValue) {
            await controller.refreshTranslationAvailability()
        }
        .translationTask(translationConfig) { session in
            do {
                try await session.prepareTranslation()
                translationStatus = "Idiomas preparados."
                await controller.refreshTranslationAvailability()
            } catch { translationStatus = "No se pudieron preparar los idiomas." }
        }
    }

    private func shortcutRow(_ title: String, mode: DictationMode) -> some View {
        HStack {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Spacer()
            if let binding = shortcuts.shortcuts(for: mode).first {
                if !shortcuts.isAvailable(binding) { Text("Ocupado").font(.caption2).foregroundStyle(.orange) }
                Text(binding.display).font(.system(.caption, design: .monospaced)).padding(5)
                    .background(.quaternary, in: RoundedRectangle(cornerRadius: 5))
                if shortcuts.shortcuts(for: mode).count > 1 {
                    Text("+\(shortcuts.shortcuts(for: mode).count - 1)").font(.caption2).foregroundStyle(.secondary)
                }
            }
        }
    }

}
