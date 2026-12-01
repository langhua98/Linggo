import Foundation

/// Kokoro-82M 神经语音（部署在 Hugging Face Space 上的 kokoro-server/）。
/// /tts-timed 返回 {audio: base64 WAV, words: [[词, 开始秒, 结束秒], …]}，用来精确逐词高亮。
/// 免费层 5 分钟没请求会休眠，冷启动约 30–60 秒。
actor KokoroClient {
    static let shared = KokoroClient()
    static let baseURL = "https://langhua1998-kokoro.hf.space"

    struct Clip: Sendable {
        let audio: Data
        /// (词, 开始秒, 结束秒)
        let words: [(String, Double, Double)]
    }

    private var cache: [String: Clip] = [:]
    private var order: [String] = []
    private var inflight: [String: Task<Clip, Error>] = [:]
    private(set) var lastSuccess: Date?

    /// 上次成功超过 4 分钟（或从没成功过）就可能要冷启动
    var maybeCold: Bool {
        guard let t = lastSuccess else { return true }
        return Date().timeIntervalSince(t) > 240
    }

    func isCached(_ text: String, voice: String) -> Bool { cache[voice + "|" + text] != nil }

    func synth(_ text: String, voice: String) async throws -> Clip {
        let key = voice + "|" + text
        if let c = cache[key] { return c }
        if let t = inflight[key] { return try await t.value }
        let task = Task<Clip, Error> {
            try await KokoroClient.request(text: text, voice: voice)
        }
        inflight[key] = task
        defer { inflight[key] = nil }
        let clip = try await task.value
        cache[key] = clip
        order.append(key)
        if order.count > 60 { cache[order.removeFirst()] = nil }
        lastSuccess = Date()
        return clip
    }

    func prefetch(_ texts: [String], voice: String) {
        for t in texts where cache[voice + "|" + t] == nil && inflight[voice + "|" + t] == nil {
            Task { _ = try? await self.synth(t, voice: voice) }
        }
    }

    /// 唤醒 Space（打开书时调一次，减少第一次点播放的等待）
    func warm() async -> Bool {
        guard let url = URL(string: KokoroClient.baseURL + "/health") else { return false }
        var req = URLRequest(url: url)
        req.timeoutInterval = 60
        guard let (_, resp) = try? await URLSession.shared.data(for: req) else { return false }
        let ok = (resp as? HTTPURLResponse)?.statusCode == 200
        if ok { lastSuccess = lastSuccess ?? Date() }
        return ok
    }

    private static func request(text: String, voice: String) async throws -> Clip {
        var comps = URLComponents(string: baseURL + "/tts-timed")!
        comps.queryItems = [.init(name: "text", value: String(text.prefix(500))), .init(name: "voice", value: voice), .init(name: "speed", value: "1")]
        var req = URLRequest(url: comps.url!)
        req.timeoutInterval = 90   // 冷启动要几十秒
        let (data, resp) = try await URLSession.shared.data(for: req)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        if code == 200,
           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let b64 = obj["audio"] as? String, let audio = Data(base64Encoded: b64) {
            let words: [(String, Double, Double)] = (obj["words"] as? [[Any]] ?? []).compactMap { row in
                guard row.count >= 3, let w = row[0] as? String else { return nil }
                let s = (row[1] as? NSNumber)?.doubleValue ?? 0
                let e = (row[2] as? NSNumber)?.doubleValue ?? s
                return (w, s, e)
            }
            return Clip(audio: audio, words: words)
        }
        // 老服务没有 /tts-timed：退回 /tts，只有音频没有逐词时间
        var c2 = URLComponents(string: baseURL + "/tts")!
        c2.queryItems = comps.queryItems
        var r2 = URLRequest(url: c2.url!)
        r2.timeoutInterval = 90
        let (d2, resp2) = try await URLSession.shared.data(for: r2)
        guard (resp2 as? HTTPURLResponse)?.statusCode == 200, !d2.isEmpty else { throw URLError(.badServerResponse) }
        return Clip(audio: d2, words: [])
    }
}
