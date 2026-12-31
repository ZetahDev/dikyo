import SwiftUI

struct AudioSettingsView: View {
    @ObservedObject var controller: DictationController

    var body: some View {
        Form {
            Section("Micrófono") {
                MicrophoneSettingsView(preview: controller.microphones, dictationIdle: controller.phase == .idle)
            }
            Section("Durante el dictado") {
                Toggle("Reducir el volumen de otras aplicaciones", isOn: $controller.duckAudio)
                Picker("Conservar volumen", selection: $controller.duckFraction) {
                    Text("5 %").tag(0.05)
                    Text("15 %").tag(0.15)
                    Text("30 %").tag(0.30)
                    Text("50 %").tag(0.50)
                }
                .disabled(!controller.duckAudio)
                Text("Se reduce temporalmente el volumen de la salida actual, sin modificar el micrófono. Al terminar o cancelar, regresa a su nivel anterior si no lo cambiaste manualmente.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Section("Avisos") {
                Toggle("Sonidos de inicio y fin", isOn: $controller.soundEnabled)
            }
        }
        .formStyle(.grouped)
        .disabled(controller.phase != .idle)
        .frame(minWidth: 470, minHeight: 360)
    }
}
