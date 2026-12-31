import SwiftUI

struct HistorySettingsView: View {
    @ObservedObject var store: HistoryStore
    @State private var query = ""
    @State private var confirmClear = false
    @State private var confirmDisable = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Toggle("Guardar historial local", isOn: Binding(get: { store.enabled }, set: { value in
                if value { store.setEnabled(true) }
                else { confirmDisable = true }
            }))
            Text("Opcional. Guarda solo texto, nunca audio, en este Mac. Se omiten campos protegidos o no verificables y patrones de credenciales. No es posible detectar todos los datos sensibles; desactívalo para dictados privados.")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Picker("Conservar", selection: Binding(get: { store.retentionDays }, set: store.setRetention)) {
                    Text("24 horas").tag(1)
                    Text("7 días").tag(7)
                    Text("30 días").tag(30)
                }.disabled(!store.enabled)
                Spacer()
                Button("Borrar todo", role: .destructive) { confirmClear = true }
                    .disabled(store.entries.isEmpty && store.message == nil)
            }
            TextField("Buscar dictados", text: $query).disabled(!store.enabled)
            if let message = store.message {
                Text(message).font(.caption).foregroundStyle(.red)
            }
            if store.search(query).isEmpty {
                Spacer()
                Text(store.enabled ? "Sin dictados guardados" : "Historial desactivado")
                    .foregroundStyle(.secondary).frame(maxWidth: .infinity)
                Spacer()
            } else {
                List(store.search(query)) { entry in
                    VStack(alignment: .leading, spacing: 6) {
                        Text(entry.date.formatted(date: .abbreviated, time: .shortened))
                            .font(.caption).foregroundStyle(.secondary)
                        Text(entry.text).textSelection(.enabled)
                        HStack {
                            Spacer()
                            Button("Copiar") { InsertionTarget.copy(entry.text) }
                            Button("Eliminar", role: .destructive) { store.remove(entry.id) }
                        }.buttonStyle(.borderless)
                    }.padding(.vertical, 4)
                }
            }
            Text("Máximo 200 dictados / 1 MiB. Sin sincronización.")
                .font(.caption2).foregroundStyle(.secondary)
        }.padding(16)
        .onAppear { store.prune() }
        .confirmationDialog("¿Borrar todo el historial?", isPresented: $confirmClear) {
            Button("Borrar todo", role: .destructive) { store.clear() }
        }
        .confirmationDialog("¿Desactivar y borrar todo el historial?", isPresented: $confirmDisable) {
            Button("Desactivar y borrar", role: .destructive) { store.setEnabled(false) }
        }
    }
}
