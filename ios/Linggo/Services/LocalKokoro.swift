import Foundation
import UIKit
import AVFoundation
import MLX
import KokoroSwift
import MLXUtilsLibrary

/// 本地 Kokoro-82M：模型在手机上用 MLX 推理，离线可用、没有网络延迟。
/// 模型（约 327 MB）和音色包（约 15 MB）首次使用时下载到 Application Support/Kokoro/。
///
/// 锁屏注意：iOS 不允许后台提交 GPU 任务，所以 App 在后台时改用 CPU 推理（慢一些），
/// 加上播放器会提前合成后面几句，锁屏后一般能接上；实在跟不上再退回系统语音。
@MainActor
final class LocalKokoroModel: ObservableObject {
    static let shared = LocalKokoroModel()

    enum State: Equatable {
        case missing
        case downloading(Double)
        case ready
        case failed(String)
    }

    @Published private(set) var state: State = .missing

    struct Asset {
        let name: String
        let urls: [String]
        let minBytes: Int64
    }

    static let assets: [Asset] = [
        Asset(name: "kokoro-v1_0.safetensors",
              urls: ["https://huggingface.co/prince-canuma/Kokoro-82M/resolve/main/kokoro-v1_0.safetensors",
                     "https://media.githubusercontent.com/media/mlalma/KokoroTestApp/main/Resources/kokoro-v1_0.safetensors"],
              minBytes: 300_000_000),
        Asset(name: "voices.npz",
              urls: ["https://raw.githubusercontent.com/mlalma/KokoroTestApp/main/Resources/voices.npz"],
              minBytes: 10_000_000),
    ]
    static let totalBytes: Int64 = 327_115_152 + 14_629_684

    nonisolated static var folder: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("Kokoro", isDirectory: true)
    }
    nonisolated static func file(_ name: String) -> URL { folder.appendingPathComponent(name) }

    private var downloadTask: Task<Void, Never>?

    private init() {
        state = Self.isInstalled ? .ready : .missing
    }

    nonisolated static var isInstalled: Bool {
        assets.allSatisfy { a in
            let size = (try? FileManager.default.attributesOfItem(atPath: file(a.name).path)[.size] as? Int64) ?? 0
            return size >= a.minBytes
        }
    }

    var isReady: Bool { state == .ready }

    func download() {
        guard downloadTask == nil, state != .ready else { return }
        state = .downloading(0)
        downloadTask = Task { @MainActor in
            defer { self.downloadTask = nil }
            do {
                try FileManager.default.createDirectory(at: Self.folder, withIntermediateDirectories: true)
                var done: Int64 = 0
                for a in Self.assets {
                    let dest = Self.file(a.name)
                    let have = (try? FileManager.default.attributesOfItem(atPath: dest.path)[.size] as? Int64) ?? 0
                    if have >= a.minBytes { done += have; continue }
                    let base = done
                    try await Self.fetch(a, to: dest) { got in
                        Task { @MainActor in
                            if case .downloading = self.state {
                                self.state = .downloading(min(0.99, Double(base + got) / Double(Self.totalBytes)))
                            }
                        }
                    }
                    done += (try? FileManager.default.attributesOfItem(atPath: dest.path)[.size] as? Int64) ?? 0
                }
                var values = URLResourceValues()
                values.isExcludedFromBackup = true
                var folder = Self.folder
                try? folder.setResourceValues(values)
                state = Self.isInstalled ? .ready : .failed("文件不完整，请重试")
            } catch is CancellationError {
                state = Self.isInstalled ? .ready : .missing
            } catch {
                state = .failed("下载失败：\(error.localizedDescription)")
            }
        }
    }

    func cancel() {
        downloadTask?.cancel()
    }

    func delete() {
        cancel()
        Task { await LocalKokoro.shared.unload() }
        try? FileManager.default.removeItem(at: Self.folder)
        state = .missing
    }

    /// 依次试每个地址；下载到临时文件再挪过去，不留半截文件
    private nonisolated static func fetch(_ a: Asset, to dest: URL, progress: @escaping @Sendable (Int64) -> Void) async throws {
        var lastError: Error = URLError(.cannotConnectToHost)
        for s in a.urls {
            guard let url = URL(string: s) else { continue }
            do {
                let tmp = try await downloadOnce(url, progress: progress)
                let size = (try? FileManager.default.attributesOfItem(atPath: tmp.path)[.size] as? Int64) ?? 0
                guard size >= a.minBytes else {
                    try? FileManager.default.removeItem(at: tmp)
                    throw URLError(.cannotParseResponse)
                }
                try? FileManager.default.removeItem(at: dest)
                try FileManager.default.moveItem(at: tmp, to: dest)
                return
            } catch {
                if Task.isCancelled { throw CancellationError() }
                lastError = error
            }
        }
        throw lastError
    }

    private final class Box: @unchecked Sendable {
        var task: URLSessionDownloadTask?
        var observation: NSKeyValueObservation?
    }

    /// downloadTask + 观察 progress（比 async download 的 delegate 回调可靠）
    private nonisolated static func downloadOnce(_ url: URL, progress: @escaping @Sendable (Int64) -> Void) async throws -> URL {
        let box = Box()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<URL, Error>) in
                var req = URLRequest(url: url)
                req.timeoutInterval = 60
                let task = URLSession.shared.downloadTask(with: req) { tmp, resp, err in
                    box.observation?.invalidate()
                    if let err { cont.resume(throwing: err); return }
                    guard let tmp, let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                        cont.resume(throwing: URLError(.badServerResponse)); return
                    }
                    // 系统给的临时文件回调结束就删，先挪到自己的临时位置
                    let keep = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                    do {
                        try FileManager.default.moveItem(at: tmp, to: keep)
                        cont.resume(returning: keep)
                    } catch {
                        cont.resume(throwing: error)
                    }
                }
                box.task = task
                box.observation = task.progress.observe(\.completedUnitCount) { p, _ in progress(p.completedUnitCount) }
                task.resume()
            }
        } onCancel: {
            box.task?.cancel()
        }
    }
}

/// 推理本体（actor 串行：一次只合成一句，避免抢 GPU / 内存）
actor LocalKokoro {
    static let shared = LocalKokoro()

    enum Failure: LocalizedError {
        case notInstalled, noVoice(String), empty
        var errorDescription: String? {
            switch self {
            case .notInstalled: return "本地模型还没下载"
            case .noVoice(let v): return "音色包里没有 \(v)"
            case .empty: return "没有生成出声音"
            }
        }
    }

    private var tts: KokoroTTS?
    private var voices: [String: MLXArray] = [:]
    private var cache: [String: KokoroClient.Clip] = [:]
    private var order: [String] = []
    private var inflight: [String: Task<KokoroClient.Clip, Error>] = [:]

    var isLoaded: Bool { tts != nil }

    func isCached(_ text: String, voice: String) -> Bool { cache[voice + "|" + text] != nil }

    private func load() throws {
        if tts != nil { return }
        guard LocalKokoroModel.isInstalled else { throw Failure.notInstalled }
        // 限制 GPU 缓存，省内存（模型本身约 330 MB）
        GPU.set(cacheLimit: 32 * 1024 * 1024)
        voices = NpyzReader.read(fileFromPath: LocalKokoroModel.file("voices.npz")) ?? [:]
        tts = KokoroTTS(modelPath: LocalKokoroModel.file("kokoro-v1_0.safetensors"))
    }

    /// 预热：打开书时加载模型（几秒），第一次点播放就不用等
    func warm() {
        try? load()
    }

    func unload() {
        tts = nil
        voices = [:]
        cache = [:]
        order = []
        GPU.clearCache()
    }

    func synth(_ text: String, voice: String) async throws -> KokoroClient.Clip {
        let key = voice + "|" + text
        if let c = cache[key] { return c }
        if let t = inflight[key] { return try await t.value }
        let task = Task<KokoroClient.Clip, Error> { try await self.generate(text, voice: voice) }
        inflight[key] = task
        defer { inflight[key] = nil }
        let clip = try await task.value
        cache[key] = clip
        order.append(key)
        if order.count > 40 { cache[order.removeFirst()] = nil }
        return clip
    }

    func prefetch(_ texts: [String], voice: String) {
        for t in texts where cache[voice + "|" + t] == nil && inflight[voice + "|" + t] == nil {
            Task { _ = try? await self.synth(t, voice: voice) }
        }
    }

    private func generate(_ text: String, voice: String) async throws -> KokoroClient.Clip {
        try load()
        guard let tts else { throw Failure.notInstalled }
        guard let style = voices[voice + ".npy"] ?? voices["af_heart.npy"] else { throw Failure.noVoice(voice) }
        let lang: Language = voice.hasPrefix("b") ? .enGB : .enUS
        // 后台不能用 GPU：改走 CPU
        let background = await MainActor.run { UIApplication.shared.applicationState == .background }
        let (samples, tokens) = try Device.withDefaultDevice(background ? .cpu : .gpu) {
            try tts.generateAudio(voice: style, language: lang, text: text)
        }
        guard !samples.isEmpty else { throw Failure.empty }
        var words: [(String, Double, Double)] = []
        for t in tokens ?? [] {
            guard let s = t.start_ts, let e = t.end_ts else { continue }
            words.append((t.text, s, e))
        }
        return KokoroClient.Clip(audio: Self.wav(samples, rate: KokoroTTS.Constants.samplingRate), words: words)
    }

    /// Float 采样 → 16 位 PCM WAV（AVAudioPlayer 直接能放，倍速也好调）
    static func wav(_ samples: [Float], rate: Int) -> Data {
        var d = Data(capacity: 44 + samples.count * 2)
        func u32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
        func u16(_ v: UInt16) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
        let dataBytes = UInt32(samples.count * 2)
        d.append(contentsOf: Array("RIFF".utf8)); u32(36 + dataBytes)
        d.append(contentsOf: Array("WAVE".utf8))
        d.append(contentsOf: Array("fmt ".utf8)); u32(16); u16(1); u16(1)
        u32(UInt32(rate)); u32(UInt32(rate * 2)); u16(2); u16(16)
        d.append(contentsOf: Array("data".utf8)); u32(dataBytes)
        var pcm = [Int16](repeating: 0, count: samples.count)
        for (i, s) in samples.enumerated() { pcm[i] = Int16(max(-1, min(1, s)) * 32767) }
        pcm.withUnsafeBytes { d.append(contentsOf: $0) }
        return d
    }
}
