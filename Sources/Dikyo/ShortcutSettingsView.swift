import AppKit
import SwiftUI

struct ShortcutSettingsView: View {
    @ObservedObject var preferences: ShortcutPreferences
    let window: () -> NSWindow?

    var body: some View {
        ScrollView {
        VStack(alignment: .leading, spacing: 20) {
            HStack(spacing: 12) {
                Image(systemName: "keyboard")
                    .font(.system(size: 24, weight: .medium))
                    .foregroundStyle(.indigo)
                    .frame(width: 46, height: 46)
                    .background(.indigo.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
                VStack(alignment: .leading, spacing: 4) {
                    Text("Atajos de teclado").font(.title2.weight(.semibold))
                    Text("Controla cómo activas el dictado y la traducción.").foregroundStyle(.secondary)
                }
            }
            VStack(alignment: .leading, spacing: 6) {
                Picker("Modo de activación", selection: $preferences.behavior) {
                    ForEach(ShortcutBehavior.allCases) { behavior in Text(behavior.title).tag(behavior) }
                }
                .disabled(preferences.editing != nil)
                Text("En modo mantener pulsado, suelta la tecla principal para finalizar. Esc cancela la grabación.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            ForEach(DictationMode.allCases) { mode in
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Label(mode.title, systemImage: mode == .dictate ? "mic" : (mode == .translate ? "globe" : "pencil"))
                            .font(.headline)
                        Spacer()
                        Button { preferences.begin(mode: mode, window: window()) } label: {
                            Label("Añadir atajo", systemImage: "plus")
                        }.disabled(preferences.editing != nil)
                    }
                    ForEach(preferences.shortcuts(for: mode)) { binding in
                        HStack(spacing: 10) {
                            Image(systemName: preferences.isAvailable(binding) ? "checkmark.circle.fill" : "exclamationmark.circle")
                                .foregroundStyle(preferences.isAvailable(binding) ? Color.green : Color.orange)
                                .accessibilityLabel(preferences.isAvailable(binding) ? "Disponible" : "No disponible")
                            Text(binding.display).font(.system(.body, design: .monospaced).weight(.medium))
                            Spacer()
                            Button("Cambiar") { preferences.begin(mode: mode, editing: binding.id, window: window()) }
                                .disabled(preferences.editing != nil)
                            Button(role: .destructive) { preferences.remove(binding) } label: {
                                Image(systemName: "minus.circle")
                            }
                            .buttonStyle(.borderless)
                            .accessibilityLabel("Eliminar atajo \(binding.display)")
                            .disabled(preferences.shortcuts(for: mode).count <= 1 || preferences.editing != nil)
                        }
                        .padding(10)
                        .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
                    }
                }
            }

            if let editing = preferences.editing {
                VStack(alignment: .leading, spacing: 7) {
                    HStack {
                        Image(systemName: "keyboard")
                        Text("Presiona el nuevo atajo para \(editing.mode.title.lowercased())").font(.headline)
                        Spacer()
                        Button("Cancelar") { preferences.cancel() }
                    }
                    Text("Usa Control, Opción o Comando junto con otra tecla. Esc cancela.").font(.caption).foregroundStyle(.secondary)
                }.padding(12).background(.indigo.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
            }
            if let message = preferences.message {
                Text(message).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Divider()
            HStack {
                Text("El sistema avisa si la combinación ya está en uso.")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Restaurar originales") { preferences.reset() }.disabled(preferences.editing != nil)
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(minWidth: 470, minHeight: 360)
    }
}
