import Foundation

/// 书目的统一表示（内置书库 / 离线目录 / Standard Ebooks / Gutendex 在线结果 / 我的书架）
public struct BookMeta: Codable, Hashable, Identifiable, Sendable {
    public enum Source: String, Codable, Sendable { case gutenberg, standardEbooks, wikipedia, local }

    public var title: String
    public var author: String
    public var year: Int?
    public var categories: [String]
    /// 下载地址；Standard Ebooks 用 se://<slug>，Wikipedia 用文章 URL，本地文件用 local://<uuid>
    public var url: String
    public var mark: String?
    public var isbn: String?
    public var palette: [String]
    public var level: Int?
    public var gutenbergID: Int?
    public var source: Source

    public var id: String { url }

    public init(title: String, author: String, year: Int? = nil, categories: [String] = [], url: String,
                mark: String? = nil, isbn: String? = nil, palette: [String] = [], level: Int? = nil,
                gutenbergID: Int? = nil, source: Source) {
        self.title = title; self.author = author; self.year = year; self.categories = categories
        self.url = url; self.mark = mark; self.isbn = isbn; self.palette = palette; self.level = level
        self.gutenbergID = gutenbergID ?? BookMeta.gutenbergID(from: url); self.source = source
    }

    public static func gutenbergID(from url: String) -> Int? {
        for pattern in [#"/files/(\d+)/"#, #"/ebooks/(\d+)"#, #"/epub/(\d+)/"#] {
            if let r = url.range(of: pattern, options: .regularExpression) {
                let digits = url[r].filter(\.isNumber)
                if let v = Int(digits) { return v }
            }
        }
        return nil
    }

    public var seSlug: String? { url.hasPrefix("se://") ? String(url.dropFirst(5)) : nil }

    public var coverURL: URL? {
        if let isbn, !isbn.isEmpty, isbn != "null" { return URL(string: "https://covers.openlibrary.org/b/isbn/\(isbn)-M.jpg") }
        if let id = gutenbergID { return URL(string: "https://www.gutenberg.org/cache/epub/\(id)/pg\(id).cover.medium.jpg") }
        return nil
    }
}

public enum CatalogLoader {
    struct RawBook: Decodable { let t: String; let a: String; let y: Int?; let cat: [String]; let url: String; let mark: String?; let isbn: String?; let pal: [String]?; let level: Int? }
    struct RawCatalog: Decodable { let id: Int; let t: String; let a: String; let y: Int?; let cat: [String]; let mark: String? }
    struct RawSE: Decodable { let t: String; let a: String; let y: Int?; let level: Int?; let cat: [String]; let slug: String; let mark: String?; let pal: [String]? }

    public static let palettes: [[String]] = [
        ["#7B6CF6", "#B794F4"], ["#48BB78", "#F6E05E"], ["#F6AD55", "#FC8181"],
        ["#63B3ED", "#2B6CB0"], ["#F687B3", "#B83280"], ["#68D391", "#276749"],
        ["#ECC94B", "#C05621"], ["#76E4F7", "#0987A0"], ["#FC8181", "#9AE6B4"],
        ["#C53030", "#1A202C"], ["#2C5282", "#81E6D9"], ["#B7791F", "#1A202C"],
    ]

    public static func builtin(_ data: Data) throws -> [BookMeta] {
        try JSONDecoder().decode([RawBook].self, from: data).map {
            BookMeta(title: $0.t, author: $0.a, year: $0.y, categories: $0.cat, url: $0.url, mark: $0.mark,
                     isbn: $0.isbn, palette: $0.pal ?? [], level: $0.level, source: .gutenberg)
        }
    }

    public static func catalog(_ data: Data) throws -> [BookMeta] {
        try JSONDecoder().decode([RawCatalog].self, from: data).map {
            BookMeta(title: $0.t, author: $0.a, year: $0.y, categories: $0.cat,
                     url: "https://www.gutenberg.org/files/\($0.id)/\($0.id)-0.txt",
                     mark: ($0.mark?.isEmpty ?? true) ? nil : $0.mark, palette: palettes[$0.id % palettes.count],
                     gutenbergID: $0.id, source: .gutenberg)
        }
    }

    public static func standardEbooks(_ data: Data) throws -> [BookMeta] {
        try JSONDecoder().decode([RawSE].self, from: data).map {
            BookMeta(title: $0.t, author: $0.a, year: $0.y, categories: $0.cat, url: "se://\($0.slug)",
                     mark: $0.mark, palette: $0.pal ?? [], level: $0.level, source: .standardEbooks)
        }
    }
}

// MARK: - 本地搜索（对应 localSearch 的评分规则）

public enum BookSearch {
    public static func normalize(_ s: String) -> String {
        s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US"))
    }

    public static func score(_ b: BookMeta, query: String) -> Int {
        let qn = normalize(query.trimmingCharacters(in: .whitespaces))
        if qn.isEmpty { return 0 }
        let words = qn.split(whereSeparator: \.isWhitespace).map(String.init)
        let tl = normalize(b.title), al = normalize(b.author)
        if tl == qn { return 1000 }
        var s = 0
        if tl.hasPrefix(qn) { s += 80 } else if tl.contains(qn) { s += 50 }
        let tHits = words.filter { tl.contains($0) }.count
        let aHits = words.filter { al.contains($0) }.count
        if tHits == words.count && words.count > 1 { s += 40 }
        s += tHits * 15
        if aHits == words.count { s += 20 }
        s += aHits * 8
        return s
    }

    /// 按分数降序，最多 limit 条
    public static func search(_ pool: [BookMeta], query: String, limit: Int = 30) -> [BookMeta] {
        var seen = Set<String>()
        return pool
            .filter { seen.insert($0.url).inserted }
            .map { ($0, score($0, query: query)) }
            .filter { $0.1 > 0 }
            .sorted { $0.1 > $1.1 }
            .prefix(limit)
            .map(\.0)
    }
}

// MARK: - 自备词书导入（对应 userdeck.js 的 parseDeckFile）

public enum DeckParser {
    public enum ParseError: Error, LocalizedError, Equatable {
        case empty, badJSON(String), noEntries(String)
        public var errorDescription: String? {
            switch self {
            case .empty: return "文件是空的"
            case .badJSON(let m): return "JSON 格式有误：\(m)"
            case .noEntries(let m): return m
            }
        }
    }

    /// 宽容解析：JSON 数组（w/word + cn/meaning/def）或 CSV/TSV（单词,音标,释义 / 单词,释义）
    public static func parse(_ text: String) throws -> [DeckWord] {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { throw ParseError.empty }
        if trimmed.hasPrefix("[") {
            guard let data = trimmed.data(using: .utf8) else { throw ParseError.empty }
            let obj: Any
            do { obj = try JSONSerialization.jsonObject(with: data) } catch { throw ParseError.badJSON(error.localizedDescription) }
            guard let arr = obj as? [Any] else { throw ParseError.badJSON("顶层必须是数组") }
            var words: [DeckWord] = []
            for case let item as [String: Any] in arr {
                func str(_ keys: String...) -> String {
                    for k in keys { if let v = item[k] { return "\(v)".trimmingCharacters(in: .whitespaces) } }
                    return ""
                }
                let w = str("w", "word"), ph = str("ph", "phonetic"), cn = str("cn", "meaning", "def")
                if w.isEmpty || cn.isEmpty { continue }
                let root = item["root"] as? String
                words.append(DeckWord(w: w, ph: ph.isEmpty ? nil : ph, cn: cn, root: root))
            }
            if words.isEmpty { throw ParseError.noEntries("JSON 里没有一条有效词条（需要 w/word 和 cn/meaning/def 字段）") }
            return words
        }
        let lines = trimmed.components(separatedBy: CharacterSet.newlines).filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        guard let first = lines.first else { throw ParseError.empty }
        let sep: Character = first.filter { $0 == "\t" }.count > first.filter { $0 == "," }.count ? "\t" : ","
        let start = first.range(of: #"单词|word"#, options: [.regularExpression, .caseInsensitive]) != nil ? 1 : 0
        var words: [DeckWord] = []
        for line in lines.dropFirst(start) {
            let cols = line.split(separator: sep, omittingEmptySubsequences: false).map {
                var c = $0.trimmingCharacters(in: .whitespaces)
                if c.count >= 2, c.hasPrefix("\""), c.hasSuffix("\"") { c = String(c.dropFirst().dropLast()) }
                return c
            }
            var w = "", ph = "", cn = ""
            if cols.count >= 3 { w = cols[0]; ph = cols[1]; cn = cols[2] }
            else if cols.count == 2 { w = cols[0]; cn = cols[1] }
            else { continue }
            if w.isEmpty || cn.isEmpty { continue }
            words.append(DeckWord(w: w, ph: ph.isEmpty ? nil : ph, cn: cn))
        }
        if words.isEmpty { throw ParseError.noEntries("一条有效词条都没解析出来（每行至少需要「单词,释义」两列）") }
        return words
    }
}

// MARK: - Gutenberg 镜像（主站维护 / 限流时用）

public enum GutenbergMirrors {
    /// 官方镜像（同一套 1/2/3/123/ 目录结构）
    public static let hosts = [
        "https://gutenberg.pglaf.org",
        "https://mirrors.xmission.com/gutenberg",
        "https://mirror.csclub.uwaterloo.ca/gutenberg",
    ]

    /// 编号 → 镜像目录：521 → "5/2/521"，9 → "0/9"
    public static func directory(_ id: Int) -> String {
        let s = String(id)
        if s.count == 1 { return "0/\(s)" }
        return s.dropLast().map(String.init).joined(separator: "/") + "/" + s
    }

    /// 主站地址之外，可以依次尝试的镜像地址（文件名优先沿用原地址的，再试 -0.txt / .txt）
    public static func candidates(for url: String, id: Int?) -> [String] {
        guard let id = id ?? BookMeta.gutenbergID(from: url) else { return [] }
        var names: [String] = []
        let last = url.split(separator: "/").last.map(String.init) ?? ""
        if url.contains("/files/"), last.hasSuffix(".txt") { names.append(last) }
        for n in ["\(id)-0.txt", "\(id).txt"] where !names.contains(n) { names.append(n) }
        let dir = directory(id)
        var out: [String] = []
        for n in names { for h in hosts { out.append("\(h)/\(dir)/\(n)") } }
        return out
    }
}
