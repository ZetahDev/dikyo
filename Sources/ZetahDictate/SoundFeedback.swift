import AppKit

@MainActor
final class SoundFeedback {
    private var current: NSSound?
    enum Cue { case start, stop }
    func play(_ cue: Cue) {
        current?.stop()
        let name = cue == .start ? "Tink" : "Pop"
        current = NSSound(contentsOfFile: "/System/Library/Sounds/\(name).aiff", byReference: true)
        current?.volume = 0.55
        current?.play()
    }
}
