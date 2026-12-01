import Foundation

/// 词表里的一条：{"w":"abandon","ph":"/əˈbændən/","cn":"放弃；遗弃","root":"-band-"}
public struct DeckWord: Codable, Hashable, Sendable {
    public var w: String
    public var ph: String?
    public var cn: String
    public var root: String?

    public init(w: String, ph: String? = nil, cn: String, root: String? = nil) {
        self.w = w; self.ph = ph; self.cn = cn; self.root = root
    }
}

/// 词根元数据（词根.json）
public struct RootMeta: Codable, Hashable, Sendable {
    public struct Source: Codable, Hashable, Sendable {
        public var lang: String?
        public var word: String?
        public var gloss: String?
    }
    public var no: Int
    public var root: String
    public var mean: String?
    public var extend: String?
    public var src: Source?
}

/// 组卡时只需要知道每个词「学过没有、何时到期、答对几次」
public struct CardStatus: Sendable {
    public var due: Date
    public var correct: Int
    public init(due: Date, correct: Int) { self.due = due; self.correct = correct }
}

public enum SessionBuilder {
    /// 待复习卡最多占一轮的 70%，留名额给新词（否则 due 攒多了就永远见不到新词）
    public static let dueShare = 0.7

    /// 随机组卡（对应 buildSession）。n <= 0 表示全部。
    public static func build<T>(due: [T], new: [T], n: Int, filler: [T] = [],
                                shuffle: ([T]) -> [T] = { $0.shuffled() }) -> [T] {
        let d = shuffle(due), w = shuffle(new), f = shuffle(filler)
        if n <= 0 { return d + w + f }
        let dueTaken = min(d.count, max(1, Int(ceil(Double(n) * dueShare))))
        var out = Array(d.prefix(dueTaken))
        for src in [w, Array(d.dropFirst(dueTaken)), f] {
            for item in src where out.count < n { out.append(item) }
            if out.count >= n { break }
        }
        return shuffle(out)
    }

    /// 顺序组卡（按词根编排但没有 root 字段的词书），对应 orderedSession
    public static func ordered(_ list: [DeckWord], status: [String: CardStatus], n: Int, now: Date) -> [DeckWord] {
        var due: [(Int, DeckWord)] = [], neu: [(Int, DeckWord)] = []
        for (i, w) in list.enumerated() {
            if let p = status[w.w] {
                if p.due <= now { due.append((i, w)) }
            } else {
                neu.append((i, w))
            }
        }
        if n <= 0 { return (due + neu).sorted { $0.0 < $1.0 }.map(\.1) }
        let dueTaken = min(due.count, max(1, Int(ceil(Double(n) * dueShare))))
        var out = Array(due.prefix(dueTaken))
        for src in [neu, Array(due.dropFirst(dueTaken))] {
            for item in src where out.count < n { out.append(item) }
            if out.count >= n { break }
        }
        return out.sorted { $0.0 < $1.0 }.map(\.1)
    }

    public struct FamilyGroup: Sendable {
        public var root: String?
        public var words: [DeckWord]
        public init(root: String?, words: [DeckWord]) { self.root = root; self.words = words }
    }

    /// 顺序扫词表：root 变了或者满 6 个就断一组（对应 familyGroups）
    public static func familyGroups(_ list: [DeckWord]) -> [FamilyGroup] {
        var groups: [FamilyGroup] = []
        for w in list {
            if let last = groups.last, last.root == w.root, last.words.count < 6 {
                groups[groups.count - 1].words.append(w)
            } else {
                groups.append(FamilyGroup(root: w.root, words: [w]))
            }
        }
        return groups
    }

    public struct GroupCard: Sendable {
        public var word: DeckWord
        public var group: Int
        public var siblings: [DeckWord]
    }

    /// 按组取词（对应 orderedGroupSession）：8→1 组、12→2 组、18→3 组。
    /// 已掌握且没到期的词不出测试卡，但仍留在 siblings 里做对照。
    public static func groupSession(_ groups: [FamilyGroup], status: [String: CardStatus], n: Int, now: Date) -> [GroupCard] {
        let groupCount = max(1, Int(jsRound(Double(n) / 6)))
        func needsWork(_ w: DeckWord) -> Bool {
            guard let p = status[w.w] else { return true }
            return p.due <= now
        }
        var picked: [FamilyGroup] = []
        for g in groups where g.words.contains(where: needsWork) {
            picked.append(g)
            if picked.count >= groupCount { break }
        }
        var cards: [GroupCard] = []
        for (gi, g) in picked.enumerated() {
            for w in g.words where needsWork(w) {
                cards.append(GroupCard(word: w, group: gi, siblings: g.words))
            }
        }
        return cards
    }

    /// 每个词在自己词族里的位置（「-vinc- · 3 / 7」），对应 rootIndexFor
    public static func rootIndex(_ list: [DeckWord]) -> [String: (pos: Int, size: Int)] {
        var idx: [String: (pos: Int, size: Int)] = [:]
        guard list.contains(where: { $0.root != nil }) else { return idx }
        var start = 0
        for i in 0...list.count {
            if i == list.count || list[i].root != list[start].root {
                let size = i - start
                for j in start..<i { idx[list[j].w] = (pos: j - start + 1, size: size) }
                start = i
            }
        }
        return idx
    }
}

// MARK: - 学习统计（词库面板「新词 / 学习中 / 待复习 / 已掌握」）

public struct DeckStats: Equatable, Sendable {
    public var total = 0
    public var new = 0
    public var learning = 0
    public var due = 0
    public var mastered = 0
    public var masteredPercent: Int { total > 0 ? Int(jsRound(Double(mastered) / Double(total) * 100)) : 0 }

    public init() {}

    /// 答对 3 次算已掌握（和网页版 updateVpStats 一致）
    public static func compute(words: [String], status: [String: CardStatus], now: Date) -> DeckStats {
        var s = DeckStats()
        s.total = words.count
        for w in words {
            guard let p = status[w] else { s.new += 1; continue }
            if p.correct >= 3 { s.mastered += 1 }
            else if p.due <= now { s.due += 1 }
            else { s.learning += 1 }
        }
        return s
    }
}

// MARK: - 连续学习天数

public enum Streak {
    /// lastDay/今天都是 "yyyy-MM-dd"（本地时区）。返回新的连续天数。
    public static func next(lastDay: String?, count: Int, today: String, yesterday: String) -> Int {
        if lastDay == today { return max(count, 1) }
        return lastDay == yesterday ? count + 1 : 1
    }
}
