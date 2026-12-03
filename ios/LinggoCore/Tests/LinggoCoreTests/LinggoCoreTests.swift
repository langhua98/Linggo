import XCTest
@testable import LinggoCore

private func resource(_ name: String) throws -> Data {
    let url = try XCTUnwrap(Bundle.module.url(forResource: name, withExtension: nil, subdirectory: "Resources"))
    return try Data(contentsOf: url)
}

private func appData(_ name: String) throws -> Data {
    // 测试直接读 App 打包用的那份数据，保证两边是同一份
    let here = URL(fileURLWithPath: #filePath)
    let url = here.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().appendingPathComponent("Linggo/Resources/Data/\(name)")
    return try Data(contentsOf: url)
}

final class FSRSTests: XCTestCase {
    struct Golden: Decodable {
        struct Card: Decodable {
            let due: Double; let stability: Double; let difficulty: Double
            let elapsed_days: Int; let scheduled_days: Int; let reps: Int; let lapses: Int
            let learning_steps: Int; let state: Int; let last_review: Double?
        }
        struct Step: Decodable { let now: Double; let rating: Int; let preview: [String: Double]; let card: Card }
        let steps: [Step]
    }

    /// 与网页版 ts-fsrs 逐步比对：到期时间精确到毫秒，稳定度/难度到 1e-6
    func testMatchesTsFsrs() throws {
        let cases = try JSONDecoder().decode([Golden].self, from: resource("fsrs-golden.json"))
        let f = FSRS()
        var checked = 0
        for (ci, c) in cases.enumerated() {
            guard let first = c.steps.first else { continue }
            var card = FSRSCard.empty(Date(timeIntervalSince1970: first.now / 1000))
            for (si, step) in c.steps.enumerated() {
                let now = Date(timeIntervalSince1970: step.now / 1000)
                let pv = f.preview(card, now: now)
                for (k, v) in step.preview {
                    let r = Rating(rawValue: Int(k)!)!
                    XCTAssertEqual(pv[r]!.due.timeIntervalSince1970 * 1000, v, accuracy: 1, "case \(ci) step \(si) preview \(k)")
                }
                card = f.next(card, now: now, rating: Rating(rawValue: step.rating)!)
                let g = step.card
                XCTAssertEqual(card.due.timeIntervalSince1970 * 1000, g.due, accuracy: 1, "case \(ci) step \(si) due")
                XCTAssertEqual(card.stability, g.stability, accuracy: 1e-6, "case \(ci) step \(si) S")
                XCTAssertEqual(card.difficulty, g.difficulty, accuracy: 1e-6, "case \(ci) step \(si) D")
                XCTAssertEqual(card.state.rawValue, g.state, "case \(ci) step \(si) state")
                XCTAssertEqual(card.reps, g.reps)
                XCTAssertEqual(card.lapses, g.lapses)
                XCTAssertEqual(card.learningSteps, g.learning_steps)
                XCTAssertEqual(card.scheduledDays, g.scheduled_days)
                XCTAssertEqual(card.elapsedDays, g.elapsed_days)
                checked += 1
            }
        }
        XCTAssertGreaterThan(checked, 400)
    }

    func testFormatInterval() {
        XCTAssertEqual(formatInterval(60), "1分钟")
        XCTAssertEqual(formatInterval(600), "10分钟")
        XCTAssertEqual(formatInterval(3 * 3600), "3小时")
        XCTAssertEqual(formatInterval(5 * 86400), "5天")
        XCTAssertEqual(formatInterval(90 * 86400), "3个月")
    }
}

final class TextTests: XCTestCase {
    struct Golden: Decodable {
        let syllables: [[Value]]
        let affixes: [[String]]
        let sentences: [[Value]]
        let roots: [[Value]]
    }
    enum Value: Decodable {
        case s(String), arr([String]), null
        init(from d: Decoder) throws {
            let c = try d.singleValueContainer()
            if c.decodeNil() { self = .null }
            else if let s = try? c.decode(String.self) { self = .s(s) }
            else { self = .arr(try c.decode([String].self)) }
        }
        var string: String { if case .s(let s) = self { return s }; return "" }
        var array: [String]? { if case .arr(let a) = self { return a }; return nil }
    }

    func testAgainstWebVersion() throws {
        let g = try JSONDecoder().decode(Golden.self, from: resource("text-golden.json"))
        let hy = try Hyphenator(json: appData("hyphenation-en-us.json"))
        for row in g.syllables {
            XCTAssertEqual(hy.syllables(row[0].string), row[1].array, row[0].string)
        }
        for row in g.affixes {
            let s = Affixes.split(row[0])
            XCTAssertEqual([s.pre, s.stem, s.suf], Array(row[1...3]), row[0])
        }
        for row in g.sentences {
            XCTAssertEqual(TextProcessing.splitSentences(row[0].string), row[1].array, row[0].string)
        }
        for row in g.roots {
            let r = RootSplit.split(row[0].string, chain: row[1].string)
            XCTAssertEqual(r.map { [$0.pre, $0.stem, $0.post] }, row[2].array, row[0].string)
        }
    }

    func testHeadingsAreStrict() {
        // #16：这些是正文，不是标题
        XCTAssertFalse(TextProcessing.isHeading("Letter from my mother arrived that morning."))
        XCTAssertFalse(TextProcessing.isHeading("Part of the reason was simple enough."))
        XCTAssertFalse(TextProcessing.isHeading("Story after story was told by the fire that night."))
        XCTAssertFalse(TextProcessing.isHeading("Introduction of the new rule was delayed again."))
        // 这些是标题
        for h in ["CHAPTER I.", "Chapter 12", "BOOK THE FIRST", "Part II", "PREFACE", "XIV.", "7.", "Letter 4", "STAVE ONE."] {
            XCTAssertTrue(TextProcessing.isHeading(h), h)
        }
    }

    func testDocumentKeepsShortHeadings() {
        let text = "CHAPTER I.\r\n\r\nIt was a dark and stormy night; the rain fell in torrents.\r\nExcept at occasional intervals.\r\n\r\nCHAPTER II.\r\n\r\nThe next day was fine."
        let doc = ReaderDocument(text: text)
        XCTAssertEqual(doc.chapters.map(\.title), ["CHAPTER I.", "CHAPTER II."])
        XCTAssertEqual(doc.paragraphs.count, 4)
        XCTAssertTrue(doc.paragraphs[0].isHeading)
        XCTAssertEqual(doc.sentences[1], "It was a dark and stormy night;")
        XCTAssertEqual(doc.paragraphOfSentence.count, doc.sentences.count)
        XCTAssertEqual(doc.chapterIndex(forSentence: doc.sentences.count - 1), 1)
    }

    func testGutenbergStrip() {
        let raw = "Project Gutenberg header\n*** START OF THE PROJECT GUTENBERG EBOOK X ***\nCHAPTER I.\n" + String(repeating: "Body text. ", count: 80) + "\n*** END OF THE PROJECT GUTENBERG EBOOK X ***\nlicense"
        let t = TextProcessing.stripGutenberg(raw, mark: "CHAPTER I.")
        XCTAssertTrue(t.hasPrefix("CHAPTER I."))
        XCTAssertFalse(t.contains("END OF"))
        let t2 = TextProcessing.stripGutenberg(raw, mark: "not present")
        XCTAssertTrue(t2.hasPrefix("CHAPTER I."))
    }

    func testHTML() {
        let html = "<html><head><title>x</title></head><body><nav>menu</nav><h2>Chapter 1</h2><p>It&rsquo;s &amp; done&#8212;ok.</p><p>Next<br/>line</p></body></html>"
        let t = TextProcessing.htmlToText(html)
        XCTAssertEqual(t, "Chapter 1\n\nIt’s & done—ok.\n\nNext\nline")
    }

    func testTokenizer() {
        let ws = Tokenizer.words(in: "\"Don't,\" said the well-known man.")
        XCTAssertEqual(ws.map(\.word), ["don't", "said", "the", "well", "known", "man"])
        XCTAssertEqual(ws[0].range.location, 1)
        XCTAssertEqual(Tokenizer.word(at: 2, in: "\"Don't,\" said")?.word, "don't")
    }
}

final class AlignTests: XCTestCase {
    func testAlign() {
        let lex = Lexicon()
        lex.add(["sweet": "甜的；可爱的", "girl": "女孩", "smile": "微笑", "little": "小的；一点"])
        let spans = Aligner.align(sentence: "The little girl smiled sweetly.", translation: "那个小女孩甜甜地微笑着。", lexicon: lex)
        let ns = "那个小女孩甜甜地微笑着。" as NSString
        let got = spans.map { ns.substring(with: $0.cn) }
        XCTAssertEqual(got, ["小", "女孩", "微笑", "甜"])
        XCTAssertEqual(Aligner.glossSenses("甜的；可爱的"), ["甜的", "甜", "可爱的", "可爱"])
    }
}

final class SessionTests: XCTestCase {
    func testBuildKeepsRoomForNewWords() {
        let due = Array(0..<50), neu = Array(100..<150)
        let s = SessionBuilder.build(due: due, new: neu, n: 12, shuffle: { $0 })
        XCTAssertEqual(s.count, 12)
        XCTAssertEqual(s.filter { $0 < 100 }.count, 9)   // ceil(12*0.7)
        XCTAssertEqual(SessionBuilder.build(due: [1], new: [2, 3], n: 0, shuffle: { $0 }), [1, 2, 3])
    }

    func testGroups() {
        var list: [DeckWord] = []
        for i in 0..<8 { list.append(DeckWord(w: "a\(i)", cn: "x", root: "-a-")) }
        for i in 0..<3 { list.append(DeckWord(w: "b\(i)", cn: "x", root: "-b-")) }
        let g = SessionBuilder.familyGroups(list)
        XCTAssertEqual(g.map(\.words.count), [6, 2, 3])
        let now = Date()
        let status = ["a0": CardStatus(due: now.addingTimeInterval(3600), correct: 1)]
        let cards = SessionBuilder.groupSession(g, status: status, n: 12, now: now)
        XCTAssertEqual(cards.count, 7)          // 两组共 8 词，a0 未到期不出卡
        XCTAssertEqual(cards[0].siblings.count, 6)
        let idx = SessionBuilder.rootIndex(list)
        XCTAssertEqual(idx["a7"]?.pos, 8)
        XCTAssertEqual(idx["b1"]?.size, 3)
    }

    func testStats() {
        let now = Date()
        let st: [String: CardStatus] = [
            "a": CardStatus(due: now.addingTimeInterval(-1), correct: 0),
            "b": CardStatus(due: now.addingTimeInterval(100), correct: 1),
            "c": CardStatus(due: now, correct: 3),
        ]
        let s = DeckStats.compute(words: ["a", "b", "c", "d"], status: st, now: now)
        XCTAssertEqual([s.new, s.learning, s.due, s.mastered], [1, 1, 1, 1])
    }

    func testDeckParser() throws {
        XCTAssertEqual(try DeckParser.parse("word,meaning\napple,苹果\n\"pear\",梨").map(\.w), ["apple", "pear"])
        XCTAssertEqual(try DeckParser.parse("apple\t/ˈæp/\t苹果").first?.ph, "/ˈæp/")
        XCTAssertEqual(try DeckParser.parse(#"[{"word":"a","meaning":"一"},{"w":"b"}]"#).count, 1)
        XCTAssertThrowsError(try DeckParser.parse("   "))
    }

    func testSearchScoring() {
        let b = BookMeta(title: "Pride and Prejudice", author: "Jane Austen", url: "u1", source: .gutenberg)
        let c = BookMeta(title: "Emma", author: "Jane Austen", url: "u2", source: .gutenberg)
        XCTAssertEqual(BookSearch.search([c, b], query: "pride").first?.title, "Pride and Prejudice")
        XCTAssertEqual(BookSearch.search([c, b], query: "austen").count, 2)
        XCTAssertEqual(BookSearch.score(c, query: "emma"), 1000)
        XCTAssertEqual(BookMeta.gutenbergID(from: "https://www.gutenberg.org/files/1342/1342-0.txt"), 1342)
    }

    func testBundledData() throws {
        XCTAssertEqual(try CatalogLoader.builtin(appData("books.json")).count, 87)
        XCTAssertEqual(try CatalogLoader.catalog(appData("catalog.json")).count, 103)
        XCTAssertEqual(try CatalogLoader.standardEbooks(appData("se_books.json")).count, 94)
        let song = try JSONDecoder().decode([DeckWord].self, from: appData("song1.json"))
        XCTAssertEqual(song.count, 7424)
        let roots = try JSONDecoder().decode([RootMeta].self, from: appData("roots.json"))
        XCTAssertFalse(roots.isEmpty)
    }

    func testGutenbergMirrors() {
        XCTAssertEqual(GutenbergMirrors.directory(521), "5/2/521")
        XCTAssertEqual(GutenbergMirrors.directory(9), "0/9")
        XCTAssertEqual(GutenbergMirrors.directory(12), "1/12")
        let c = GutenbergMirrors.candidates(for: "https://www.gutenberg.org/files/521/521-0.txt", id: nil)
        XCTAssertEqual(c.first, "https://gutenberg.pglaf.org/5/2/521/521-0.txt")
        XCTAssertTrue(c.contains("https://mirrors.xmission.com/gutenberg/5/2/521/521.txt"))
        XCTAssertEqual(GutenbergMirrors.candidates(for: "https://www.gutenberg.org/ebooks/1342.txt.utf-8", id: nil).first,
                       "https://gutenberg.pglaf.org/1/3/4/1342/1342-0.txt")
        XCTAssertTrue(GutenbergMirrors.candidates(for: "local://x", id: nil).isEmpty)
    }
}
