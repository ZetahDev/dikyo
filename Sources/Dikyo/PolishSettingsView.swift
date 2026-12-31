import SwiftUI

struct PolishSettingsView: View {
    @ObservedObject var controller: DictationController
    @State private var models: [String] = []
    @State private var feedback = ""
    @State private var checking = false

    var body: some View {
        Form {
            Section("Pulir el dictado") {
                Picker("Estilo", selection: $controller.polishMode) {
                    ForEach(PolishMode.allCases) { Text($0.title).tag($0) }
                }
                Text("La limpieza ligera elimina solo muletillas iniciales claras. El modelo local intenta mejorar la puntuación y las repeticiones sin cambiar el sentido.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if controller.polishMode == .localModel {
                Section("Modelo en este equipo") {
                    Picker("Modelo", selection: $controller.polishModel) {
                        Text("Seleccionar modelo").tag("")
                        ForEach(models, id: \.self) { Text($0).tag($0) }
                        if !controller.polishModel.isEmpty && !models.contains(controller.polishModel) {
                            Text(controller.polishModel).tag(controller.polishModel)
                        }
                    }
                    Button(checking ? "Comprobando…" : "Buscar modelos locales") {
                        checking = true
                        Task {
                            defer { checking = false }
                            do {
                                models = try await LocalTextModel().availableModels()
                                feedback = models.isEmpty ? "No hay modelos descargados." : "Ollama sin nube: conexión válida."
                            } catch { feedback = "No se pudo comprobar Ollama sin nube. Revisa la configuración." }
                        }
                    }.disabled(checking)
                    Text(feedback).font(.caption).foregroundStyle(.secondary)
                    Text("Requiere Ollama con la nube desactivada. Dikyo no descarga modelos ni usa servicios remotos. Si el modelo falla, conserva el dictado original.")
                        .font(.caption).foregroundStyle(.secondary)
                    Link("Configurar Ollama sin nube", destination: URL(string: "https://docs.ollama.com/faq#how-do-i-disable-ollamas-cloud-features")!)
                }
                AppWritingSettingsSection(controller: controller)
            }
        }
        .formStyle(.grouped)
        .disabled(controller.phase != .idle)
        .frame(minWidth: 470, minHeight: 360)
    }
}
