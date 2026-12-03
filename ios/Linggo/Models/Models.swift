import Foundation
import SwiftData
import LinggoCore

// 本地数据库（SwiftData）。替代网页版的 localStorage + IndexedDB：
// 生词、复习进度、阅读进度、书架、自备词书清单都在这里；书的正文和词书正文存沙盒文件（见 BookStore / DeckStore）。
// 只在本机，不再有登录/云同步，#6–#11 那批账号同步问题随之消失。

@Model
final class VocabEntry {
    @Attribute(.unique) var word: String
    var meaning: String
    var sentence: String
    var bookTitle: String?
    var addedAt: Date

    init(word: String, meaning: String, sentence: String, bookTitle: String?, addedAt: Date = .now) {
        self.word = word
        self.meaning = meaning
        self.sentence = sentence
        self.bookTitle = bookTitle
        self.addedAt = addedAt
    }
}

/// 一张复习卡：deck 是「book」（生词本）、「cet4」「cet6」「ogden」「song1」「user:<id>」，
/// 或「roots:song1」（词根卡，word 形如 "12:info" / "12:recall"）。
/// FSRS 记忆状态（稳定度/难度）完整存下来——网页版每次云同步都把它清零（#8），这里不会。
@Model
final class ReviewCard {
    @Attribute(.unique) var key: String
    var deck: String
    var word: String
    var due: Date
    var stability: Double
    var difficulty: Double
    var elapsedDays: Int
    var scheduledDays: Int
    var reps: Int
    var lapses: Int
    var learningSteps: Int
    var stateRaw: Int
    var lastReview: Date?
    var correct: Int
    var wrong: Int
    var lastRatingRaw: Int

    init(deck: String, word: String, card: FSRSCard) {
        key = ReviewCard.key(deck: deck, word: word)
        self.deck = deck
        self.word = word
        due = card.due
        stability = card.stability
        difficulty = card.difficulty
        elapsedDays = card.elapsedDays
        scheduledDays = card.scheduledDays
        reps = card.reps
        lapses = card.lapses
        learningSteps = card.learningSteps
        stateRaw = card.state.rawValue
        lastReview = card.lastReview
        correct = 0
        wrong = 0
        lastRatingRaw = 0
    }

    static func key(deck: String, word: String) -> String { deck + "|" + word }

    var fsrs: FSRSCard {
        get {
            FSRSCard(due: due, stability: stability, difficulty: difficulty, elapsedDays: elapsedDays,
                     scheduledDays: scheduledDays, reps: reps, lapses: lapses, learningSteps: learningSteps,
                     state: FSRSState(rawValue: stateRaw) ?? .new, lastReview: lastReview)
        }
        set {
            due = newValue.due
            stability = newValue.stability
            difficulty = newValue.difficulty
            elapsedDays = newValue.elapsedDays
            scheduledDays = newValue.scheduledDays
            reps = newValue.reps
            lapses = newValue.lapses
            learningSteps = newValue.learningSteps
            stateRaw = newValue.state.rawValue
            lastReview = newValue.lastReview
        }
    }

    var status: CardStatus { CardStatus(due: due, correct: correct) }
}

/// 每本书的阅读进度：只存「读到第几句」——阅读设置是全局的（#17），不跟着书走。
@Model
final class ReadingProgress {
    @Attribute(.unique) var bookURL: String
    var sentenceIndex: Int
    var sentenceCount: Int
    var updatedAt: Date
    var metaJSON: Data

    init(book: BookMeta, sentenceIndex: Int, sentenceCount: Int) {
        bookURL = book.url
        self.sentenceIndex = sentenceIndex
        self.sentenceCount = sentenceCount
        updatedAt = .now
        metaJSON = (try? JSONEncoder().encode(book)) ?? Data()
    }

    var book: BookMeta? { try? JSONDecoder().decode(BookMeta.self, from: metaJSON) }
    var percent: Int { sentenceCount > 0 ? Int(Double(sentenceIndex) / Double(sentenceCount) * 100) : 0 }
}

/// 我的书架（从目录 / Gutenberg 搜索 / 本地导入加进来的书）
@Model
final class ShelfBook {
    @Attribute(.unique) var url: String
    var metaJSON: Data
    var addedAt: Date

    init(book: BookMeta) {
        url = book.url
        metaJSON = (try? JSONEncoder().encode(book)) ?? Data()
        addedAt = .now
    }

    var book: BookMeta? { try? JSONDecoder().decode(BookMeta.self, from: metaJSON) }
}

/// 自备词书清单；词表正文存在 Application Support/UserDecks/<id>.json
@Model
final class UserDeck {
    @Attribute(.unique) var id: String
    var name: String
    var count: Int
    var addedAt: Date

    init(id: String, name: String, count: Int) {
        self.id = id
        self.name = name
        self.count = count
        addedAt = .now
    }
}
