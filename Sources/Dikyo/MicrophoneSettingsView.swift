import SwiftUI

struct MicrophoneSettingsView: View {
    @ObservedObject var preview: MicrophonePreview
    let dictationIdle: Bool

    var body: some View {
        Picker("Entrada", selection: $preview.selection) {
            Text(MicrophoneDevices.defaultLabel).tag(MicrophoneDevices.systemDefault)
            ForEach(preview.devices) { device in
                Text(device.name).tag(device.id)
            }
            if preview.disconnected {
                Text("Micrófono desconectado").tag(preview.selection)
            }
        }
        .disabled(preview.active)
        HStack {
            Button(preview.active ? "Detener" : "Probar micrófono") {
                if preview.active { preview.stop() }
                else { preview.start(dictationIdle: dictationIdle) }
            }
            .disabled(!dictationIdle || (preview.disconnected && !preview.active))
            ProgressView(value: preview.level)
                .accessibilityLabel("Nivel de entrada")
                .accessibilityValue("\(Int(preview.level * 100)) %")
        }
        Text(preview.message)
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        Text("La prueba dura hasta 30 segundos. No se guarda ni transcribe audio.")
            .font(.caption)
            .foregroundStyle(.secondary)
            .task {
                preview.refresh()
                while !Task.isCancelled {
                    do { try await Task.sleep(for: .seconds(1)) } catch { return }
                    preview.refresh()
                }
            }
            .onDisappear { preview.stop() }
    }
}
