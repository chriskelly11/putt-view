import AVFoundation

/// Optional spoken prompts: Ready once per arming cycle, Saved / clip failed, block changes and
/// progress. Each message is spoken at most once per event; no repeated chatter.
final class SpeechCoach {
    var enabled = false {
        didSet { if enabled { configureAudio() } }
    }
    private let synth = AVSpeechSynthesizer()
    private var lastText = ""
    private var lastTime = Date.distantPast

    func say(_ text: String) {
        guard enabled else { return }
        // Drop exact repeats within 1.5 s (e.g. a re-arm right after a nudge).
        if text == lastText, Date().timeIntervalSince(lastTime) < 1.5 { return }
        lastText = text
        lastTime = Date()
        let u = AVSpeechUtterance(string: text)
        u.rate = AVSpeechUtteranceDefaultSpeechRate * 1.05
        synth.speak(u)
    }

    private func configureAudio() {
        try? AVAudioSession.sharedInstance().setCategory(.playback, options: [.mixWithOthers, .duckOthers])
        try? AVAudioSession.sharedInstance().setActive(true)
    }
}
