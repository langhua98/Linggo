import Foundation
import SwiftData
import LinggoCore

/// 点中的一个词（驱动单词卡）
struct WordSelection: Identifiable, Equatable {
    let word: String          // 规范化后的小写词
    let display: String       // 原文里的写法
    let sentence: String
    let sentenceIndex: Int
    let range: NSRange        // 词在句子里的位置
    let bookTitle: String?
    var id: String { "\(sentenceIndex):\(range.location):\(word)" }
}

/// 阅读器的状态：译文缓存、对齐结果、背单词模式里揭开的词、跳转请求。
/// 译文不做 @Published——到一句就整页重绘太浪费，改由表格按行刷新（onTranslated）。
@MainActor
final class ReaderModel: ObservableObject {
    struct Jump: Equatable { let sentence: Int; let id = UUID() }

    let session: ReaderSession
    var document: ReaderDocument { session.document }

    @Published var selection: WordSelection?
    @Published var jump: Jump?

    private(set) var translations: [Int: String] = [:]
    private(set) var alignments: [Int: [AlignSpan]] = [:]
    private(set) var failed: Set<Int> = []
    private var pending: Set<Int> = []
    private(set) var revealed: Set<String> = []

    /// 某句的译文到了 / 失败了 → 表格刷新那一段
    var onTranslated: ((Int) -> Void)?

    init(session: ReaderSession) {
        self.session = session
    }

    func jumpTo(_ sentence: Int) {
        jump = Jump(sentence: sentence)
    }

    // MARK: 译文

    /// 某段需要显示了：把还没翻的句子排进翻译队列
    func requestTranslations(paragraph p: Int) {
        guard p < document.paragraphs.count else { return }
        let para = document.paragraphs[p]
        if para.isHeading { return }
        for i in para.sentences where translations[i] == nil && !pending.contains(i) && !failed.contains(i) {
            translate(i)
        }
    }

    /// 修 #15：失败不再把「[翻译失败]」当译文永久存下，而是标记失败、点一下重试
    func retry(_ i: Int) {
        failed.remove(i)
        TranslationService.shared.resetSystemFailures()
        translate(i)
        onTranslated?(i)
    }

    private func translate(_ i: Int) {
        guard i < document.sentences.count else { return }
        let text = document.sentences[i]
        if let c = TranslationService.shared.cached(text) {
            store(i, c)
            return
        }
        pending.insert(i)
        Task { @MainActor in
            do {
                let zh = try await TranslationService.shared.translate(text)
                self.pending.remove(i)
                self.store(i, zh)
                self.onTranslated?(i)
            } catch {
                self.pending.remove(i)
                self.failed.insert(i)
                self.onTranslated?(i)
            }
        }
    }

    private func store(_ i: Int, _ zh: String) {
        translations[i] = zh
        alignments[i] = Aligner.align(sentence: document.sentences[i], translation: zh, lexicon: AppData.shared.lexicon)
    }

    func isPending(_ i: Int) -> Bool { pending.contains(i) }

    // MARK: 背单词模式

    static let maskSkip: Set<String> = ["that", "this", "with", "from", "have", "were", "they", "their", "there",
                                         "what", "when", "which", "would", "could", "should", "been", "into", "than",
                                         "then", "them", "your", "will", "said", "very", "some", "only", "upon"]

    /// 确定性地遮住约 35% 的实词（同一本书每次遮的一样，便于复习）
    func isMasked(sentence i: Int, token: WordToken) -> Bool {
        guard token.word.count >= 4, !Self.maskSkip.contains(token.word) else { return false }
        if revealed.contains("\(i):\(token.range.location)") { return false }
        var h: UInt32 = 2166136261
        for b in token.word.utf8 { h = (h ^ UInt32(b)) &* 16777619 }
        h = (h ^ UInt32(truncatingIfNeeded: i)) &* 16777619
        return h % 100 < 35
    }

    func reveal(sentence i: Int, location: Int) {
        revealed.insert("\(i):\(location)")
    }

    // MARK: 点词

    func select(sentence i: Int, token: WordToken) {
        let s = document.sentences[i]
        let display = (s as NSString).substring(with: token.range)
        selection = WordSelection(word: token.word, display: display, sentence: s, sentenceIndex: i,
                                  range: token.range, bookTitle: session.book.title)
    }
}

/// 阅读进度存档（只存读到第几句，设置是全局的）
@MainActor
enum ProgressSaver {
    static func save(book: BookMeta, index: Int, count: Int, _ ctx: ModelContext) {
        let url = book.url
        var d = FetchDescriptor<ReadingProgress>(predicate: #Predicate { $0.bookURL == url })
        d.fetchLimit = 1
        if let p = try? ctx.fetch(d).first {
            p.sentenceIndex = index
            p.sentenceCount = count
            p.updatedAt = .now
        } else {
            ctx.insert(ReadingProgress(book: book, sentenceIndex: index, sentenceCount: count))
        }
        try? ctx.save()
    }

    static func saved(_ url: String, _ ctx: ModelContext) -> Int? {
        var d = FetchDescriptor<ReadingProgress>(predicate: #Predicate { $0.bookURL == url })
        d.fetchLimit = 1
        return try? ctx.fetch(d).first?.sentenceIndex
    }
}
