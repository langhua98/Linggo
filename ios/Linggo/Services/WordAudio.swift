import Foundation
import AVFoundation

/// 单词发音：一个通道，新的一次一定先停掉上一次。
/// 优先级：Kokoro（选了神经语音且 3.5 秒内合成好）→ 词典真人 MP3 → 系统语音。
/// 原生播放没有「必须在点击里解锁」的限制，网页版那套 _wordUnlocked / primer 全部不需要了。
@MainActor
final class WordAudio: NSObject, ObservableObject {
    static let shared = WordAudio()

    enum State: Equatable { case idle, loading(String), playing(String) }
    @Published private(set) var state: State = .idle

    private var seq = 0
    private var player: AVPlayer?
    private var endObserver: Any?
    private var clipPlayer: AVAudioPlayer?
    private let synth = AVSpeechSynthesizer()

    override init() {
        super.init()
        synth.delegate = self
    }

    func stop() {
        seq += 1
        player?.pause()
        clipPlayer?.stop()
        if synth.isSpeaking { synth.stopSpeaking(at: .immediate) }
        state = .idle
    }

    /// mp3：词典接口给的真人发音（可能为空）。必须是「当前这个词」的——修 #14：
    /// 网页版换词时不清旧地址，查询失败时会播上一个词的发音。这里每次都由调用方传入本词的地址。
    func play(_ word: String, mp3: URL?, rate: Double = 1) {
        stop()
        let my = seq
        state = .loading(word)
        activate()
        Task { @MainActor in
            let engine = AppSettings.shared.engine
            if engine == .kokoro || (engine == .localKokoro && LocalKokoroModel.isInstalled) {
                let voice = AppSettings.shared.kokoroVoice
                let clip = await withTaskGroup(of: KokoroClient.Clip?.self) { g -> KokoroClient.Clip? in
                    g.addTask {
                        if engine == .localKokoro { return try? await LocalKokoro.shared.synth(word, voice: voice) }
                        return try? await KokoroClient.shared.synth(word, voice: voice)
                    }
                    g.addTask { try? await Task.sleep(for: .seconds(3.5)); return nil }
                    let first = await g.next() ?? nil
                    g.cancelAll()
                    return first
                }
                guard my == seq else { return }
                if let clip, let p = try? AVAudioPlayer(data: clip.audio) {
                    p.enableRate = true
                    p.rate = Float(rate)
                    p.delegate = self
                    clipPlayer = p
                    p.play()
                    state = .playing(word)
                    return
                }
            }
            if let mp3 {
                let item = AVPlayerItem(url: mp3)
                item.audioTimePitchAlgorithm = .timeDomain
                let p = AVPlayer(playerItem: item)
                if let o = endObserver { NotificationCenter.default.removeObserver(o) }
                endObserver = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { if self?.seq == my { self?.state = .idle } }
                }
                player = p
                p.playImmediately(atRate: Float(rate))
                // 3 秒还没开始播（网络慢/地址失效）就退回系统语音
                try? await Task.sleep(for: .seconds(3))
                guard my == seq else { return }
                if p.currentTime().seconds > 0.05 || p.timeControlStatus == .playing {
                    state = .playing(word)
                    return
                }
                p.pause()
            }
            guard my == seq else { return }
            speak(word, rate: rate)
        }
    }

    private func speak(_ word: String, rate: Double) {
        let u = AVSpeechUtterance(string: word)
        u.voice = SystemVoices.preferred(AppSettings.shared.systemVoiceID)
        u.rate = Float(Double(AVSpeechUtteranceDefaultSpeechRate) * (rate < 1 ? rate : 0.85))
        synth.speak(u)
        state = .playing(word)
    }

    private func activate() {
        let s = AVAudioSession.sharedInstance()
        if s.category != .playback { try? s.setCategory(.playback, mode: .spokenAudio, options: []) }
        try? s.setActive(true)
    }
}

extension WordAudio: AVSpeechSynthesizerDelegate, AVAudioPlayerDelegate {
    nonisolated func speechSynthesizer(_ s: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor in self.state = .idle }
    }
    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor in self.state = .idle }
    }
}
