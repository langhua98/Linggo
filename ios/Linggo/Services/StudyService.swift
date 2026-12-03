import Foundation
import SwiftData
import UserNotifications
import LinggoCore

/// 生词本 + 复习卡的读写，以及按 FSRS 到期时间排本地通知。
@MainActor
enum StudyService {
    static let fsrs = FSRS()

    // MARK: 生词本

    static func vocabWords(_ ctx: ModelContext) -> Set<String> {
        let all = (try? ctx.fetch(FetchDescriptor<VocabEntry>())) ?? []
        return Set(all.map(\.word))
    }

    static func isSaved(_ word: String, _ ctx: ModelContext) -> Bool {
        var d = FetchDescriptor<VocabEntry>(predicate: #Predicate { $0.word == word })
        d.fetchLimit = 1
        return ((try? ctx.fetchCount(d)) ?? 0) > 0
    }

    static func addVocab(_ word: String, meaning: String, sentence: String, book: String?, _ ctx: ModelContext) {
        guard word.count >= 2, !isSaved(word, ctx) else { return }
        ctx.insert(VocabEntry(word: word, meaning: meaning, sentence: sentence, bookTitle: book))
        try? ctx.save()
    }

    static func removeVocab(_ word: String, _ ctx: ModelContext) {
        let d = FetchDescriptor<VocabEntry>(predicate: #Predicate { $0.word == word })
        for v in (try? ctx.fetch(d)) ?? [] { ctx.delete(v) }
        try? ctx.save()
    }

    // MARK: 复习卡

    static func cards(deck: String, _ ctx: ModelContext) -> [String: ReviewCard] {
        let d = FetchDescriptor<ReviewCard>(predicate: #Predicate { $0.deck == deck })
        var out: [String: ReviewCard] = [:]
        for c in (try? ctx.fetch(d)) ?? [] { out[c.word] = c }
        return out
    }

    static func statuses(deck: String, _ ctx: ModelContext) -> [String: CardStatus] {
        cards(deck: deck, ctx).mapValues(\.status)
    }

    static func card(deck: String, word: String, _ ctx: ModelContext) -> ReviewCard? {
        let key = ReviewCard.key(deck: deck, word: word)
        var d = FetchDescriptor<ReviewCard>(predicate: #Predicate { $0.key == key })
        d.fetchLimit = 1
        return try? ctx.fetch(d).first
    }

    /// 四档评分的预览间隔（秒）
    static func preview(deck: String, word: String, _ ctx: ModelContext, now: Date = .now) -> [Rating: TimeInterval] {
        let c = card(deck: deck, word: word, ctx)?.fsrs ?? .empty(now)
        return fsrs.preview(c, now: now).mapValues { max(0, $0.due.timeIntervalSince(now)) }
    }

    struct Snapshot {
        let deck: String
        let word: String
        let card: FSRSCard?
        let correct: Int
        let wrong: Int
        let lastRating: Int
    }

    static func snapshot(deck: String, word: String, _ ctx: ModelContext) -> Snapshot {
        let c = card(deck: deck, word: word, ctx)
        return Snapshot(deck: deck, word: word, card: c?.fsrs, correct: c?.correct ?? 0, wrong: c?.wrong ?? 0, lastRating: c?.lastRatingRaw ?? 0)
    }

    /// 撤销：恢复评分前的样子（第一次评分的卡直接删掉）
    static func restore(_ s: Snapshot, _ ctx: ModelContext) {
        if let fc = s.card {
            let c = card(deck: s.deck, word: s.word, ctx) ?? {
                let n = ReviewCard(deck: s.deck, word: s.word, card: fc); ctx.insert(n); return n
            }()
            c.fsrs = fc
            c.correct = s.correct
            c.wrong = s.wrong
            c.lastRatingRaw = s.lastRating
        } else if let c = card(deck: s.deck, word: s.word, ctx) {
            ctx.delete(c)
        }
        try? ctx.save()
    }

    @discardableResult
    static func rate(deck: String, word: String, rating: Rating, _ ctx: ModelContext, now: Date = .now) -> ReviewCard {
        let existing = card(deck: deck, word: word, ctx)
        let next = fsrs.next(existing?.fsrs ?? .empty(now), now: now, rating: rating)
        let c: ReviewCard
        if let existing {
            existing.fsrs = next
            c = existing
        } else {
            c = ReviewCard(deck: deck, word: word, card: next)
            ctx.insert(c)
        }
        if rating == .again { c.wrong += 1 } else { c.correct += 1 }
        c.lastRatingRaw = rating.rawValue
        try? ctx.save()
        AppSettings.shared.markStudiedToday()
        return c
    }

    static func deleteDeckProgress(_ deck: String, _ ctx: ModelContext) {
        try? ctx.delete(model: ReviewCard.self, where: #Predicate { $0.deck == deck })
        try? ctx.save()
    }

    // MARK: 复习提醒（本地通知，不需要推送服务器）

    static func requestNotificationPermission() async {
        _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge])
    }

    /// 按最早的到期时间排一条提醒（夜里到期的挪到早上 8 点），并把桌面角标设成「现在到期」的数量。
    /// 只算生词本和已经开始背的词书——没学过的新词不算到期。
    static func rescheduleReminders(_ ctx: ModelContext) async {
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: ["review-due"])
        let now = Date()
        let all = ((try? ctx.fetch(FetchDescriptor<ReviewCard>())) ?? []).filter { !$0.deck.hasPrefix("roots:") }
        let dueNow = all.filter { $0.due <= now }.count
        try? await center.setBadgeCount(AppSettings.shared.reviewReminders ? dueNow : 0)
        guard AppSettings.shared.reviewReminders else { return }
        let settings = await center.notificationSettings()
        guard settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional else { return }

        // 下一个提醒点：至少 20 分钟后，避开学习刚结束那一刻
        let future = all.map(\.due).filter { $0 > now.addingTimeInterval(20 * 60) }.sorted()
        guard var fire = future.first else { return }
        let cal = Calendar.current
        let hour = cal.component(.hour, from: fire)
        if hour < 8 {
            fire = cal.date(bySettingHour: 8, minute: 0, second: 0, of: fire) ?? fire
        } else if hour >= 22 {
            let nextDay = cal.date(byAdding: .day, value: 1, to: fire) ?? fire
            fire = cal.date(bySettingHour: 8, minute: 0, second: 0, of: nextDay) ?? fire
        }
        let count = all.filter { $0.due <= fire }.count
        let content = UNMutableNotificationContent()
        content.title = "该复习单词了"
        content.body = "有 \(count) 个单词到了复习时间，花几分钟巩固一下吧。"
        content.sound = .default
        content.badge = NSNumber(value: count)
        let comps = cal.dateComponents([.year, .month, .day, .hour, .minute], from: fire)
        let req = UNNotificationRequest(identifier: "review-due", content: content,
                                        trigger: UNCalendarNotificationTrigger(dateMatching: comps, repeats: false))
        try? await center.add(req)
    }
}
