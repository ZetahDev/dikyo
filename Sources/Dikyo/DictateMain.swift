import Carbon
import ApplicationServices
import AppKit
import SwiftUI
import Foundation
import os

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private var item: NSStatusItem!
    private var popover: NSPopover!
    private var hotKey: HotKey?
    private let shortcuts = ShortcutPreferences()
    private var settingsWindow: NSWindow?
    private var controller: DictationController!
    private var overlay: DictationOverlay!
    private var activityObserver: NSObjectProtocol?
    private var suspendObservers: [NSObjectProtocol] = []

    private var historyTimer: Timer?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        let resources = Bundle.main.resourceURL ?? URL(fileURLWithPath: ".assets")
        controller = DictationController(resources: resources)
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.target = self
        item.button?.action = #selector(togglePopover)
        item.button?.toolTip = "Dikyo · Dictado y traducción local"
        updateIcon(.idle)
        popover = NSPopover()
        popover.behavior = .transient
        popover.contentViewController = NSHostingController(rootView: DictateView(controller: controller, shortcuts: shortcuts, onSettings: { [weak self] in self?.openSettings() }, onQuit: { NSApp.terminate(nil) }))
        overlay = DictationOverlay(controller: controller)
        controller.onPhaseChange = { [weak self] phase in
            guard let self else { return }
            if phase == .idle || phase == .processing { self.hotKey?.sessionEnded() }
            let escapeStatus = self.hotKey?.setEscapeEnabled(phase == .recording)
            if let escapeStatus, escapeStatus != noErr {
                Logger(subsystem: "com.zetahdev.ZetahDictate", category: "lifecycle").warning("Esc shortcut unavailable: \(escapeStatus, privacy: .public)")
            }
            self.updateIcon(phase)
            self.overlay.update(phase)
        }
        hotKey = HotKey(onCancel: { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.controller.phase == .recording else { return }
                self.controller.cancel()
            }
        }, behavior: { [weak self] in
            MainActor.assumeIsolated { self?.shortcuts.behavior ?? .toggle }
        }, canBegin: { [weak self] in
            MainActor.assumeIsolated { self?.controller.phase == .idle }
        }) { [weak self] action in
            // Carbon hotkeys and the press-scoped timer run on the main run loop.
            // Handle edges in delivery order, including a fast release during the
            // asynchronous microphone-permission request.
            MainActor.assumeIsolated {
                guard let self else { return }
                switch action {
                case .toggle(let mode), .begin(let mode):
                    if self.popover.isShown { self.popover.performClose(nil) }
                    if case .begin = action {
                        self.controller.start(mode: mode)
                        if self.controller.phase == .idle { self.hotKey?.sessionEnded() }
                    }
                    else { self.controller.toggle(mode: mode) }
                case .end:
                    if self.controller.phase == .requesting { self.controller.cancel() }
                    else if self.controller.phase == .recording { self.controller.finish() }
                case .cancel:
                    if self.controller.phase == .requesting || self.controller.phase == .recording {
                        self.controller.cancel()
                    }
                }
            }
        }
        if let hotKey { shortcuts.bind(to: hotKey) }
        let available = shortcuts.available.count
        let total = shortcuts.bindings.count
        Logger(subsystem: "com.zetahdev.ZetahDictate", category: "lifecycle").notice("Application started; registered \(available, privacy: .public)/\(total, privacy: .public) shortcuts")
        activityObserver = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.controller.refreshPermissions() }
        }
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.sessionDidResignActiveNotification] {
            suspendObservers.append(NSWorkspace.shared.notificationCenter.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.hotKey?.cancelHold()
                    if self.controller.phase != .idle { self.controller.cancel() }
                }
            })
        }
        Logger(subsystem: "com.zetahdev.ZetahDictate", category: "lifecycle").notice("Permission check: accessibility=\(AXIsProcessTrusted(), privacy: .public)")
        controller.offerVolumeRecovery()
        controller.warm()
        historyTimer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.controller.history.prune() }
        }
        if !UserDefaults.standard.bool(forKey: "didShowWelcome") {
            UserDefaults.standard.set(true, forKey: "didShowWelcome")
            DispatchQueue.main.async { [weak self] in self?.togglePopover() }
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !popover.isShown { togglePopover() }
        return false
    }

    @objc private func togglePopover() {
        if popover.isShown { popover.performClose(nil) }
        else if let button = item.button {
            controller.refreshPermissions()
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        }
    }

    private func openSettings() {
        guard controller.phase == .idle else { return }
        popover.performClose(nil)
        if settingsWindow == nil {
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 520, height: 420),
                                  styleMask: [.titled, .closable, .miniaturizable, .resizable],
                                  backing: .buffered, defer: false)
            window.title = "Configuración · Dikyo"
            window.isReleasedWhenClosed = false
            window.delegate = self
            window.contentViewController = NSHostingController(rootView: TabView {
                ShortcutSettingsView(preferences: shortcuts, window: { [weak window] in window })
                    .tabItem { Label("Atajos", systemImage: "keyboard") }
                VocabularySettingsView(store: controller.vocabulary)
                    .tabItem { Label("Diccionario", systemImage: "text.book.closed") }
                AudioSettingsView(controller: controller)
                    .tabItem { Label("Audio", systemImage: "speaker.wave.2") }
                PolishSettingsView(controller: controller)
                    .tabItem { Label("Redacción", systemImage: "text.alignleft") }

                HistorySettingsView(store: controller.history)
                    .tabItem { Label("Historial", systemImage: "clock") }
            }.padding(.top, 12))
            window.center()
            settingsWindow = window
        }
        NSApp.activate(ignoringOtherApps: true)
        settingsWindow?.makeKeyAndOrderFront(nil)
    }

    func windowDidResignKey(_ notification: Notification) {
        if let window = notification.object as? NSWindow, window === settingsWindow {
            shortcuts.cancel()
            controller.microphones.stop(message: "Prueba detenida al salir de Configuración. Pulsa Probar para intentarlo de nuevo.")
        }
    }

    func windowWillClose(_ notification: Notification) {
        if let window = notification.object as? NSWindow, window === settingsWindow { shortcuts.cancel(); controller.microphones.stop() }
    }

    private func updateIcon(_ phase: DictationController.Phase) {
        let name: String
        switch phase {
        case .idle: name = "waveform"
        case .recording: name = "mic.circle.fill"
        case .requesting, .processing: name = "ellipsis.circle"
        }
        let symbol: NSImage?
        if phase == .idle, let url = Bundle.main.url(forResource: "DikyoMark", withExtension: "png"),
           let mark = NSImage(contentsOf: url) {
            mark.size = NSSize(width: 18, height: 18)
            mark.accessibilityDescription = "Dikyo"
            symbol = mark
        } else {
            symbol = NSImage(systemSymbolName: name, accessibilityDescription: "Dikyo")
        }
        symbol?.isTemplate = true
        item.button?.image = symbol
        item.button?.contentTintColor = phase == .recording ? .systemRed : nil
    }

    func applicationWillTerminate(_ notification: Notification) {
        historyTimer?.invalidate()
        controller.cancel()
        hotKey?.resetPresses()
        for observer in suspendObservers { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
        if let activityObserver { NSWorkspace.shared.notificationCenter.removeObserver(activityObserver) }
    }
}

@main
struct DictateMain {
    @MainActor static func main() {
        let args = CommandLine.arguments
        if args.count >= 2 && args[1] == "--transcribe" {
            guard args.count == 5, let lang = DictationLanguage(rawValue: args[3]) else {
                fputs("Usage: Dikyo --transcribe AUDIO LANG MODEL_DIRECTORY\n", stderr); exit(2)
            }
            do {
                let recording = try Recording.readFile(URL(fileURLWithPath: args[2]))
                let recognizer = Recognizer(resources: URL(fileURLWithPath: args[4]))
                let start = Date()
                let text = try recognizer.transcribeSynchronously(recording.pcm16k(), language: lang)
                print(text)
                fputs(String(format: "Audio %.2fs; transcripción %.3fs\n", Double(recording.samples.count) / recording.sampleRate, Date().timeIntervalSince(start)), stderr)
            } catch { fputs(error.localizedDescription + "\n", stderr); exit(1) }
            return
        }
        let app = NSApplication.shared
        guard let instanceLock = AppInstanceLock() else {
            let existing = NSRunningApplication.runningApplications(withBundleIdentifier: Bundle.main.bundleIdentifier ?? "")
                .first { $0.processIdentifier != ProcessInfo.processInfo.processIdentifier }
            if let existing { existing.activate(options: []) }
            else {
                let alert = NSAlert()
                alert.messageText = "Dikyo no pudo abrirse."
                alert.informativeText = "Ya hay una instancia abierta o no se pudo bloquear el almacenamiento local."
                alert.runModal()
            }
            return
        }
        let delegate = AppDelegate()
        app.delegate = delegate
        withExtendedLifetime((delegate, instanceLock)) { app.run() }
    }
}
