import Foundation
import SwiftData
import LinggoCore

/// 一轮复习：组卡、评分、「不认识」的卡稍后再出、撤销。
/// 词根编排的词书（词霸天下）按组走：组前对照表 → 组内单词卡 → 辨析题 → 词族回忆卡。
@MainActor
final class FlashcardSession: ObservableObject {
    enum Kind {
        case word(DeckWord, siblings: [DeckWord])
        case intro(SessionBuilder.FamilyGroup, RootMeta?)
        case quiz(DeckWord, options: [DeckWord])
        case recall(RootMeta, words: [DeckWord])
    }

    struct Card: Identifiable {
        let id = UUID()
        let kind: Kind
    }

    struct Results { var again = 0, hard = 0, good = 0, easy = 0, quizRight = 0, quizWrong = 0 }

    let deck: String
    let deckName: String
    @Published private(set) var queue: [Card] = []
    @Published private(set) var index = 0
    @Published var flipped = false
    @Published private(set) var results = Results()
    /// 辨析题：选了哪个
    @Published var quizPick: String?

    private var history: [(queue: [Card], index: Int, results: Results, snapshot: StudyService.Snapshot?)] = []
    private var againCount: [String: Int] = [:]
    private(set) var rootIndex: [String: (pos: Int, size: Int)] = [:]
    private(set) var wordCount = 0

    var rootsDeck: String { "roots:" + deck }
    var current: Card? { index < queue.count ? queue[index] : nil }
    var finished: Bool { !queue.isEmpty && index >= queue.count }
    var canUndo: Bool { !history.isEmpty }
    var progressText: String { "\(min(index + 1, queue.count)) / \(queue.count)" }

    init(deck: String, deckName: String) {
        self.deck = deck
        self.deckName = deckName
    }

    // MARK: 组卡

    func build(size: Int, _ ctx: ModelContext) {
        let now = Date()
        let words: [DeckWord]
        if deck == "book" {
            let entries = (try? ctx.fetch(FetchDescriptor<VocabEntry>(sortBy: [SortDescriptor(\.addedAt)]))) ?? []
            words = entries.map { DeckWord(w: $0.word, ph: nil, cn: $0.meaning.isEmpty ? (AppData.shared.lexicon.lookup($0.word) ?? "") : $0.meaning, root: nil) }
        } else {
            words = AppData.shared.words(for: deck)
        }
        let status = StudyService.statuses(deck: deck, ctx)
        var cards: [Card] = []

        if words.contains(where: { $0.root != nil }) {
            rootIndex = SessionBuilder.rootIndex(words)
            let groups = SessionBuilder.familyGroups(words)
            let picked = SessionBuilder.groupSession(groups, status: status, n: size, now: now)
            let rootStatus = StudyService.statuses(deck: rootsDeck, ctx)
            var rootCards = 0
            var byGroup: [Int: [SessionBuilder.GroupCard]] = [:]
            for c in picked { byGroup[c.group, default: []].append(c) }
            for g in byGroup.keys.sorted() {
                guard let items = byGroup[g], let first = items.first else { continue }
                let siblings = first.siblings
                let meta = AppData.shared.rootMeta(for: first.word.root)
                let group = SessionBuilder.FamilyGroup(root: first.word.root, words: siblings)
                if siblings.count >= 2 { cards.append(Card(kind: .intro(group, meta))) }
                for it in items { cards.append(Card(kind: .word(it.word, siblings: siblings))) }
                // 辨析题：同族至少 3 个词才有意义
                if siblings.count >= 3, let target = items.randomElement()?.word {
                    var opts = Array(siblings.filter { $0.w != target.w }.shuffled().prefix(3))
                    opts.append(target)
                    cards.append(Card(kind: .quiz(target, options: opts.shuffled())))
                }
                // 词族回忆卡：一轮最多 2 张，到期或没做过才出
                if let meta, siblings.count >= 3, rootCards < 2 {
                    let key = "\(meta.no):recall"
                    if rootStatus[key].map({ $0.due <= now }) ?? true {
                        cards.append(Card(kind: .recall(meta, words: siblings)))
                        rootCards += 1
                    }
                }
            }
        } else if AppData.isOrdered(deck) {
            cards = SessionBuilder.ordered(words, status: status, n: size, now: now).map { Card(kind: .word($0, siblings: [])) }
        } else {
            var due: [DeckWord] = [], new: [DeckWord] = [], rest: [DeckWord] = []
            for w in words {
                if let s = status[w.w] { if s.due <= now { due.append(w) } else { rest.append(w) } } else { new.append(w) }
            }
            // 生词本：都背过了也能再复习一遍（最早到期的优先）；词书则只出新词和到期词
            let filler = deck == "book" ? rest.sorted { (status[$0.w]?.due ?? now) < (status[$1.w]?.due ?? now) } : []
            cards = SessionBuilder.build(due: due, new: new, n: size, filler: Array(filler.prefix(size)))
                .map { Card(kind: .word($0, siblings: [])) }
        }
        queue = cards
        wordCount = cards.filter { if case .word = $0.kind { return true }; return false }.count
        index = 0
        flipped = false
        results = Results()
        history = []
        againCount = [:]
        quizPick = nil
    }

    // MARK: 操作

    func rate(_ rating: Rating, _ ctx: ModelContext) {
        guard let card = current else { return }
        switch card.kind {
        case .word(let w, _):
            let snap = StudyService.snapshot(deck: deck, word: w.w, ctx)
            pushHistory(snap)
            StudyService.rate(deck: deck, word: w.w, rating: rating, ctx)
            switch rating {
            case .again: results.again += 1
            case .hard: results.hard += 1
            case .good: results.good += 1
            case .easy: results.easy += 1
            }
            // 不认识：隔 3 张再出一次（同一个词一轮最多回炉 2 次）
            if rating == .again, againCount[w.w, default: 0] < 2 {
                againCount[w.w, default: 0] += 1
                let at = min(queue.count, index + 4)
                queue.insert(Card(kind: card.kind), at: at)
            }
        case .recall(let meta, _):
            let key = "\(meta.no):recall"
            pushHistory(StudyService.snapshot(deck: rootsDeck, word: key, ctx))
            StudyService.rate(deck: rootsDeck, word: key, rating: rating, ctx)
        default:
            pushHistory(nil)
        }
        advance()
    }

    /// 组前对照表 / 辨析题：看完继续
    func proceed() {
        guard let card = current else { return }
        if case .quiz(let target, _) = card.kind, let pick = quizPick {
            pushHistory(nil)
            if pick == target.w { results.quizRight += 1 } else { results.quizWrong += 1 }
        } else {
            pushHistory(nil)
        }
        advance()
    }

    func undo(_ ctx: ModelContext) {
        guard let h = history.popLast() else { return }
        if let s = h.snapshot { StudyService.restore(s, ctx) }
        queue = h.queue
        index = h.index
        results = h.results
        flipped = false
        quizPick = nil
    }

    private func pushHistory(_ snap: StudyService.Snapshot?) {
        history.append((queue, index, results, snap))
        if history.count > 50 { history.removeFirst() }
    }

    private func advance() {
        index += 1
        flipped = false
        quizPick = nil
    }
}
