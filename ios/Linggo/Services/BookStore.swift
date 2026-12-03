import Foundation
import CryptoKit
import LinggoCore

/// 书的正文：下载、清洗、存进沙盒（Application Support/Books），不再受浏览器缓存配额和清理策略影响。
/// 原生请求不受 CORS 限制，直接连 Gutenberg / Standard Ebooks；
/// 自建的 Cloudflare Worker（边缘 + KV 缓存）只作为直连失败时的备用，不再需要公共 CORS 代理。
@MainActor
final class BookStore: ObservableObject {
    static let shared = BookStore()

    /// url → 0...1；有值表示正在下载
    @Published private(set) var progress: [String: Double] = [:]
    /// 已缓存的书（url 集合），书库卡片显示「继续阅读」用
    @Published private(set) var cached: Set<String> = []

    private var inflight: [String: Task<String, Error>] = [:]
    static let workerProxy = "https://linggo-proxy.langhua98.workers.dev"

    private init() {
        refreshCached()
    }

    nonisolated static var folder: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("Books", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    nonisolated static func file(for url: String) -> URL {
        let h = SHA256.hash(data: Data(url.utf8)).map { String(format: "%02x", $0) }.joined()
        return folder.appendingPathComponent(String(h.prefix(32)) + ".txt")
    }

    private var index: [String: String] {
        get { (UserDefaults.standard.dictionary(forKey: "bookFileIndex") as? [String: String]) ?? [:] }
        set { UserDefaults.standard.set(newValue, forKey: "bookFileIndex") }
    }

    private func refreshCached() {
        cached = Set(index.keys.filter { FileManager.default.fileExists(atPath: BookStore.file(for: $0).path) })
    }

    func isCached(_ book: BookMeta) -> Bool { cached.contains(book.url) }

    func cachedText(_ book: BookMeta) -> String? {
        guard cached.contains(book.url) else { return nil }
        return try? String(contentsOf: BookStore.file(for: book.url), encoding: .utf8)
    }

    func save(_ text: String, for url: String) throws {
        try text.write(to: BookStore.file(for: url), atomically: true, encoding: .utf8)
        var idx = index
        idx[url] = BookStore.file(for: url).lastPathComponent
        index = idx
        cached.insert(url)
    }

    func delete(_ url: String) {
        try? FileManager.default.removeItem(at: BookStore.file(for: url))
        var idx = index
        idx[url] = nil
        index = idx
        cached.remove(url)
    }

    func deleteAll() {
        for url in index.keys { try? FileManager.default.removeItem(at: BookStore.file(for: url)) }
        index = [:]
        cached = []
    }

    var totalBytes: Int64 {
        let files = (try? FileManager.default.contentsOfDirectory(at: BookStore.folder, includingPropertiesForKeys: [.fileSizeKey])) ?? []
        return files.reduce(0) { $0 + Int64((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
    }

    /// 取正文：有缓存直接读，没有就下载（同一本书并发请求只下一次）
    func text(for book: BookMeta) async throws -> String {
        if let t = cachedText(book) { return t }
        if let task = inflight[book.url] { return try await task.value }
        let task = Task<String, Error> { [weak self] in
            guard let self else { throw CancellationError() }
            return try await self.download(book)
        }
        inflight[book.url] = task
        defer { inflight[book.url] = nil; progress[book.url] = nil }
        let t = try await task.value
        try save(t, for: book.url)
        return t
    }

    private func download(_ book: BookMeta) async throws -> String {
        progress[book.url] = 0
        switch book.source {
        case .standardEbooks:
            guard let slug = book.seSlug else { throw URLError(.badURL) }
            let url = "https://standardebooks.org/ebooks/\(slug)/text/single-page"
            let html = try await fetchWithFallback(url, key: book.url)
            var txt = await Task.detached { TextProcessing.htmlToText(html) }.value
            if let mark = book.mark, !mark.isEmpty, let r = txt.range(of: mark), txt.distance(from: txt.startIndex, to: r.lowerBound) > 0 {
                txt = String(txt[r.lowerBound...])
            }
            return txt
        case .wikipedia:
            return try await WikipediaService.articleText(title: book.title)
        case .local:
            throw URLError(.fileDoesNotExist)
        case .gutenberg:
            // 主站 → 官方镜像 → 自建 Worker（主站维护时会整站 503，2026-12 实际遇到过）
            let mirrors = GutenbergMirrors.candidates(for: book.url, id: book.gutenbergID)
            let raw = try await fetchWithFallback(book.url, key: book.url, mirrors: mirrors)
            let mark = book.mark
            return await Task.detached { TextProcessing.stripGutenberg(raw, mark: mark) }.value
        }
    }

    /// 先直连，再试镜像；都失败（含 15 秒没有新数据）再走自建 Worker
    private func fetchWithFallback(_ url: String, key: String, mirrors: [String] = []) async throws -> String {
        var candidates: [URL] = []
        if let u = URL(string: url) { candidates.append(u) }
        candidates += mirrors.compactMap(URL.init(string:))
        if let enc = url.addingPercentEncoding(withAllowedCharacters: .alphanumerics),
           let u = URL(string: "\(BookStore.workerProxy)/?url=\(enc)") { candidates.append(u) }
        var lastError: Error = URLError(.cannotConnectToHost)
        for u in candidates {
            do {
                return try await BookStore.stream(u) { [weak self] p in
                    Task { @MainActor in
                        if self?.progress[key] != nil { self?.progress[key] = p }
                    }
                }
            } catch {
                if error is CancellationError { throw error }
                lastError = error
                progress[key] = 0
            }
        }
        throw lastError
    }

    /// 流式下载 + 停滞看门狗：15 秒收不到新字节才放弃，慢但还在走的大书不会被误杀
    nonisolated private static func stream(_ url: URL, onProgress: @escaping @Sendable (Double) -> Void) async throws -> String {
        var req = URLRequest(url: url)
        req.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) Linggo", forHTTPHeaderField: "User-Agent")
        req.timeoutInterval = 15
        let (bytes, resp) = try await URLSession.shared.bytes(for: req)
        guard let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw URLError(.badServerResponse)
        }
        // 要的是 .txt 却回了网页（维护页 / 验证页），当失败处理，换下一个地址
        if url.path.hasSuffix(".txt") || url.query?.contains(".txt") == true,
           (http.value(forHTTPHeaderField: "Content-Type") ?? "").contains("html") {
            throw URLError(.cannotParseResponse)
        }
        let total = resp.expectedContentLength
        var data = Data()
        if total > 0 { data.reserveCapacity(Int(total)) }
        var lastReport = Date.distantPast
        var buffer: [UInt8] = []
        buffer.reserveCapacity(64 * 1024)
        for try await b in bytes {
            buffer.append(b)
            if buffer.count >= 64 * 1024 {
                data.append(contentsOf: buffer)
                buffer.removeAll(keepingCapacity: true)
                if Date().timeIntervalSince(lastReport) > 0.2 {
                    lastReport = Date()
                    onProgress(total > 0 ? min(0.99, Double(data.count) / Double(total)) : min(0.9, Double(data.count) / 2_000_000))
                }
            }
        }
        data.append(contentsOf: buffer)
        guard !data.isEmpty else { throw URLError(.zeroByteResource) }
        onProgress(1)
        return String(decoding: data, as: UTF8.self)
    }
}

// MARK: - 在线书源（Gutendex 搜索、Wikipedia 简介 / 每日英语）

enum GutendexService {
    struct Response: Decodable { let results: [Item] }
    struct Item: Decodable {
        struct Person: Decodable { let name: String; let birth_year: Int? }
        let id: Int
        let title: String
        let authors: [Person]
        let subjects: [String]?
        let bookshelves: [String]?
        let formats: [String: String]
    }

    static let topics: [String: String] = [
        "mystery": "detective", "adventure": "adventure", "scifi": "science fiction",
        "horror": "horror", "short": "short stories", "classic": "fiction",
    ]

    static func search(query: String, topic: String?) async -> [BookMeta] {
        var comps = URLComponents(string: "https://gutendex.com/books/")!
        var items = [URLQueryItem(name: "languages", value: "en")]
        if !query.isEmpty { items.append(URLQueryItem(name: "search", value: query)) }
        if let topic { items.append(URLQueryItem(name: "topic", value: topic)) }
        comps.queryItems = items
        guard let url = comps.url else { return [] }
        var req = URLRequest(url: url)
        req.timeoutInterval = 12
        guard let (data, _) = try? await URLSession.shared.data(for: req),
              let resp = try? JSONDecoder().decode(Response.self, from: data) else { return [] }
        return resp.results.map(toBook)
    }

    static func toBook(_ g: Item) -> BookMeta {
        let raw = g.authors.first?.name ?? "Unknown"
        let author = raw.contains(",") ? raw.components(separatedBy: ", ").reversed().joined(separator: " ") : raw
        let txt = g.formats["text/plain; charset=utf-8"] ?? g.formats["text/plain; charset=us-ascii"]
            ?? g.formats["text/plain"] ?? "https://www.gutenberg.org/files/\(g.id)/\(g.id)-0.txt"
        let subj = ((g.subjects ?? []) + (g.bookshelves ?? [])).joined(separator: " ").lowercased()
        var cat: [String] = []
        func has(_ p: String) -> Bool { subj.range(of: p, options: .regularExpression) != nil }
        if has("detective|mystery|crime|thriller") { cat.append("mystery") }
        if has("adventure|sea voyage|island|pirate") { cat.append("adventure") }
        if has("science fiction|sci-fi|utopia") { cat.append("scifi") }
        if has("horror|ghost|supernatural|gothic") { cat.append("horror") }
        if has("short stor|tales|fable|sketch") { cat.append("short") }
        if cat.isEmpty { cat.append("classic") }
        return BookMeta(title: g.title, author: author, year: g.authors.first?.birth_year, categories: cat, url: txt,
                        palette: CatalogLoader.palettes[g.id % CatalogLoader.palettes.count], gutenbergID: g.id, source: .gutenberg)
    }
}

enum WikipediaService {
    struct Summary { let text: String; let thumbnail: URL? }

    /// 书的简介：先查书名，再查「书名 (novel)」
    static func summary(for title: String) async -> Summary? {
        for q in [title, title + " (novel)"] {
            let path = q.replacingOccurrences(of: " ", with: "_").addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? q
            guard let url = URL(string: "https://en.wikipedia.org/api/rest_v1/page/summary/\(path)") else { continue }
            var req = URLRequest(url: url)
            req.timeoutInterval = 8
            guard let (data, resp) = try? await URLSession.shared.data(for: req),
                  (resp as? HTTPURLResponse)?.statusCode == 200,
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  obj["type"] as? String == "standard",
                  var text = obj["extract"] as? String else { continue }
            if text.count > 360, let cut = text.prefix(360).lastIndex(of: " ") { text = String(text[..<cut]) + "…" }
            let thumb = (obj["thumbnail"] as? [String: Any])?["source"] as? String
            return Summary(text: text, thumbnail: thumb.flatMap(URL.init(string:)))
        }
        return nil
    }

    struct Article: Identifiable, Hashable {
        let title: String
        let extract: String
        let image: URL?
        var id: String { title }
        var book: BookMeta {
            let url = "https://simple.wikipedia.org/wiki/" + (title.replacingOccurrences(of: " ", with: "_").addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? title)
            return BookMeta(title: title, author: "Simple English Wikipedia", url: url, palette: ["#3498db", "#2980b9"], source: .wikipedia)
        }
    }

    /// 每日英语：Simple English Wikipedia 随机 8 篇
    static func randomArticles() async -> [Article] {
        let s = "https://simple.wikipedia.org/w/api.php?action=query&generator=random&grnnamespace=0&grnlimit=8&prop=extracts%7Cpageimages&exintro=1&exsentences=2&explaintext=1&pithumbsize=400&format=json"
        guard let url = URL(string: s) else { return [] }
        var req = URLRequest(url: url)
        req.timeoutInterval = 12
        guard let (data, _) = try? await URLSession.shared.data(for: req),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let pages = (obj["query"] as? [String: Any])?["pages"] as? [String: [String: Any]] else { return [] }
        return pages.values.compactMap { p in
            guard let t = p["title"] as? String else { return nil }
            let ex = String(((p["extract"] as? String) ?? "").prefix(120)).trimmingCharacters(in: .whitespacesAndNewlines)
            let img = ((p["thumbnail"] as? [String: Any])?["source"] as? String).flatMap(URL.init(string:))
            return Article(title: t, extract: ex, image: img)
        }
    }

    static func articleText(title: String) async throws -> String {
        var comps = URLComponents(string: "https://simple.wikipedia.org/w/api.php")!
        comps.queryItems = [
            .init(name: "action", value: "query"), .init(name: "titles", value: title),
            .init(name: "prop", value: "extracts"), .init(name: "format", value: "json"), .init(name: "explaintext", value: "1"),
        ]
        var req = URLRequest(url: comps.url!)
        req.timeoutInterval = 15
        let (data, _) = try await URLSession.shared.data(for: req)
        guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let pages = (obj["query"] as? [String: Any])?["pages"] as? [String: [String: Any]],
              let text = pages.values.first?["extract"] as? String, !text.isEmpty else {
            throw URLError(.cannotDecodeContentData)
        }
        return text.replacingOccurrences(of: #"\n{4,}"#, with: "\n\n\n", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
