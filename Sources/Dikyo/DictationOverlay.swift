import AppKit
import SwiftUI

/// A floating, non-activating panel: it never takes the focus from the target editor.
private final class FloatingDictationPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

@MainActor
final class DictationOverlay {
    private let panel: NSPanel
    private let controller: DictationController
    private var hideTask: Task<Void, Never>?
    private var screen: NSScreen?

    init(controller: DictationController) {
        self.controller = controller
        panel = FloatingDictationPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.contentViewController = NSHostingController(rootView: OverlayContent(controller: controller, dismiss: { [weak panel] in panel?.orderOut(nil) }))
    }

    func update(_ phase: DictationController.Phase) {
        hideTask?.cancel()
        if phase == .requesting {
            let point = NSEvent.mouseLocation
            screen = NSScreen.screens.first(where: { $0.frame.contains(point) }) ?? NSScreen.main
        }
        if phase == .idle && controller.overlayResult == nil && controller.activeSuggestion == nil && !controller.captureInterrupted && controller.editPreview == nil {
            hide()
            return
        }

        let needsCopy = phase == .idle && controller.overlayResult != .inserted && controller.overlayHasText
        let needsSuggestion = phase == .idle && controller.activeSuggestion != nil
        let needsEdit = phase == .idle && controller.editPreview != nil
        let width: CGFloat = needsEdit ? 420 : (needsCopy || needsSuggestion ? 365 : 320)
        let height: CGFloat = needsEdit ? 205 : (needsCopy || needsSuggestion ? 112 : 54)
        let display = screen ?? NSScreen.main
        guard let visible = display?.visibleFrame else { return }
        let rect = NSRect(x: visible.midX - width / 2, y: visible.minY + 14, width: width, height: height)
        panel.setFrame(rect, display: true)
        panel.orderFrontRegardless()
        if phase == .idle && !needsCopy && !needsSuggestion && !needsEdit {
            hideTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(self?.controller.captureInterrupted == true ? 7 : 2))
                guard !Task.isCancelled else { return }
                self?.hide()
            }
        }
    }

    func hide() { panel.orderOut(nil) }
}

private struct OverlayContent: View {
    @ObservedObject var controller: DictationController
    let dismiss: () -> Void
    var body: some View {
        Group {
            switch controller.phase {
            case .requesting:
                HStack(spacing: 12) {
                    ProgressView().controlSize(.small)
                    Text("Preparando micrófono…").font(.subheadline.weight(.medium))
                    Spacer(minLength: 0)
                    iconButton("xmark", label: "Cancelar") { controller.cancel() }
                }
            case .recording:
                HStack(spacing: 12) {
                    iconButton("xmark", label: "Cancelar dictado") { controller.cancel() }
                        .help("Cancelar dictado (Esc)")
                    Image(systemName: "waveform")
                        .foregroundStyle(.red)
                        .font(.system(size: 22, weight: .semibold))
                        .symbolEffect(.variableColor.iterative, options: .repeating)
                        .accessibilityHidden(true)
                    Text(controller.mode == .translate ? "Traducir" : (controller.mode == .edit ? "Edición" : "Escuchando")).font(.subheadline.weight(.semibold))
                    Text(String(format: "%02d:%02d", controller.elapsed / 60, controller.elapsed % 60))
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                    Button { controller.finish() } label: {
                        Image(systemName: "checkmark").font(.system(size: 15, weight: .bold))
                            .frame(width: 32, height: 32).background(.white, in: Circle()).foregroundStyle(.black)
                    }.buttonStyle(.plain).accessibilityLabel("Finalizar dictado")
                }
            case .processing:
                HStack(spacing: 12) {
                    ProgressView().controlSize(.small)
                    Text(controller.status).font(.subheadline.weight(.medium)).lineLimit(1)
                    Spacer(minLength: 0)
                    iconButton("xmark", label: "Cancelar") { controller.cancel() }
                }
            case .idle:
                if let edit = controller.editPreview {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Label("Revisar edición", systemImage: "pencil.and.outline").font(.headline)
                            Spacer()
                            iconButton("xmark", label: "Descartar edición") { controller.dismissEdit() }
                        }
                        ScrollView {
                            Text(edit.result).font(.body).frame(maxWidth: .infinity, alignment: .leading)
                        }.frame(maxHeight: 108)
                        HStack {
                            Button("Copiar") { controller.copy(); dismiss() }
                            Spacer()
                            Button("Reemplazar selección") { controller.applyEdit() }
                                .buttonStyle(.borderedProminent)
                        }
                    }
                } else if let suggestion = controller.activeSuggestion {
                    VStack(alignment: .leading, spacing: 7) {
                        HStack {
                            Label("¿Añadir al diccionario?", systemImage: "text.book.closed")
                                .font(.caption.weight(.semibold))
                            Spacer()
                            iconButton("xmark", label: "Descartar") { controller.resolveSuggestion(suggestion, accept: false) }
                        }
                        Text("\(suggestion.original) → \(suggestion.corrected)")
                            .font(.subheadline).lineLimit(1)
                        Button {
                            controller.resolveSuggestion(suggestion, accept: true)
                        } label: {
                            Label("Aprender corrección", systemImage: "checkmark").frame(maxWidth: .infinity)
                        }.buttonStyle(.borderedProminent).tint(.indigo)
                    }
                } else if controller.overlayResult == .inserted {
                    HStack(spacing: 10) {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                        Text(controller.status).font(.subheadline.weight(.semibold)).lineLimit(2)
                    }.frame(maxWidth: .infinity)
                } else if controller.overlayHasText {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text(controller.status).font(.caption.weight(.semibold)).lineLimit(2)
                            Spacer()
                            iconButton("xmark", label: "Cerrar") { dismiss() }
                        }
                        Text(controller.lastText).font(.caption).lineLimit(1).foregroundStyle(.secondary)
                        Button {
                            controller.copy()
                            dismiss()
                        } label: {
                            Label("Copiar texto", systemImage: "doc.on.doc")
                                .frame(maxWidth: .infinity)
                        }.buttonStyle(.borderedProminent).tint(.indigo)
                    }
                } else {
                    HStack(spacing: 8) {
                        Image(systemName: "info.circle")
                        Text(controller.status).font(.caption).lineLimit(2)
                        Spacer(minLength: 0)
                        iconButton("xmark", label: "Cerrar") { dismiss() }
                    }
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 24))
        .overlay(RoundedRectangle(cornerRadius: 24).strokeBorder(.white.opacity(0.20)))
        .padding(2)
    }

    private func iconButton(_ symbol: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 12, weight: .bold))
                .frame(width: 29, height: 29).background(.secondary.opacity(0.16), in: Circle())
        }.buttonStyle(.plain).accessibilityLabel(label)
    }
}
