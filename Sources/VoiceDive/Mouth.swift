import AVFoundation
import Foundation
import DiveCore

/// Spoken replies via macOS system voice or an optional OpenAI-compatible `/audio/speech` TTS endpoint.
final class Mouth: NSObject, AVSpeechSynthesizerDelegate, AVAudioPlayerDelegate, @unchecked Sendable {
    private let synth = AVSpeechSynthesizer()
    private let lock = NSLock()
    private let defaultZh: AVSpeechSynthesisVoice?, defaultEn: AVSpeechSynthesisVoice?
    private var _recent = ""
    private var quietSince = Date.distantPast, asked: [ObjectIdentifier: Date] = [:]
    private var player: AVAudioPlayer?
    private var ttsTask: Task<Void, Never>?
    private var ttsInFlight = false
    private var ttsGen: UInt64 = 0
    private let ttsSession: URLSession
    var enabled = true
    var onSay: ((String) -> Void)?

    var recent: String { lock.withLock { _recent } }
    var isSpeaking: Bool {
        if synth.isSpeaking { return true }
        let (p, inFlight) = lock.withLock { (player, ttsInFlight) }
        return (p?.isPlaying == true) || inFlight
    }

    static var provider: String { UserDefaults.standard.string(forKey: "ttsProvider") ?? "system" }
    static var speechRate: Float {
        let v = UserDefaults.standard.float(forKey: "ttsRate")
        return (0.35...0.75).contains(v) ? v : 0.55
    }
    static func systemVoices(for prefix: String) -> [(id: String, name: String)] {
        AVSpeechSynthesisVoice.speechVoices()
            .filter { $0.language.lowercased().hasPrefix(prefix.lowercased()) }
            .sorted { ($0.quality.rawValue, $0.name) > ($1.quality.rawValue, $1.name) }
            .map { ($0.identifier, "\($0.name) (\($0.language))") }
    }

    override init() {
        func best(_ l: String) -> AVSpeechSynthesisVoice? {
            AVSpeechSynthesisVoice.speechVoices().filter { $0.language == l }.max { $0.quality.rawValue < $1.quality.rawValue } ?? AVSpeechSynthesisVoice(language: l)
        }
        defaultZh = best("zh-CN"); defaultEn = best(Lang.en.speech()) ?? best("en-US")
        let cfg = URLSessionConfiguration.ephemeral; cfg.timeoutIntervalForRequest = 15
        ttsSession = URLSession(configuration: cfg)
        super.init()
        synth.delegate = self
        let u = AVSpeechUtterance(string: L("好", "OK")); u.volume = 0; u.voice = L("zh", "en") == "zh" ? defaultZh : defaultEn; synth.speak(u)
    }

    private func chosenVoice(for s: String) -> AVSpeechSynthesisVoice? {
        if Self.chinese(s) {
            if let id = UserDefaults.standard.string(forKey: "ttsSystemVoiceZh"), !id.isEmpty, let v = AVSpeechSynthesisVoice(identifier: id) { return v }
            return defaultZh
        }
        if let id = UserDefaults.standard.string(forKey: "ttsSystemVoiceEn"), !id.isEmpty, let v = AVSpeechSynthesisVoice(identifier: id) { return v }
        return defaultEn
    }

    func say(_ s: String, interrupt: Bool = false) {
        guard !s.isEmpty else { return }
        onSay?(s)
        guard enabled else { return }
        if interrupt { stop() }
        let speakingNow = isSpeaking
        lock.withLock {
            _recent = String((speakingNow ? _recent : "").suffix(200)) + " " + s
        }

        // Ultra-short acknowledgements stay on system TTS for instant (<10ms) feedback;
        // longer replies use OpenAI `/audio/speech` when enabled (with automatic system fallback).
        let useOpenAI = Self.provider == "openai" && !UserDefaults.standard.bool(forKey: "offlineOnly") && s.count > 5
        if useOpenAI {
            speakViaOpenAI(s)
        } else {
            speakSystem(s)
        }
    }

    private func speakSystem(_ s: String) {
        let u = AVSpeechUtterance(string: s)
        u.voice = chosenVoice(for: s)
        u.rate = Self.speechRate
        lock.withLock { asked[ObjectIdentifier(u)] = Date() }
        synth.speak(u)
    }

    private func speakViaOpenAI(_ s: String) {
        let d = UserDefaults.standard
        let rawBase = (d.string(forKey: "ttsBaseURL")?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 }
            ?? d.string(forKey: "apiBaseURL")
            ?? Endpoint.defaultLocalBaseURL
        guard let base = Endpoint.normalize(rawBase) else { speakSystem(s); return }
        let model = (d.string(forKey: "ttsModel")?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 } ?? "tts-1"
        let voice = (d.string(forKey: "ttsVoice")?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 } ?? "nova"
        let mainAcc = d.string(forKey: "keychainAccount") ?? Keychain.defaultAccount
        let key = Keychain.read(account: "tts-api-key").flatMap { $0.isEmpty ? nil : $0 } ?? Keychain.read(account: mainAcc)

        let (prevTask, gen) = lock.withLock { () -> (Task<Void, Never>?, UInt64) in
            let old = ttsTask
            ttsTask = nil
            ttsGen &+= 1
            ttsInFlight = true
            return (old, ttsGen)
        }
        prevTask?.cancel()
        let task = Task { [weak self] in
            guard let self else { return }
            defer {
                self.lock.withLock {
                    if self.ttsGen == gen { self.ttsInFlight = false }
                }
            }
            var req = URLRequest(url: Endpoint.url(base: base, path: "audio/speech"), timeoutInterval: 12)
            req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            if let key, !key.isEmpty { req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization") }
            req.httpBody = try? JSONSerialization.data(withJSONObject: [
                "model": model,
                "voice": voice,
                "input": s,
                "response_format": "mp3",
            ])
            do {
                let (data, resp) = try await self.ttsSession.data(for: req)
                guard !Task.isCancelled else { return }
                let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
                guard (200..<300).contains(code), !data.isEmpty, let p = try? AVAudioPlayer(data: data) else {
                    Log.note("tts api failed (http \(code)), falling back to system voice")
                    self.speakSystem(s)
                    return
                }
                p.delegate = self
                p.prepareToPlay()
                let (oldPlayer, active) = self.lock.withLock { () -> (AVAudioPlayer?, Bool) in
                    guard self.ttsGen == gen else { return (nil, false) }
                    let prev = self.player
                    self.player = p
                    return (prev, true)
                }
                oldPlayer?.stop()
                if active { p.play() }
            } catch {
                if !Task.isCancelled {
                    Log.note("tts api error, falling back to system voice")
                    self.speakSystem(s)
                }
            }
        }
        lock.withLock {
            if ttsGen == gen { ttsTask = task }
        }
    }

    func stop() {
        synth.stopSpeaking(at: .immediate)
        let (oldTask, oldPlayer) = lock.withLock { () -> (Task<Void, Never>?, AVAudioPlayer?) in
            let t = ttsTask
            let p = player
            ttsTask = nil; ttsGen &+= 1; ttsInFlight = false; player = nil
            quietSince = Date(); asked = [:]
            return (t, p)
        }
        oldTask?.cancel()
        oldPlayer?.stop()
    }

    func speechSynthesizer(_ s: AVSpeechSynthesizer, didStart u: AVSpeechUtterance) {
        if let t = lock.withLock({ asked.removeValue(forKey: ObjectIdentifier(u)) }) {
            Log.note("speaking \(u.speechString.count) characters, \(Int(Date().timeIntervalSince(t) * 1000)) ms after asked to")
        }
    }
    func speechSynthesizer(_ s: AVSpeechSynthesizer, didFinish u: AVSpeechUtterance) { lock.withLock { quietSince = Date() } }
    func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        lock.withLock {
            if self.player === player { self.player = nil }
            quietSince = Date()
        }
    }

    /// True when the microphone most likely picked up our own voice.
    func isEcho(_ heard: String) -> Bool {
        let speakingNow = isSpeaking
        let (quiet, rec) = lock.withLock { (quietSince, _recent) }
        guard speakingNow || Date().timeIntervalSince(quiet) < 1.2, !rec.isEmpty else { return false }
        return Echo.matches(heard, said: rec)
    }

    /// The Chinese voice reads English names as well; the English one skips Chinese, so it is only for sentences that are mostly English.
    private static func chinese(_ s: String) -> Bool {
        let han = s.unicodeScalars.lazy.filter { $0.value > 0x2E80 }.count
        return Lang.current == .zh ? han > 0 : han * 2 > s.count
    }
}
