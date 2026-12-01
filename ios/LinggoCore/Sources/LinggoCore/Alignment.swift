import Foundation

// 词典法词对齐：朗读到某个英文词时，在中文译文里高亮它对应的那几个字。
// 对应网页版 _buildLex / _lexGet / _glossSenses / _buildAlign。
// （网页版另有 112 MB 的浏览器内神经对齐模型，App 里不搬：体积太大，词典法已覆盖默认场景。）

public final class Lexicon: @unchecked Sendable {
    private var map: [String: String] = [:]

    public init() {}

    /// 先加入的优先（CET4 → CET6 → Ogden → ECDICT → 内置高频词）
    public func add(_ words: [DeckWord]) {
        for e in words where map[e.w] == nil { map[e.w] = e.cn }
    }

    public func add(_ dict: [String: String]) {
        for (k, v) in dict where map[k] == nil { map[k] = v }
    }

    public var count: Int { map.count }

    public func exact(_ w: String) -> String? { map[w] }

    /// 英文词 → 中文义项原文（含简单词形还原）
    public func lookup(_ w: String) -> String? {
        if let v = map[w] { return v }
        for c in Inflection.lexiconCandidates(w) { if let v = map[c] { return v } }
        return nil
    }

    /// 高频基础实词补充表——CET/Ogden 多未收录，但阅读文本里最常见
    public static let base: [String: String] = [
        "live": "住；生活；活着", "life": "生活；生命", "home": "家；家庭", "house": "房子；屋",
        "course": "课程；过程", "know": "知道；认识", "begin": "开始", "beginning": "开始；开端",
        "end": "结束；末端", "start": "开始", "come": "来", "go": "去；走", "see": "看；看见",
        "look": "看；瞧", "watch": "看；观察", "think": "想；认为", "say": "说",
        "tell": "告诉；讲", "talk": "说话；谈", "speak": "说；讲", "ask": "问；要求", "answer": "回答",
        "find": "找到；发现", "give": "给", "take": "拿；取", "get": "得到", "make": "做；制造",
        "want": "想要", "need": "需要", "feel": "感觉；觉得", "become": "变成；成为", "leave": "离开",
        "grow": "生长；成长", "keep": "保持；保留", "let": "让；允许", "turn": "转；变", "call": "叫；打电话",
        "work": "工作", "play": "玩；演奏", "run": "跑；运行", "walk": "走；步行", "move": "移动",
        "hear": "听见", "read": "读", "write": "写", "open": "打开", "close": "关闭", "stand": "站；立",
        "sit": "坐", "lie": "躺；说谎", "sleep": "睡", "eat": "吃", "drink": "喝", "love": "爱", "like": "喜欢",
        "hate": "恨；讨厌", "hope": "希望", "wish": "希望；愿", "remember": "记得", "forget": "忘记",
        "day": "天；白天", "night": "夜晚", "morning": "早晨", "time": "时间", "year": "年", "hour": "小时",
        "man": "男人；人", "woman": "女人", "child": "孩子", "boy": "男孩", "girl": "女孩", "friend": "朋友",
        "mother": "母亲；妈妈", "father": "父亲；爸爸", "hand": "手", "eye": "眼睛", "face": "脸；面孔",
        "head": "头", "heart": "心", "way": "路；方法", "thing": "事物；东西", "world": "世界",
        "room": "房间", "door": "门", "window": "窗", "water": "水", "fire": "火", "light": "光；灯",
        "word": "词；话", "name": "名字", "story": "故事", "book": "书", "voice": "声音", "sound": "声音",
        "lovely": "可爱的；美好的", "sweet": "甜的；可爱的", "good": "好的", "great": "伟大的；很好的",
        "little": "小的；一点", "old": "老的；旧的", "young": "年轻的", "long": "长的", "short": "短的",
        "high": "高的", "low": "低的", "small": "小的", "large": "大的", "big": "大的", "happy": "快乐的",
        "sad": "悲伤的", "kind": "善良的；种类", "dark": "黑暗的", "bright": "明亮的", "quiet": "安静的",
        "beautiful": "美丽的", "pretty": "漂亮的", "strange": "奇怪的", "true": "真的", "real": "真实的",
        "chief": "主要的；首领", "whole": "整个的", "full": "满的", "mind": "头脑；介意", "romantic": "浪漫的",
    ]
}

public struct AlignSpan: Equatable, Sendable {
    /// 英文词在句子里的 UTF-16 起点
    public var en: Int
    /// 中文译文里的 UTF-16 区间
    public var cn: NSRange
}

public enum Aligner {
    /// 功能词/代词不参与对齐——高亮它们只会添乱
    static let stop: Set<String> = Set(("a an the of to and or but nor in on at with for as by from into onto " +
        "is am are was were be been being do does did have has had will would shall should can could " +
        "may might must that this these those it its he she they we you i me him her them us his their " +
        "my your our not no so if then than too very there here what which who whom whose when where " +
        "why how all any some each every out up down over under off again about above below").split(separator: " ").map(String.init))

    /// "甜的；可爱的" → ["甜的","甜","可爱的","可爱"]：主词义在前，去括号注释和「的地得了着」尾
    public static func glossSenses(_ cn: String) -> [String] {
        var out: [String] = []
        var seen = Set<String>()
        func push(_ s: String) { if !s.isEmpty && seen.insert(s).inserted { out.append(s) } }
        let senses = cn.components(separatedBy: CharacterSet(charactersIn: "；;"))
        for sense in senses {
            let sense = sense.trimmingCharacters(in: .whitespaces)
            if sense.isEmpty { continue }
            for piece in sense.components(separatedBy: CharacterSet(charactersIn: "，,、/")) {
                var q = piece.trimmingCharacters(in: .whitespaces)
                q = q.replacingOccurrences(of: #"[（(][^)）]*[)）]"#, with: "", options: .regularExpression)
                    .trimmingCharacters(in: .whitespaces)
                // ECDICT 的词性前缀「n. 」「vt. 」也去掉
                q = q.replacingOccurrences(of: #"^[a-z]+\.\s*"#, with: "", options: .regularExpression)
                if q.isEmpty { continue }
                push(q)
                if let last = q.last, "的地得了着".contains(last) {
                    push(String(q.dropLast()))
                }
            }
        }
        return out
    }

    /// 整句预对齐：英文词 → 中文区间，带「已占用」约束防抢词，并尽量保持从左到右单调。
    public static func align(sentence: String, translation: String, lexicon: Lexicon) -> [AlignSpan] {
        let t = translation as NSString
        var claimed: [NSRange] = []
        func overlaps(_ r: NSRange) -> Bool { claimed.contains { NSIntersectionRange($0, r).length > 0 } }
        func find(_ g: String, from: Int) -> NSRange? {
            var loc = from
            while loc <= t.length {
                let r = t.range(of: g, options: [], range: NSRange(location: loc, length: t.length - loc))
                if r.location == NSNotFound { return nil }
                if !overlaps(r) { return r }
                loc = r.location + 1
            }
            return nil
        }
        var res: [AlignSpan] = []
        var lastEnd = 0
        for tok in Tokenizer.words(in: sentence) {
            if stop.contains(tok.word) { continue }
            guard let gl = lexicon.lookup(tok.word) else { continue }
            var chosen: NSRange?
            for g in glossSenses(gl) {
                if let r = find(g, from: lastEnd) ?? find(g, from: 0) { chosen = r; break }
            }
            if let c = chosen {
                claimed.append(c)
                lastEnd = c.location + c.length
                res.append(AlignSpan(en: tok.range.location, cn: c))
            }
        }
        return res.sorted { $0.en < $1.en }
    }
}
