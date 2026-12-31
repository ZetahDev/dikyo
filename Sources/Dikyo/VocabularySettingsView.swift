import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct VocabularySettingsView: View {
    @ObservedObject var store: VocabularyStore
    @State private var spelling = ""
    @State private var alias = ""
    @State private var search = ""

    private var filtered: [VocabularyEntry] {
        guard !search.isEmpty else { return store.entries }
        return store.entries.filter {
            $0.spelling.localizedCaseInsensitiveContains(search) || $0.spokenForm.localizedCaseInsensitiveContains(search)
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 15) {
                VStack(alignment: .leading, spacing: 5) {
                    Label("Diccionario personal", systemImage: "text.book.closed")
                        .font(.title2.weight(.semibold))
                    Text("Ayuda a Dikyo a reconocer nombres, siglas y términos técnicos.")
                        .foregroundStyle(.secondary).font(.callout)
                }
                Toggle("Sugerir correcciones después de dictar", isOn: $store.learnCorrections)
                if store.learnCorrections {
                    Picker("Tiempo de observación", selection: $store.observationSeconds) {
                        Text("15 segundos").tag(15)
                        Text("30 segundos").tag(30)
                    }.pickerStyle(.segmented)
                    Text("Solo tras el pegado confirmado, observa ese mismo fragmento durante el tiempo elegido. Se detiene si cambias de campo; solo guarda correcciones que aceptes.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Divider()
                if !store.pending.isEmpty {
                    Text("Sugerencias").font(.headline)
                    ForEach(store.pending) { suggestion in
                        HStack {
                            VStack(alignment: .leading) {
                                Text(suggestion.corrected).font(.body.weight(.medium))
                                Text("Antes: " + suggestion.original).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("Guardar") { store.accept(suggestion) }
                            Button("Descartar") { store.dismiss(suggestion) }
                        }.padding(9).background(.quaternary, in: RoundedRectangle(cornerRadius: 7))
                    }
                    Divider()
                }
                Text("Nueva palabra").font(.headline)
                TextField("Cómo debe escribirse (ej. TinyASR)", text: $spelling)
                    .textFieldStyle(.roundedBorder)
                TextField("Cómo se reconoce mal (opcional)", text: $alias)
                    .textFieldStyle(.roundedBorder)
                Button {
                    if store.add(spelling: spelling, alias: alias) { spelling = ""; alias = "" }
                } label: { Label("Añadir al diccionario", systemImage: "plus") }
                    .buttonStyle(.borderedProminent)
                    .disabled(spelling.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                if !store.message.isEmpty { Text(store.message).font(.caption).foregroundStyle(.secondary) }
                Divider()
                HStack {
                    Text("Tus palabras").font(.headline)
                    Spacer()
                    Text("\(store.entries.count)").foregroundStyle(.secondary).font(.caption)
                }
                HStack {
                    Button { importDictionary() } label: {
                        Label("Importar", systemImage: "square.and.arrow.down")
                    }
                    Button { exportDictionary() } label: {
                        Label("Exportar", systemImage: "square.and.arrow.up")
                    }
                }
                Text("Archivo JSON compatible con Windows. La importación conserva tus palabras existentes; no incluye audio, historial ni ajustes.")
                    .font(.caption).foregroundStyle(.secondary)
                TextField("Buscar palabra", text: $search).textFieldStyle(.roundedBorder)
                if filtered.isEmpty {
                    Text(store.entries.isEmpty ? "Todavía no hay palabras guardadas." : "Sin resultados.")
                        .foregroundStyle(.secondary).font(.callout)
                }
                ForEach(filtered) { entry in
                    HStack {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(entry.spelling).font(.body.weight(.medium)).textSelection(.enabled)
                            if entry.spokenForm != entry.spelling {
                                Text("Reconoce: " + entry.spokenForm).font(.caption).foregroundStyle(.secondary)
                            }
                            Text(entry.learned ? "Aprendida" : "Manual").font(.caption2).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button(role: .destructive) { store.remove(entry) } label: { Image(systemName: "trash") }
                            .buttonStyle(.borderless)
                            .accessibilityLabel("Eliminar \(entry.spelling)")
                    }
                    .padding(9)
                    .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
                }
                Text("El diccionario permanece en tu Mac. El audio y los textos completos nunca se guardan.")
                    .font(.caption2).foregroundStyle(.secondary)
            }.padding(24)
            .frame(maxWidth: .infinity, alignment: .leading)
        }.frame(minWidth: 470, minHeight: 360)
    }

    private func importDictionary() {
        let panel = NSOpenPanel()
        panel.title = "Importar diccionario Dikyo"
        panel.allowedContentTypes = [.json]
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url {
            store.importDictionary(from: url)
        }
    }

    private func exportDictionary() {
        let panel = NSSavePanel()
        panel.title = "Exportar diccionario Dikyo"
        panel.nameFieldStringValue = "dikyo-dictionary.json"
        panel.allowedContentTypes = [.json]
        if panel.runModal() == .OK, let url = panel.url {
            store.exportDictionary(to: url)
        }
    }

}
