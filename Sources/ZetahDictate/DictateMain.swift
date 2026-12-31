import Carbon
import ApplicationServices
import AppKit
import SwiftUI
import Foundation
import os

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var item: NSStatusItem!
    private var popover: NSPopover!
    private var hotKey: HotKey?
    private var controller: DictationController!
    private var overlay: DictationOverlay!
    private var activityObserver: NSObjectProtocol?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        let resources = Bundle.main.resourceURL ?? URL(fileURLWithPath: ".assets")
        controller = DictationController(resources: resources)
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.target = self
        item.button?.action = #selector(togglePopover)
        item.button?.toolTip = "Zetah Dictate · Ctrl + Opción + Espacio"
        updateIcon(.idle)
        popover = NSPopover()
        popover.behavior = .transient
        popover.contentViewController = NSHostingController(rootView: DictateView(controller: controller, onQuit: { NSApp.terminate(nil) }))
        overlay = DictationOverlay(controller: controller)
        controller.onPhaseChange = { [weak self] phase in
            self?.updateIcon(phase)
            self?.overlay.update(phase)
        }
        hotKey = HotKey { [weak self] mode in
            Task { @MainActor in
                guard let self else { return }
                if self.popover.isShown { self.popover.performClose(nil) }
                self.controller.toggle(mode: mode)
            }
        }
        let registrations = hotKey?.register() ?? [:]
        let dictationStatus = registrations[.dictate] ?? OSStatus(-1)
        let translationStatus = registrations[.translate] ?? OSStatus(-1)
        controller.shortcutAvailable = dictationStatus == noErr
        controller.translationShortcutAvailable = translationStatus == noErr
        Logger(subsystem: "com.zetahdev.ZetahDictate", category: "lifecycle").notice("Application started; dictate=\(dictationStatus, privacy: .public), translate=\(translationStatus, privacy: .public)")
        activityObserver = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.controller.refreshPermissions() }
        }
        Logger(subsystem: "com.zetahdev.ZetahDictate", category: "lifecycle").notice("Permission check: accessibility=\(AXIsProcessTrusted(), privacy: .public)")
        controller.warm()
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

    private func updateIcon(_ phase: DictationController.Phase) {
        let name: String
        switch phase {
        case .idle: name = "waveform"
        case .recording: name = "mic.circle.fill"
        case .requesting, .processing: name = "ellipsis.circle"
        }
        let symbol = NSImage(systemSymbolName: name, accessibilityDescription: "Zetah Dictate")
        symbol?.isTemplate = true
        item.button?.image = symbol
        item.button?.contentTintColor = phase == .recording ? .systemRed : nil
    }

    func applicationWillTerminate(_ notification: Notification) {
        controller.cancel()
        if let activityObserver { NSWorkspace.shared.notificationCenter.removeObserver(activityObserver) }
    }
}

@main
struct DictateMain {
    @MainActor static func main() {
        let args = CommandLine.arguments
        if args.count >= 2 && args[1] == "--transcribe" {
            guard args.count == 5, let lang = DictationLanguage(rawValue: args[3]) else {
                fputs("Usage: ZetahDictate --transcribe AUDIO LANG MODEL_DIRECTORY\n", stderr); exit(2)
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
        let delegate = AppDelegate()
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}
