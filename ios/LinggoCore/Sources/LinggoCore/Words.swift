import Foundation

// MARK: - 音节切分（移植 Hypher.js + TeX en-US 模式表，Liang 算法）

public final class Hyphenator: @unchecked Sendable {
    final class Node {
        var children: [UInt16: Node] = [:]
        var points: [Int]?
    }
    let root = Node()
    let leftMin: Int
    let rightMin: Int
    var exceptions: [String: [String]] = [:]

    /// json: {"leftmin":2,"rightmin":3,"patterns":{"3":"x1qei2e1j…",…},"exceptions":"as-so-ciate, …"}
    public init(json data: Data) throws {
        struct Raw: Decodable {
            let leftmin: Int
            let rightmin: Int
            let patterns: [String: String]
            let exceptions: String?
        }
        let raw = try JSONDecoder().decode(Raw.self, from: data)
        leftMin = raw.leftmin
        rightMin = raw.rightmin
        for (sizeStr, blob) in raw.patterns {
            guard let size = Int(sizeStr), size > 0 else { continue }
            let chars = Array(blob)
            var i = 0
            while i < chars.count {
                let pat = String(chars[i..<min(i + size, chars.count)])
                insert(pattern: pat)
                i += size
            }
        }
        if let exc = raw.exceptions, !exc.isEmpty {
            for e in exc.components(separatedBy: ",") {
                let t = e.trimmingCharacters(in: .whitespaces)
                if t.isEmpty { continue }
                let parts = t.components(separatedBy: CharacterSet(charactersIn: "\u{2027}-"))
                exceptions[parts.joined().lowercased()] = parts
            }
        }
    }

    private func insert(pattern: String) {
        // "x1q" → 字母 "xq"、分值 [0,1,0]
        var letters: [UInt16] = []
        var points: [Int] = [0]
        for ch in pattern {
            if let d = ch.wholeNumberValue, ch.isASCII {
                points[points.count - 1] = d
            } else {
                letters.append(ch.utf16.first ?? 0)
                points.append(0)
            }
        }
        var node = root
        for l in letters {
            if let n = node.children[l] { node = n } else {
                let n = Node(); node.children[l] = n; node = n
            }
        }
        node.points = points
    }

    /// 返回音节数组；切不开（太短或单音节）返回 nil，调用方直接隐藏这一行。
    public func syllables(_ word: String) -> [String]? {
        let w = word.trimmingCharacters(in: .whitespaces)
        guard w.count >= 3 else { return nil }
        let parts = hyphenate(w.lowercased())
        return parts.count > 1 ? parts : nil
    }

    func hyphenate(_ word: String) -> [String] {
        if let e = exceptions[word] { return e }
        let original = Array("_" + word + "_")
        let codes = original.map { $0.lowercased().utf16.first ?? 0 }
        let n = original.count
        var points = Array(repeating: 0, count: n + 1)
        for i in 0..<n {
            var node = root
            var j = i
            while j < n, let next = node.children[codes[j]] {
                node = next
                if let p = node.points {
                    for k in 0..<p.count where i + k < points.count {
                        points[i + k] = max(points[i + k], p[k])
                    }
                }
                j += 1
            }
        }
        var result = [""]
        for i in 1..<(n - 1) {
            if i > leftMin && i < (n - rightMin) && points[i] % 2 == 1 {
                result.append(String(original[i]))
            } else {
                result[result.count - 1].append(original[i])
            }
        }
        return result
    }
}

// MARK: - 词缀拆分（单词卡标题里把前后缀标浅色，对应 _splitAffixes）

public enum Affixes {
    static let prefixes = ["counter", "inter", "trans", "under", "super", "anti", "auto", "over", "semi", "mis", "non",
                           "pre", "pro", "sub", "dis", "out", "un", "re", "in", "im", "il", "ir", "de", "en", "em", "ex", "co"]
    // 网页版这张表里 ization / ition 各重复了一次（#20），这里去重
    static let suffixes = ["ationally", "ability", "ibility", "ization", "fulness", "ousness", "iveness", "ational",
                           "ations", "ically", "ation", "ition", "ities", "ments", "ously", "able", "ible", "ance",
                           "ence", "ment", "ness", "less", "ful", "ish", "ive", "ize", "ise", "ity", "ous", "ial",
                           "ian", "ary", "ery", "ory", "ing", "ers", "est", "ed", "er", "ly", "al", "ic", "es", "s"]
    static let notAffixed: Set<String> = [
        "under", "understand", "understood", "uncle", "income", "index", "indeed", "into",
        "region", "result", "research", "reason", "ready", "real", "really", "realize",
        "record", "red", "rest", "return", "remain", "repeat", "report", "remember",
        "expect", "explain", "example", "exist", "extra", "company", "complete", "common",
        "consider", "continue", "country", "course", "contain", "import", "important",
        "interest", "internal", "prepare", "present", "pretty", "prevent", "price",
        "promise", "protect", "proud", "provide", "problem", "process", "produce",
        "discover", "distance", "district", "disease", "submit", "subject", "outside",
        "over", "overcome", "proper", "probably", "deep", "decide", "desire", "depend",
        "develop", "degree", "delight", "deliver", "demand", "enough", "enter",
        "entire", "english", "extreme", "coast", "colour", "color", "count", "cover", "corner",
    ]

    static func plausibleStem<S: StringProtocol>(_ s: S) -> Bool {
        s.count >= 4 && s.lowercased().contains(where: { "aeiouy".contains($0) })
    }

    public static func split(_ word: String) -> (pre: String, stem: String, suf: String) {
        let lower = word.lowercased()
        if notAffixed.contains(lower) || word.count < 5 { return ("", word, "") }
        let chars = Array(word)
        var start = 0, end = chars.count
        var pre = "", suf = ""
        // 先剥后缀：先剥前缀会把 reading 拆成 re+ading，ing 就再也匹配不上
        for s in suffixes where lower.hasSuffix(s) {
            let stem = chars[0..<(chars.count - s.count)]
            if plausibleStem(String(stem)) {
                suf = String(chars[(chars.count - s.count)...]); end = chars.count - s.count
                break
            }
        }
        for p in prefixes where lower.hasPrefix(p) && p.count < end {
            let rest = Array(chars[p.count..<end])
            if !plausibleStem(String(rest)) { continue }
            // 前缀后面紧跟双写辅音，说明这些字母属于词根（commanded = command+ed，不是 co+mmand+ed）
            if rest.count >= 2, rest[0].lowercased() == rest[1].lowercased(),
               "bcdfghjklmnpqrstvwxz".contains(rest[0].lowercased()) { continue }
            pre = String(chars[0..<p.count]); start = p.count
            break
        }
        let stem = String(chars[start..<end])
        if stem.isEmpty { return ("", word, "") }
        return (pre, stem, suf)
    }
}

// MARK: - 词根切分（词根卡 / 组前对照表高亮，对应 splitRoot / _rootVariants / _normChain）

public enum RootSplit {
    private static var cache: [String: [String]] = [:]
    private static let lock = NSLock()

    /// "-vinc- = -vict-"、"-cap(t)-"、"-doc-，-doct-" → 所有真实拼写，长的在前
    public static func variants(_ chain: String) -> [String] {
        lock.lock(); defer { lock.unlock() }
        if let c = cache[chain] { return c }
        var set = Set<String>()
        let isAlpha: (String) -> Bool = { !$0.isEmpty && $0.allSatisfy { $0.isASCII && $0.isLetter } }
        for rawSeg in chain.components(separatedBy: CharacterSet(charactersIn: "=，,")) {
            var seg = rawSeg.trimmingCharacters(in: .whitespaces)
            while seg.hasPrefix("-") { seg.removeFirst() }
            while seg.hasSuffix("-") { seg.removeLast() }
            if seg.isEmpty { continue }
            if seg.contains("(") {
                let noParen = seg.replacingOccurrences(of: "(", with: "").replacingOccurrences(of: ")", with: "")
                let noBrace = seg.replacingOccurrences(of: #"\([^)]*\)"#, with: "", options: .regularExpression)
                for v in [noParen, noBrace] where isAlpha(v) { set.insert(v) }
            } else if isAlpha(seg) {
                set.insert(seg)
            }
        }
        let arr = set.sorted { $0.count != $1.count ? $0.count > $1.count : $0 < $1 }
        cache[chain] = arr
        return arr
    }

    public struct Parts: Equatable { public let pre: String; public let stem: String; public let post: String }

    public static func split(_ word: String, chain: String?) -> Parts? {
        guard let chain, !chain.isEmpty, !word.isEmpty else { return nil }
        let lower = word.lowercased()
        for v in variants(chain) {
            if let r = lower.range(of: v.lowercased()) {
                let a = lower.distance(from: lower.startIndex, to: r.lowerBound)
                let chars = Array(word)
                guard a + v.count <= chars.count else { continue }
                return Parts(pre: String(chars[0..<a]), stem: String(chars[a..<(a + v.count)]),
                             post: String(chars[(a + v.count)...]))
            }
        }
        return nil
    }

    /// 两份数据对同一词根收录的变体数可能不同，只拿第一个变体当匹配键
    public static func normalizeChain(_ s: String?) -> String {
        let first = (s ?? "").components(separatedBy: CharacterSet(charactersIn: "=，,")).first ?? ""
        return first
            .replacingOccurrences(of: #"\s+"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: "-", with: "")
            .replacingOccurrences(of: #"\([^)]*\)"#, with: "", options: .regularExpression)
            .lowercased()
    }
}

// MARK: - 词形还原（查词典 / 词对齐时的候选基本形）

public enum Inflection {
    /// 对应 _baseForms：查不到 studies 时依次试 study / studie / …
    public static func baseForms(_ w: String) -> [String] {
        var out: [String] = []
        func add(_ s: String) { if s.count >= 3 && s != w && !out.contains(s) { out.append(s) } }
        func drop(_ n: Int) -> String { String(w.dropLast(n)) }
        if w.hasSuffix("ies") { add(drop(3) + "y") }
        if ["ses", "xes", "zes", "ches", "shes"].contains(where: { w.hasSuffix($0) }) { add(drop(2)) }
        if w.hasSuffix("s") && !w.hasSuffix("ss") { add(drop(1)) }
        if w.hasSuffix("ied") { add(drop(3) + "y") }
        if w.hasSuffix("ed") { add(drop(2)); add(drop(1)) }
        if w.hasSuffix("ing") { add(drop(3)); add(drop(3) + "e") }
        if w.hasSuffix("er") { add(drop(2)) }
        if w.hasSuffix("est") { add(drop(3)) }
        return out
    }

    /// 对应 _lexGet 里的候选（顺序与网页版一致）
    public static func lexiconCandidates(_ w: String) -> [String] {
        var c: [String] = []
        func drop(_ n: Int) -> String { String(w.dropLast(n)) }
        if w.hasSuffix("ies") { c.append(drop(3) + "y") }
        if w.hasSuffix("es") { c.append(drop(2)) }
        if w.hasSuffix("s") { c.append(drop(1)) }
        if w.hasSuffix("ed") { c.append(drop(2)); c.append(drop(2) + "e") }
        if w.hasSuffix("ing") { c.append(drop(3)); c.append(drop(3) + "e") }
        if w.hasSuffix("d") { c.append(drop(1)) }
        if w.hasSuffix("er") { c.append(drop(2)) }
        if w.hasSuffix("ly") { c.append(drop(2)) }
        return c
    }
}
