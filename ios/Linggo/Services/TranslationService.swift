import Foundation
import SwiftUI
import Translation
import LinggoCore

/// 句子/单词翻译。优先用 iOS 18 的系统翻译（本机离线，不走第三方接口），
/// 系统翻译不可用时（语言包没下、用户拒绝下载）才退回在线接口（可在设置里关掉）。
/// 修 #15：全部失败时抛错，不再把「[翻译失败]」当译文缓存起来——调用方下次滚到这句会自动重试。
@MainActor
final class TranslationService: ObservableObject {
    static let shared = TranslationService()

    enum Failure: LocalizedError {
        case unavailable
        var errorDescription: String? { "翻译失败，请检查网络或在系统设置里下载中文翻译语言包" }
    }

    /// 绑在根视图的 .translationTask 上；第一次需要翻译时才设置（会触发系统准备会话）
    @Published var configuration: TranslationSession.Configuration?
    @Published private(set) var systemStatus: String = "未检测"

    private final class Job {
        let text: String
        var continuation: CheckedContinuation<String, Error>?
        init(text: String, continuation: CheckedContinuation<String, Error>) {
            self.text = text
            self.continuation = continuation
        }
        func finish(_ r: Result<String, Error>) {
            continuation?.resume(with: r)
            continuation = nil
        }
    }

    private var jobs: [Job] = []
    private var wake: CheckedContinuation<Void, Never>?
    private var sessionAlive = false
    private var systemFailures = 0
    private var cache: [String: String] = [:]
    private var cacheOrder: [String] = []

    private let source = Locale.Language(identifier: "en")
    private let target = Locale.Language(identifier: "zh-Hans")

    func cached(_ text: String) -> String? { cache[text] }

    func translate(_ text: String) async throws -> String {
        let key = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if key.isEmpty { return "" }
        if let c = cache[key] { return c }
        if systemFailures < 3 {
            do {
                let r = try await systemTranslate(key)
                systemFailures = 0
                remember(key, r)
                return r
            } catch {
                systemFailures += 1
            }
        }
        if AppSettings.shared.onlineTranslationFallback, let r = await OnlineTranslator.translate(key) {
            remember(key, r)
            return r
        }
        throw Failure.unavailable
    }

    private func remember(_ k: String, _ v: String) {
        if cache[k] == nil { cacheOrder.append(k) }
        cache[k] = v
        if cacheOrder.count > 3000 { cache[cacheOrder.removeFirst()] = nil }
    }

    func checkAvailability() async {
        let status = await LanguageAvailability().status(from: source, to: target)
        switch status {
        case .installed: systemStatus = "已安装（离线可用）"
        case .supported: systemStatus = "支持，首次翻译时会提示下载语言包"
        case .unsupported: systemStatus = "本机不支持"
        @unknown default: systemStatus = "未知"
        }
    }

    /// 重新允许系统翻译（比如用户刚下载了语言包）
    func resetSystemFailures() {
        systemFailures = 0
        configuration?.invalidate()
    }

    // MARK: 系统翻译会话

    private func systemTranslate(_ text: String) async throws -> String {
        if configuration == nil {
            configuration = TranslationSession.Configuration(source: source, target: target)
        }
        let result: String = try await withCheckedThrowingContinuation { cont in
            let job = Job(text: text, continuation: cont)
            jobs.append(job)
            wake?.resume()
            wake = nil
            // 会话迟迟起不来（比如语言包下载被拒）就别一直挂着
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(self?.sessionAlive == true ? 30 : 12))
                if job.continuation != nil {
                    self?.jobs.removeAll { $0 === job }
                    job.finish(.failure(Failure.unavailable))
                }
            }
        }
        return result
    }

    /// 由根视图的 .translationTask 调用；在闭包存活期间持续消费翻译请求
    func run(_ session: TranslationSession) async {
        sessionAlive = true
        defer { sessionAlive = false }
        while !Task.isCancelled {
            if jobs.isEmpty {
                await withTaskCancellationHandler {
                    await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
                        if !jobs.isEmpty { c.resume() } else { wake = c }
                    }
                } onCancel: {
                    Task { @MainActor in
                        self.wake?.resume()
                        self.wake = nil
                    }
                }
                continue
            }
            let job = jobs.removeFirst()
            guard job.continuation != nil else { continue }
            do {
                let resp = try await session.translate(job.text)
                job.finish(.success(resp.targetText))
            } catch {
                job.finish(.failure(error))
            }
        }
    }
}

/// 在线兜底：Google（国内不通）→ MyMemory；记住上次成功的源排最前，免得每句都先干等超时
enum OnlineTranslator {
    static func translate(_ text: String) async -> String? {
        let q = String(text.prefix(500))
        let remembered = UserDefaults.standard.string(forKey: "tl_src")
        var order = ["google", "mymemory"]
        if let r = remembered, let i = order.firstIndex(of: r) { order.insert(order.remove(at: i), at: 0) }
        for name in order {
            if let r = await (name == "google" ? google(q) : myMemory(q)), !r.isEmpty {
                UserDefaults.standard.set(name, forKey: "tl_src")
                return r
            }
        }
        return nil
    }

    private static func get(_ url: URL) async -> Data? {
        var req = URLRequest(url: url)
        req.timeoutInterval = 6
        guard let (d, r) = try? await URLSession.shared.data(for: req), (r as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return d
    }

    private static func google(_ q: String) async -> String? {
        var c = URLComponents(string: "https://translate.googleapis.com/translate_a/single")!
        c.queryItems = [.init(name: "client", value: "gtx"), .init(name: "sl", value: "en"), .init(name: "tl", value: "zh-CN"),
                        .init(name: "dt", value: "t"), .init(name: "q", value: q)]
        guard let u = c.url, let d = await get(u),
              let arr = try? JSONSerialization.jsonObject(with: d) as? [Any],
              let parts = arr.first as? [Any] else { return nil }
        let s = parts.compactMap { ($0 as? [Any])?.first as? String }.joined()
        return s.isEmpty ? nil : s
    }

    private static func myMemory(_ q: String) async -> String? {
        var c = URLComponents(string: "https://api.mymemory.translated.net/get")!
        c.queryItems = [.init(name: "q", value: q), .init(name: "langpair", value: "en|zh-CN")]
        guard let u = c.url, let d = await get(u),
              let obj = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
              (obj["responseStatus"] as? Int) == 200,
              let t = (obj["responseData"] as? [String: Any])?["translatedText"] as? String,
              !t.localizedCaseInsensitiveContains("MYMEMORY WARNING") else { return nil }
        return t
    }
}

// MARK: - 英文词典（音标、词性、英文释义、真人发音）

struct DictEntry: Sendable {
    var phonetic: String
    var audioURL: URL?
    var partOfSpeech: String
    var definition: String
}

actor DictionaryService {
    static let shared = DictionaryService()
    private var cache: [String: DictEntry] = [:]
    private var misses: Set<String> = []

    static let posZh = [
        "noun": "名词", "verb": "动词", "adjective": "形容词", "adverb": "副词", "pronoun": "代词",
        "preposition": "介词", "conjunction": "连词", "interjection": "感叹词", "article": "冠词", "determiner": "限定词",
    ]

    /// 查不到原形时依次试基本形（studies → study）；每次请求 8 秒超时（#14 顺带：原来没有超时，接口挂起时一直显示「…」）
    func lookup(_ word: String) async -> DictEntry? {
        if let c = cache[word] { return c }
        if misses.contains(word) { return nil }
        for w in [word] + Inflection.baseForms(word) {
            for attempt in 0..<2 {
                switch await fetch(w) {
                case .found(let e):
                    cache[word] = e
                    return e
                case .notFound:
                    break
                case .networkError:
                    if attempt == 0 { try? await Task.sleep(for: .milliseconds(400)); continue }
                }
                break
            }
        }
        misses.insert(word)
        return nil
    }

    private enum Outcome { case found(DictEntry), notFound, networkError }

    private func fetch(_ w: String) async -> Outcome {
        guard let url = URL(string: "https://api.dictionaryapi.dev/api/v2/entries/en/" + (w.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? w)) else { return .notFound }
        var req = URLRequest(url: url)
        req.timeoutInterval = 8
        guard let (data, resp) = try? await URLSession.shared.data(for: req) else { return .networkError }
        guard (resp as? HTTPURLResponse)?.statusCode == 200,
              let arr = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]],
              let e = arr.first else { return .notFound }
        let phonetics = e["phonetics"] as? [[String: Any]] ?? []
        let ph = (e["phonetic"] as? String) ?? phonetics.compactMap { $0["text"] as? String }.first { !$0.isEmpty } ?? ""
        let audio = phonetics.compactMap { $0["audio"] as? String }.first { !$0.isEmpty }
        let meanings = e["meanings"] as? [[String: Any]] ?? []
        let pos = meanings.first?["partOfSpeech"] as? String ?? ""
        let def = ((meanings.first?["definitions"] as? [[String: Any]])?.first?["definition"] as? String) ?? ""
        return .found(DictEntry(phonetic: ph, audioURL: audio.flatMap(URL.init(string:)),
                                partOfSpeech: DictionaryService.posZh[pos] ?? pos, definition: def))
    }
}
