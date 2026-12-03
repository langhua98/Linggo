import Foundation
import AVFoundation
import MediaPlayer
import UIKit
import LinggoCore

/// 朗读引擎。替代网页版那一堆 iOS 补丁（每 14 秒 pause/resume 防掐断、音频解锁、onboundary 降级……）：
/// - 后台音频模式 + AVAudioSession(.playback)：锁屏、切到后台继续读
/// - 锁屏 / 控制中心 / 耳机线控（Now Playing）：播放、暂停、上一句、下一句、拖动进度
/// - 系统语音用 AVSpeechSynthesizer 的 willSpeakRange 回调做精确逐词高亮
/// - Kokoro 神经语音用服务端返回的逐词时间戳高亮，合成失败自动退回系统语音
@MainActor
final class ReadingPlayer: NSObject, ObservableObject {
    static let shared = ReadingPlayer()

    @Published private(set) var isPlaying = false
    @Published private(set) var sentenceIndex = 0
    /// 当前词在句子里的 UTF-16 区间
    @Published private(set) var wordRange: NSRange?
    @Published private(set) var status: String?
    @Published private(set) var book: BookMeta?

    private(set) var sentences: [String] = []
    private(set) var chapterTitles: [(Int, String)] = []
    /// 进度变化回调（存档用）
    var onSentenceChange: ((Int) -> Void)?

    private let settings = AppSettings.shared
    private let synth = AVSpeechSynthesizer()
    private var generation = 0
    /// 系统语音：已排队的话语 → (句子下标, 起始偏移, 代际)
    private var queued: [ObjectIdentifier: (index: Int, offset: Int, gen: Int)] = [:]
    private var lastQueuedIndex = -1
    private let lookahead = 3

    // Kokoro
    private var audioPlayer: AVAudioPlayer?
    private var kokoroTimer: Timer?
    private var kokoroWords: [(range: NSRange, start: Double, end: Double)] = []
    private var kokoroOffset = 0
    private var kokoroFailedThisSession = false
    private var usingKokoro: Bool { settings.engine != .system && !kokoroFailedThisSession }
    private var isLocal: Bool { settings.engine == .localKokoro }

    private override init() {
        super.init()
        synth.delegate = self
        setupRemoteCommands()
        NotificationCenter.default.addObserver(self, selector: #selector(onInterruption(_:)),
                                               name: AVAudioSession.interruptionNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(onRouteChange(_:)),
                                               name: AVAudioSession.routeChangeNotification, object: nil)
    }

    // MARK: 载入

    func load(book: BookMeta, document: ReaderDocument, start: Int) {
        if self.book?.url == book.url && sentences.count == document.sentences.count { return }
        stop()
        self.book = book
        sentences = document.sentences
        chapterTitles = document.chapters.map { ($0.sentenceIndex, $0.title) }
        sentenceIndex = min(max(0, start), max(0, sentences.count - 1))
        wordRange = nil
        kokoroFailedThisSession = false
        updateNowPlaying()
        if settings.engine == .kokoro {
            Task { _ = await KokoroClient.shared.warm() }
        } else if settings.engine == .localKokoro && LocalKokoroModel.isInstalled {
            Task.detached(priority: .utility) { await LocalKokoro.shared.warm() }
        }
    }

    func unload() {
        stop()
        book = nil
        sentences = []
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
    }

    // MARK: 控制

    func toggle() { isPlaying ? pause() : resume() }

    func play(from index: Int, charOffset: Int = 0) {
        guard !sentences.isEmpty else { return }
        stopEngines()
        activateSession()
        let i = min(max(0, index), sentences.count - 1)
        setSentence(i)
        wordRange = nil
        isPlaying = true
        if usingKokoro {
            playKokoro(i, offset: charOffset)
        } else {
            playSystem(i, offset: charOffset)
        }
        updateNowPlaying()
    }

    func resume() {
        guard !sentences.isEmpty else { return }
        if synth.isPaused {
            activateSession()
            synth.continueSpeaking()
            isPlaying = true
            updateNowPlaying()
        } else if let p = audioPlayer, p.currentTime > 0, !p.isPlaying {
            activateSession()
            p.play()
            startKokoroTimer()
            isPlaying = true
            updateNowPlaying()
        } else {
            play(from: sentenceIndex)
        }
    }

    func pause() {
        if synth.isSpeaking { synth.pauseSpeaking(at: .word) }
        audioPlayer?.pause()
        kokoroTimer?.invalidate()
        isPlaying = false
        updateNowPlaying()
    }

    func stop() {
        stopEngines()
        isPlaying = false
        wordRange = nil
        updateNowPlaying()
    }

    /// 跳到某句：在读就从那句接着读，没在读只移动位置
    func seek(to index: Int) {
        guard !sentences.isEmpty else { return }
        let i = min(max(0, index), sentences.count - 1)
        if isPlaying { play(from: i) } else {
            stopEngines()
            setSentence(i)
            wordRange = nil
            updateNowPlaying()
        }
    }

    func next() { seek(to: sentenceIndex + 1) }
    func previous() { seek(to: sentenceIndex - 1) }

    /// 逐词前进/后退（对应网页版 stepWord）
    func stepWord(_ dir: Int) {
        guard !sentences.isEmpty else { return }
        let cur = wordRange?.location ?? -1
        let words = Tokenizer.words(in: sentences[sentenceIndex])
        if dir > 0, let t = words.first(where: { $0.range.location > cur }) {
            play(from: sentenceIndex, charOffset: t.range.location); return
        }
        if dir < 0, let t = words.last(where: { $0.range.location < cur }) {
            play(from: sentenceIndex, charOffset: t.range.location); return
        }
        if dir > 0, sentenceIndex < sentences.count - 1 {
            play(from: sentenceIndex + 1)
        } else if dir < 0, sentenceIndex > 0 {
            let prev = Tokenizer.words(in: sentences[sentenceIndex - 1])
            play(from: sentenceIndex - 1, charOffset: prev.last?.range.location ?? 0)
        }
    }

    /// 改语速 / 换引擎 / 换音色后：在读就从当前句重新开始
    func settingsChanged() {
        if settings.engine != .system { kokoroFailedThisSession = false }
        if isPlaying { play(from: sentenceIndex) }
    }

    private func setSentence(_ i: Int) {
        if sentenceIndex != i {
            sentenceIndex = i
            onSentenceChange?(i)
        }
    }

    private func stopEngines() {
        generation += 1
        queued.removeAll()
        lastQueuedIndex = -1
        if synth.isSpeaking || synth.isPaused { synth.stopSpeaking(at: .immediate) }
        kokoroTimer?.invalidate()
        kokoroTimer = nil
        audioPlayer?.stop()
        audioPlayer = nil
        status = nil
    }

    private func finished() {
        isPlaying = false
        wordRange = nil
        status = nil
        updateNowPlaying()
    }

    // MARK: 系统语音

    private func utterance(_ i: Int, offset: Int) -> AVSpeechUtterance {
        let s = sentences[i] as NSString
        let off = min(max(0, offset), s.length)
        let text = off > 0 ? s.substring(from: off) : sentences[i]
        let u = AVSpeechUtterance(string: text)
        u.voice = SystemVoices.preferred(settings.systemVoiceID)
        u.rate = Float(min(max(Double(AVSpeechUtteranceDefaultSpeechRate) * settings.speed,
                               Double(AVSpeechUtteranceMinimumSpeechRate)), Double(AVSpeechUtteranceMaximumSpeechRate)))
        u.postUtteranceDelay = 0.05
        queued[ObjectIdentifier(u)] = (i, off, generation)
        return u
    }

    /// 一次排队几句，句子之间无缝衔接
    private func playSystem(_ i: Int, offset: Int) {
        synth.speak(utterance(i, offset: offset))
        lastQueuedIndex = i
        topUpQueue()
    }

    private func topUpQueue() {
        while lastQueuedIndex < sentences.count - 1 && lastQueuedIndex < sentenceIndex + lookahead {
            lastQueuedIndex += 1
            synth.speak(utterance(lastQueuedIndex, offset: 0))
        }
    }

    // MARK: Kokoro

    private func playKokoro(_ i: Int, offset: Int) {
        let gen = generation
        let voice = settings.kokoroVoice
        let s = sentences[i] as NSString
        let off = min(max(0, offset), s.length)
        let text = off > 0 ? s.substring(from: off) : sentences[i]
        let local = isLocal
        Task { @MainActor in
            if local {
                if !LocalKokoroModel.isInstalled {
                    kokoroFailedThisSession = true
                    flash("本地语音模型还没下载（设置 → 朗读），先用系统语音")
                    playSystem(i, offset: off)
                    return
                }
                let loaded = await LocalKokoro.shared.isLoaded
                let cachedAlready = await LocalKokoro.shared.isCached(text, voice: voice)
                if !cachedAlready && gen == generation { status = loaded ? nil : "正在加载本地语音模型…" }
            } else {
                let cold = await KokoroClient.shared.maybeCold
                let cachedAlready = await KokoroClient.shared.isCached(text, voice: voice)
                if !cachedAlready && gen == generation {
                    status = cold ? "神经语音唤醒中，首次约需 30–60 秒…" : "正在生成语音…"
                }
            }
            do {
                let clip: KokoroClient.Clip
                if local { clip = try await LocalKokoro.shared.synth(text, voice: voice) }
                else { clip = try await KokoroClient.shared.synth(text, voice: voice) }
                guard gen == generation, isPlaying else { return }
                status = nil
                try startClip(clip, sentence: i, offset: off)
                // 预取后面几句
                let ahead = (i + 1..<min(i + 1 + lookahead, sentences.count)).map { sentences[$0] }
                if local { await LocalKokoro.shared.prefetch(ahead, voice: voice) }
                else { await KokoroClient.shared.prefetch(ahead, voice: voice) }
            } catch {
                guard gen == generation else { return }
                // 合成失败：本次会话改用系统语音，不让用户干等
                kokoroFailedThisSession = true
                flash(local ? "本地语音出错（\(error.localizedDescription)），已改用系统语音" : "神经语音暂时不可用，已改用系统语音")
                playSystem(i, offset: off)
            }
        }
    }

    private func flash(_ message: String) {
        status = message
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(4))
            if self.status == message { self.status = nil }
        }
    }

    private func startClip(_ clip: KokoroClient.Clip, sentence i: Int, offset: Int) throws {
        let p = try AVAudioPlayer(data: clip.audio)
        p.enableRate = true
        p.rate = Float(settings.speed)
        p.delegate = self
        audioPlayer = p
        kokoroOffset = offset
        // 把服务端的词（含标点 token）按顺序对回句子里的位置
        let sub = (sentences[i] as NSString).substring(from: offset) as NSString
        var cursor = 0
        kokoroWords = []
        for (w, st, en) in clip.words {
            guard w.contains(where: { $0.isLetter }) else { continue }
            let r = sub.range(of: w, options: [.caseInsensitive], range: NSRange(location: cursor, length: sub.length - cursor))
            if r.location != NSNotFound {
                kokoroWords.append((NSRange(location: r.location + offset, length: r.length), st, en))
                cursor = r.location + r.length
            }
        }
        p.play()
        startKokoroTimer()
    }

    private func startKokoroTimer() {
        kokoroTimer?.invalidate()
        let t = Timer(timeInterval: 0.05, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tickKokoro() }
        }
        RunLoop.main.add(t, forMode: .common)
        kokoroTimer = t
    }

    private func tickKokoro() {
        guard let p = audioPlayer, p.isPlaying else { return }
        let t = p.currentTime
        if let w = kokoroWords.last(where: { $0.start <= t + 0.02 }) {
            if wordRange != w.range { wordRange = w.range }
        }
    }

    // MARK: 音频会话 / 中断

    private func activateSession() {
        let s = AVAudioSession.sharedInstance()
        try? s.setCategory(.playback, mode: .spokenAudio, options: [])
        try? s.setActive(true)
    }

    @objc private func onInterruption(_ n: Notification) {
        guard let raw = n.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
        Task { @MainActor in
            if type == .began {
                if self.isPlaying { self.pause() }
            } else if let optRaw = n.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt,
                      AVAudioSession.InterruptionOptions(rawValue: optRaw).contains(.shouldResume) {
                self.resume()
            }
        }
    }

    @objc private func onRouteChange(_ n: Notification) {
        guard let raw = n.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
              AVAudioSession.RouteChangeReason(rawValue: raw) == .oldDeviceUnavailable else { return }
        // 拔耳机 / 断开蓝牙：暂停，别外放
        Task { @MainActor in if self.isPlaying { self.pause() } }
    }

    // MARK: Now Playing（锁屏 / 控制中心）

    private func setupRemoteCommands() {
        let c = MPRemoteCommandCenter.shared()
        c.playCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.resume() }; return .success
        }
        c.pauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.pause() }; return .success
        }
        c.togglePlayPauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.toggle() }; return .success
        }
        c.nextTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.next() }; return .success
        }
        c.previousTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.previous() }; return .success
        }
        c.changePlaybackPositionCommand.addTarget { [weak self] e in
            guard let e = e as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            Task { @MainActor in self?.seek(to: Int(e.positionTime)) }
            return .success
        }
        c.skipForwardCommand.isEnabled = false
        c.skipBackwardCommand.isEnabled = false
    }

    private lazy var artwork: MPMediaItemArtwork? = {
        guard let img = UIImage(named: "NowPlayingArt") else { return nil }
        return MPMediaItemArtwork(boundsSize: img.size) { _ in img }
    }()

    /// 锁屏上把「当前句」当标题显示，进度条按句计（拖动 = 跳句）
    private func updateNowPlaying() {
        guard let book, !sentences.isEmpty else { return }
        let sentence = sentences[min(sentenceIndex, sentences.count - 1)]
        var chapter: String?
        for (idx, title) in chapterTitles { if idx <= sentenceIndex { chapter = title } else { break } }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: String(sentence.prefix(120)),
            MPMediaItemPropertyArtist: "《\(book.title)》" + (chapter.map { " · \($0)" } ?? ""),
            MPMediaItemPropertyAlbumTitle: book.author,
            MPMediaItemPropertyPlaybackDuration: Double(sentences.count),
            MPNowPlayingInfoPropertyElapsedPlaybackTime: Double(sentenceIndex),
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? 1.0 : 0.0,
            MPNowPlayingInfoPropertyDefaultPlaybackRate: 1.0,
        ]
        if let artwork { info[MPMediaItemPropertyArtwork] = artwork }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }
}

// MARK: - AVSpeechSynthesizerDelegate

extension ReadingPlayer: AVSpeechSynthesizerDelegate {
    nonisolated func speechSynthesizer(_ s: AVSpeechSynthesizer, didStart utterance: AVSpeechUtterance) {
        let id = ObjectIdentifier(utterance)
        Task { @MainActor in
            guard let q = self.queued[id], q.gen == self.generation else { return }
            self.setSentence(q.index)
            self.wordRange = nil
            self.topUpQueue()
            self.updateNowPlaying()
        }
    }

    nonisolated func speechSynthesizer(_ s: AVSpeechSynthesizer, willSpeakRangeOfSpeechString range: NSRange, utterance: AVSpeechUtterance) {
        let id = ObjectIdentifier(utterance)
        Task { @MainActor in
            guard let q = self.queued[id], q.gen == self.generation, q.index == self.sentenceIndex else { return }
            self.wordRange = NSRange(location: range.location + q.offset, length: range.length)
        }
    }

    nonisolated func speechSynthesizer(_ s: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        let id = ObjectIdentifier(utterance)
        Task { @MainActor in
            guard let q = self.queued.removeValue(forKey: id), q.gen == self.generation else { return }
            if q.index >= self.sentences.count - 1 { self.finished() }
        }
    }

    nonisolated func speechSynthesizer(_ s: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        let id = ObjectIdentifier(utterance)
        Task { @MainActor in self.queued.removeValue(forKey: id) }
    }
}

// MARK: - AVAudioPlayerDelegate（Kokoro）

extension ReadingPlayer: AVAudioPlayerDelegate {
    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor in
            guard player === self.audioPlayer, self.isPlaying else { return }
            self.kokoroTimer?.invalidate()
            if self.sentenceIndex < self.sentences.count - 1 {
                let nextIndex = self.sentenceIndex + 1
                self.audioPlayer = nil
                self.setSentence(nextIndex)
                self.wordRange = nil
                self.updateNowPlaying()
                if self.usingKokoro { self.playKokoro(nextIndex, offset: 0) } else { self.playSystem(nextIndex, offset: 0) }
            } else {
                self.finished()
            }
        }
    }
}
