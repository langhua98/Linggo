import Foundation
import LinggoCore

/// 打包进 App 的只读数据：书目、词表、词根、词典、音节模式表。
/// 大的（ECDICT 600 KB、词霸一 960 KB）按需在后台解析，界面不等它们。
final class AppData: @unchecked Sendable {
    static let shared = AppData()

    let builtinBooks: [BookMeta]
    let catalog: [BookMeta]
    let seBooks: [BookMeta]

    private let lock = NSLock()
    private var deckCache: [String: [DeckWord]] = [:]
    private var _roots: [String: RootMeta]?
    private var _lexicon: Lexicon?
    private var _hyphenator: Hyphenator?

    private init() {
        builtinBooks = (try? CatalogLoader.builtin(AppData.data("books"))) ?? []
        catalog = (try? CatalogLoader.catalog(AppData.data("catalog"))) ?? []
        seBooks = (try? CatalogLoader.standardEbooks(AppData.data("se_books"))) ?? []
    }

    static func data(_ name: String) -> Data {
        guard let url = Bundle.main.url(forResource: name, withExtension: "json"),
              let d = try? Data(contentsOf: url) else { return Data("[]".utf8) }
        return d
    }

    // MARK: 词书

    struct DeckInfo: Identifiable, Hashable {
        let id: String
        let name: String
        let subtitle: String
        let ordered: Bool   // 按词根编排，必须顺序背
    }

    static let builtinDecks: [DeckInfo] = [
        DeckInfo(id: "cet4", name: "CET-4", subtitle: "大学英语四级核心词", ordered: false),
        DeckInfo(id: "cet6", name: "CET-6", subtitle: "大学英语六级核心词", ordered: false),
        DeckInfo(id: "ogden", name: "Ogden 850", subtitle: "基础英语 850 词", ordered: false),
        DeckInfo(id: "song1", name: "词霸天下38000之一", subtitle: "按词根编排 · 词族训练", ordered: true),
    ]

    static func isOrdered(_ deck: String) -> Bool { deck == "song1" }

    /// 同步取词表（内置的首次会解析一次 JSON，之后走缓存）
    func words(for deck: String) -> [DeckWord] {
        lock.lock()
        if let c = deckCache[deck] { lock.unlock(); return c }
        lock.unlock()
        let list: [DeckWord]
        switch deck {
        case "cet4": list = decode("cet4")
        case "cet6": list = decode("cet6")
        case "ogden": list = decode("ogden850")
        case "song1": list = decode("song1")
        default:
            if deck.hasPrefix("user:") { list = DeckStore.load(id: String(deck.dropFirst(5))) } else { list = [] }
        }
        lock.lock(); deckCache[deck] = list; lock.unlock()
        return list
    }

    func invalidateDeck(_ deck: String) {
        lock.lock(); deckCache[deck] = nil; lock.unlock()
    }

    private func decode(_ name: String) -> [DeckWord] {
        (try? JSONDecoder().decode([DeckWord].self, from: AppData.data(name))) ?? []
    }

    // MARK: 词根元数据（按词根链的首个变体匹配）

    var roots: [String: RootMeta] {
        lock.lock()
        if let r = _roots { lock.unlock(); return r }
        lock.unlock()
        let arr = (try? JSONDecoder().decode([RootMeta].self, from: AppData.data("roots"))) ?? []
        var map: [String: RootMeta] = [:]
        for r in arr { map[RootSplit.normalizeChain(r.root)] = r }
        lock.lock(); _roots = map; lock.unlock()
        return map
    }

    func rootMeta(for chain: String?) -> RootMeta? {
        guard let chain else { return nil }
        return roots[RootSplit.normalizeChain(chain)]
    }

    // MARK: 中英词典（词对齐 + 单词卡释义兜底）

    var lexicon: Lexicon {
        lock.lock()
        if let l = _lexicon { lock.unlock(); return l }
        lock.unlock()
        let l = Lexicon()
        l.add(words(for: "cet4"))
        l.add(words(for: "cet6"))
        l.add(words(for: "ogden"))
        l.add(decode("ecdict"))
        l.add(Lexicon.base)
        lock.lock(); _lexicon = l; lock.unlock()
        return l
    }

    /// 后台预热（打开书时调用，避免第一次查词卡顿）
    func warmUp() {
        DispatchQueue.global(qos: .utility).async {
            _ = self.lexicon
            _ = self.hyphenator
        }
    }

    var hyphenator: Hyphenator? {
        lock.lock()
        if let h = _hyphenator { lock.unlock(); return h }
        lock.unlock()
        let h = try? Hyphenator(json: AppData.data("hyphenation-en-us"))
        lock.lock(); _hyphenator = h; lock.unlock()
        return h
    }
}

/// 自备词书正文：Application Support/UserDecks/<id>.json
enum DeckStore {
    static var folder: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("UserDecks", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static func save(id: String, words: [DeckWord]) throws {
        try JSONEncoder().encode(words).write(to: folder.appendingPathComponent("\(id).json"), options: .atomic)
    }

    static func load(id: String) -> [DeckWord] {
        guard let d = try? Data(contentsOf: folder.appendingPathComponent("\(id).json")) else { return [] }
        return (try? JSONDecoder().decode([DeckWord].self, from: d)) ?? []
    }

    static func delete(id: String) {
        try? FileManager.default.removeItem(at: folder.appendingPathComponent("\(id).json"))
    }
}
