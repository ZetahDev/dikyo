import SwiftUI

struct AppWritingSettingsSection: View {
    @ObservedObject var controller: DictationController
    @State private var identity = ""
    @State private var style: WritingStyle = .general
    @State private var feedback = ""

    var body: some View {
        Section("Estilo por aplicación") {
            Toggle("Adaptar el estilo a la aplicación activa", isOn: $controller.appWritingStyles)
            Text("Opcional. Al iniciar el dictado se consulta únicamente el identificador de la app activa. El modelo recibe solo una instrucción fija de estilo; nunca el identificador, títulos de ventana ni documentos.")
                .font(.caption).foregroundStyle(.secondary)
            if controller.appWritingStyles {
                Text("Chats personales y de trabajo, correo, desarrollo y general. Las apps desconocidas y los navegadores usan General salvo que los configures.")
                    .font(.caption).foregroundStyle(.secondary)
                TextField("Identificador (ej. com.apple.mail)", text: $identity)
                    .accessibilityLabel("Identificador de aplicación")
                Picker("Estilo", selection: $style) {
                    ForEach(WritingStyle.allCases) { Text($0.title).tag($0) }
                }
                Button("Guardar estilo para esta aplicación") {
                    if controller.setAppStyleOverride(identity, to: style) {
                        identity = ""
                        feedback = "Estilo guardado."
                    } else {
                        feedback = "Introduce un identificador válido (máximo 200 caracteres, sin rutas). Límite: 100 aplicaciones."
                    }
                }
                Text(feedback).font(.caption).foregroundStyle(.secondary)
                ForEach(controller.appStyleOverrides.keys.sorted(), id: \.self) { key in
                    HStack {
                        VStack(alignment: .leading) {
                            Text(key).font(.caption).lineLimit(2)
                            Text(controller.appStyleOverrides[key]?.title ?? "").foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Editar") {
                            identity = key
                            style = controller.appStyleOverrides[key] ?? .general
                        }
                        Button(role: .destructive) { controller.removeAppStyleOverride(key) } label: {
                            Label("Quitar", systemImage: "trash").labelStyle(.iconOnly)
                        }
                        .accessibilityLabel("Quitar estilo para \(key)")
                    }
                }
            }
        }
    }
}
