import Foundation

// 书籍正文 → 段落 / 句子 / 章节。对应网页版 buildReader + splitSents + isHeading，
// 但一次性在后台算好，阅读器只负责显示（修 #12：不再有边渲染边换书的串段落问题）。

public struct ReaderParagraph: Equatable, Sendable {
    public var isHeading: Bool
    /// 这一段包含的句子下标（在 ReaderDocument.sentences 里连续）
    public var sentences: Range<Int>
}

public struct ReaderChapter: Equatable, Sendable {
    public var title: String
    public var sentenceIndex: Int
    public var paragraphIndex: Int
}

public struct ReaderDocument: Sendable {
    public var sentences: [String]
    public var paragraphs: [ReaderParagraph]
    public var chapters: [ReaderChapter]
    /// 每句属于哪一段（sentences.count 长）
    public var paragraphOfSentence: [Int]

    public init(text: String) {
        var sentences: [String] = []
        var paragraphs: [ReaderParagraph] = []
        var chapters: [ReaderChapter] = []
        var owner: [Int] = []
        for para in TextProcessing.paragraphs(text) {
            let pi = paragraphs.count
            let start = sentences.count
            if TextProcessing.isHeading(para) {
                sentences.append(para)
                owner.append(pi)
                chapters.append(ReaderChapter(title: para, sentenceIndex: start, paragraphIndex: pi))
                paragraphs.append(ReaderParagraph(isHeading: true, sentences: start..<start + 1))
                continue
            }
            let ss = TextProcessing.splitSentences(para)
            if ss.isEmpty { continue }
            sentences.append(contentsOf: ss)
            owner.append(contentsOf: Array(repeating: pi, count: ss.count))
            paragraphs.append(ReaderParagraph(isHeading: false, sentences: start..<sentences.count))
        }
        self.sentences = sentences
        self.paragraphs = paragraphs
        self.chapters = chapters
        self.paragraphOfSentence = owner
    }

    /// 当前句所在的章节下标
    public func chapterIndex(forSentence i: Int) -> Int? {
        var found: Int?
        for (ci, c) in chapters.enumerated() {
            if c.sentenceIndex <= i { found = ci } else { break }
        }
        return found
    }
}

public enum TextProcessing {
    // MARK: 段落

    /// 空行分段，段内换行并成空格。网页版用 length > 10 过滤碎片，
    /// 顺手把 "CHAPTER I." 这种正好 10 个字符的标题也滤掉了——标题单独放行。
    public static func paragraphs(_ raw: String) -> [String] {
        let text = raw.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        var out: [String] = []
        var current: [Substring] = []
        func flush() {
            guard !current.isEmpty else { return }
            let joined = current.joined(separator: " ")
            let p = collapseWhitespace(joined)
            if p.count > 10 || (!p.isEmpty && isHeading(p)) { out.append(p) }
            current.removeAll()
        }
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.allSatisfy({ $0 == " " || $0 == "\t" || $0 == "\u{00A0}" }) {
                flush()
            } else {
                current.append(line)
            }
        }
        flush()
        return out
    }

    static func collapseWhitespace(_ s: String) -> String {
        var out = ""
        out.reserveCapacity(s.count)
        var lastSpace = true
        for ch in s {
            if ch.isWhitespace {
                if !lastSpace { out.append(" "); lastSpace = true }
            } else {
                out.append(ch); lastSpace = false
            }
        }
        if out.hasSuffix(" ") { out.removeLast() }
        return out
    }

    // MARK: 章节标题（修 #16）

    private static let headingKeyword = try! NSRegularExpression(
        pattern: #"^(chapter|book|part|volume|act|scene|section|canto|stave|letter|story|tale|adventure)\s+([0-9]+|[ivxlcdm]+|the\s+[a-z]+|one|two|three|four|five|six|seven|eight|nine|ten|eleven|twelve|first|second|third|fourth|fifth|sixth|seventh|eighth|ninth|tenth|last)\b"#,
        options: [.caseInsensitive])
    private static let headingStandalone = try! NSRegularExpression(
        pattern: #"^(prologue|epilogue|preface|introduction|appendix|interlude|afterword|foreword|conclusion|contents|postscript)\b"#,
        options: [.caseInsensitive])
    private static let romanOnly = try! NSRegularExpression(pattern: #"^[IVXLCDM]+\.?$"#, options: [.caseInsensitive])
    private static let arabicOnly = try! NSRegularExpression(pattern: #"^\d{1,3}\.?$"#)

    /// 只看「整段」：网页版对任意句首都判，"Letter from my mother arrived…" 这种正文会被当成标题。
    /// 现在要求：整段很短，且关键词后面跟编号（Chapter IV / Part 2 / Book the First），
    /// 或者是 Preface 这类独立标题词、或者整段只是一个罗马/阿拉伯数字。
    public static func isHeading(_ paragraph: String) -> Bool {
        let t = paragraph.trimmingCharacters(in: .whitespaces)
        if t.isEmpty || t.count > 90 { return false }
        let r = NSRange(t.startIndex..., in: t)
        if romanOnly.firstMatch(in: t, range: r) != nil && t.count <= 10 { return true }
        if arabicOnly.firstMatch(in: t, range: r) != nil { return true }
        let wordCount = t.split(separator: " ").count
        if headingKeyword.firstMatch(in: t, range: r) != nil && wordCount <= 12 { return true }
        // "Introduction of the new rule was delayed." 这种独立成段的整句不算标题
        if headingStandalone.firstMatch(in: t, range: r) != nil && wordCount <= 5 { return true }
        return false
    }

    // MARK: 分句（对应 splitSents）

    private static let abbr = try! NSRegularExpression(
        pattern: #"\b(Mr|Mrs|Ms|Miss|Dr|Prof|Rev|Sr|Jr|Gen|Sgt|Col|Capt|Lt|Maj|Adm|Gov|Sen|Rep|Messrs|Esq|St|Co|Corp|Inc|Dept|Univ|Ave|Blvd|Fig|Figs|Vol|Vols|Ch|Sec|No|Nos|pp|vs|Vs|etc|ie|eg|viz|cf|ca|Jan|Feb|Mar|Apr|Jun|Jul|Aug|Sep|Oct|Nov|Dec|Sun|Mon|Tue|Tues|Wed|Thu|Thur|Thurs|Fri|Sat)\.(?=\s)"#)
    private static let sentenceRe = try! NSRegularExpression(
        pattern: #"[^.!?;]+[.!?;]+['"\u201d\u2019]?\s*|[^.!?;]+$"#)

    public static func splitSentences(_ text: String) -> [String] {
        let ns = text as NSString
        // 缩写的句点先换成 \u{1}，避免被当成句末
        let safe = abbr.stringByReplacingMatches(in: text, range: NSRange(location: 0, length: ns.length),
                                                 withTemplate: "$1\u{1}")
        let sns = safe as NSString
        var raw: [String] = []
        for m in sentenceRe.matches(in: safe, range: NSRange(location: 0, length: sns.length)) {
            raw.append(sns.substring(with: m.range))
        }
        if raw.isEmpty { raw = [safe] }

        let maxLen = 160
        var result: [String] = []
        for chunk in raw {
            let s = chunk.trimmingCharacters(in: .whitespaces)
            if s.isEmpty { continue }
            if s.count <= maxLen { result.append(s); continue }
            // 太长：在最靠近中间的逗号处切一刀
            let chars = Array(s)
            let mid = chars.count / 2
            var best = -1, bestDist = Int.max
            for (i, c) in chars.enumerated() where c == "," {
                let d = abs(i - mid)
                if d < bestDist { bestDist = d; best = i }
            }
            if best > 20 && best < chars.count - 20 {
                result.append(String(chars[0...best]).trimmingCharacters(in: .whitespaces))
                result.append(String(chars[(best + 1)...]).trimmingCharacters(in: .whitespaces))
            } else {
                result.append(s)
            }
        }
        return result
            .map { $0.replacingOccurrences(of: "\u{1}", with: ".") }
            .filter { $0.count > 2 }
    }

    // MARK: 书源清洗

    /// Gutenberg 纯文本：从 mark 处开始（找不到 mark 就跳过 *** START 那一行），截到 *** END。
    public static func stripGutenberg(_ text: String, mark: String?) -> String {
        var t = text
        if let mark, !mark.isEmpty, let r = t.range(of: mark), t.distance(from: t.startIndex, to: r.lowerBound) > 0 {
            t = String(t[r.lowerBound...])
        } else if let r = t.range(of: "*** START OF") ?? t.range(of: "***START OF") {
            if let nl = t[r.upperBound...].firstIndex(of: "\n") { t = String(t[t.index(after: nl)...]) }
        }
        for m in ["*** END OF", "***END OF", "End of Project Gutenberg", "End of the Project Gutenberg"] {
            if let r = t.range(of: m), t.distance(from: t.startIndex, to: r.lowerBound) > 500 {
                t = String(t[..<r.lowerBound])
                break
            }
        }
        return t
    }

    /// Standard Ebooks 单页 HTML → 纯文本（不用 NSAttributedString(html:)：那个必须在主线程、大书很慢）。
    public static func htmlToText(_ html: String) -> String {
        var s = html
        for tag in ["script", "style", "nav", "header", "footer", "head"] {
            if let re = try? NSRegularExpression(pattern: "<\(tag)\\b[^>]*>[\\s\\S]*?</\(tag)>", options: [.caseInsensitive]) {
                s = re.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: " ")
            }
        }
        // 块级元素收尾 → 空行（分段），<br> → 换行
        let block = try! NSRegularExpression(pattern: #"</(p|div|h[1-6]|li|blockquote|section|article|tr|table|hgroup|figure)>"#, options: [.caseInsensitive])
        s = block.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: "\n\n")
        let br = try! NSRegularExpression(pattern: #"<br\s*/?>"#, options: [.caseInsensitive])
        s = br.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: "\n")
        let tags = try! NSRegularExpression(pattern: #"<[^>]+>"#)
        s = tags.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: "")
        s = decodeEntities(s)
        s = s.replacingOccurrences(of: "\t", with: " ")
        let multiNL = try! NSRegularExpression(pattern: #"\n[  ]*\n(\s*\n)+"#)
        s = multiNL.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: "\n\n")
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static let namedEntities: [String: String] = [
        "amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": " ",
        "mdash": "—", "ndash": "–", "hellip": "…", "lsquo": "‘", "rsquo": "’",
        "ldquo": "“", "rdquo": "”", "shy": "", "eacute": "é", "egrave": "è",
        "aacute": "á", "agrave": "à", "ccedil": "ç", "uuml": "ü", "ouml": "ö", "auml": "ä",
        "iuml": "ï", "ecirc": "ê", "acirc": "â", "ocirc": "ô", "aelig": "æ", "oelig": "œ",
        "pound": "£", "copy": "©", "deg": "°", "middot": "·", "times": "×",
    ]

    public static func decodeEntities(_ s: String) -> String {
        guard s.contains("&") else { return s }
        let re = try! NSRegularExpression(pattern: #"&(#x[0-9a-fA-F]+|#[0-9]+|[a-zA-Z]+);"#)
        let ns = s as NSString
        var out = ""
        var last = 0
        for m in re.matches(in: s, range: NSRange(location: 0, length: ns.length)) {
            out += ns.substring(with: NSRange(location: last, length: m.range.location - last))
            let body = ns.substring(with: m.range(at: 1))
            var rep: String?
            if body.hasPrefix("#x") || body.hasPrefix("#X") {
                if let v = UInt32(body.dropFirst(2), radix: 16), let u = Unicode.Scalar(v) { rep = String(Character(u)) }
            } else if body.hasPrefix("#") {
                if let v = UInt32(body.dropFirst()), let u = Unicode.Scalar(v) { rep = String(Character(u)) }
            } else {
                rep = namedEntities[body.lowercased()]
            }
            out += rep ?? ns.substring(with: m.range)
            last = m.range.location + m.range.length
        }
        out += ns.substring(from: last)
        return out
    }
}

// MARK: - 单词切分

public struct WordToken: Equatable, Sendable {
    /// 小写、去掉首尾撇号
    public var word: String
    /// 在句子里的 UTF-16 区间（NSString / NSAttributedString 用）
    public var range: NSRange
}

public enum Tokenizer {
    private static let wordRe = try! NSRegularExpression(pattern: #"[A-Za-z]+(?:['’][A-Za-z]+)*"#)

    /// 句子里所有英文词。连字符词（well-known）拆成两个都能点。
    public static func words(in sentence: String) -> [WordToken] {
        let ns = sentence as NSString
        return wordRe.matches(in: sentence, range: NSRange(location: 0, length: ns.length)).map { m in
            WordToken(word: normalize(ns.substring(with: m.range)), range: m.range)
        }
    }

    public static func normalize(_ w: String) -> String {
        w.lowercased().replacingOccurrences(of: "’", with: "'").trimmingCharacters(in: CharacterSet(charactersIn: "'"))
    }

    /// 句内 UTF-16 偏移 offset 落在哪个词上
    public static func word(at offset: Int, in sentence: String) -> WordToken? {
        words(in: sentence).first { NSLocationInRange(offset, $0.range) }
    }
}
