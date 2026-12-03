import Foundation

// FSRS v6 调度器 —— 逐行移植自网页版用的 ts-fsrs v5.4.1（vendor/ts-fsrs.umd.js），
// 只保留网页版实际走到的那条路径：默认参数、enable_short_term = true、
// learning_steps = [1m, 10m]、relearning_steps = [10m]、不加 fuzz。
// 单元测试（FSRSTests）拿同一份 ts-fsrs 生成的对照数据逐步比对，保证结果一致。

public enum FSRSState: Int, Codable, Sendable {
    case new = 0, learning = 1, review = 2, relearning = 3
}

public enum Rating: Int, Codable, CaseIterable, Sendable {
    case again = 1, hard = 2, good = 3, easy = 4
}

public struct FSRSCard: Codable, Equatable, Sendable {
    public var due: Date
    public var stability: Double
    public var difficulty: Double
    public var elapsedDays: Int
    public var scheduledDays: Int
    public var reps: Int
    public var lapses: Int
    public var learningSteps: Int
    public var state: FSRSState
    public var lastReview: Date?

    public init(due: Date, stability: Double = 0, difficulty: Double = 0, elapsedDays: Int = 0,
                scheduledDays: Int = 0, reps: Int = 0, lapses: Int = 0, learningSteps: Int = 0,
                state: FSRSState = .new, lastReview: Date? = nil) {
        self.due = due
        self.stability = stability
        self.difficulty = difficulty
        self.elapsedDays = elapsedDays
        self.scheduledDays = scheduledDays
        self.reps = reps
        self.lapses = lapses
        self.learningSteps = learningSteps
        self.state = state
        self.lastReview = lastReview
    }

    public static func empty(_ now: Date) -> FSRSCard { FSRSCard(due: now) }
}

/// JS 的 Math.round：.5 一律向 +∞ 取整（Swift 的 rounded() 对负数是远离 0）。
@inline(__always) func jsRound(_ x: Double) -> Double { (x + 0.5).rounded(.down) }

@inline(__always) func roundTo(_ x: Double, _ decimals: Int) -> Double {
    let f = pow(10.0, Double(decimals))
    return jsRound(x * f) / f
}

@inline(__always) func clamp(_ v: Double, _ lo: Double, _ hi: Double) -> Double { min(max(v, lo), hi) }

public struct FSRS: Sendable {
    public static let defaultW: [Double] = [
        0.212, 1.2931, 2.3065, 8.2956, 6.4133, 0.8334, 3.0194, 1e-3, 1.8722, 0.1666,
        0.796, 1.4835, 0.0614, 0.2629, 1.6483, 0.6014, 1.8729, 0.5425, 0.0912, 0.0658, 0.1542,
    ]
    static let sMin = 1e-3
    static let sMax = 36500.0

    public let w: [Double]
    public let requestRetention: Double
    public let maximumInterval: Int
    public let learningSteps: [Int]      // 分钟
    public let relearningSteps: [Int]    // 分钟
    let decay: Double
    let factor: Double
    let intervalModifier: Double

    public init(requestRetention: Double = 0.9, maximumInterval: Int = 36500,
                learningSteps: [Int] = [1, 10], relearningSteps: [Int] = [10]) {
        w = FSRS.defaultW
        self.requestRetention = requestRetention
        self.maximumInterval = maximumInterval
        self.learningSteps = learningSteps
        self.relearningSteps = relearningSteps
        decay = -w[20]
        factor = roundTo(exp(pow(decay, -1) * log(0.9)) - 1, 8)
        intervalModifier = roundTo((pow(requestRetention, 1 / decay) - 1) / factor, 8)
    }

    // MARK: 公共接口

    /// 四档评分各自的结果（按钮上显示间隔用）。
    public func preview(_ card: FSRSCard, now: Date) -> [Rating: FSRSCard] {
        var s = Scheduler(fsrs: self, card: card, now: now)
        var out: [Rating: FSRSCard] = [:]
        for r in Rating.allCases { out[r] = s.review(r) }
        return out
    }

    /// 实际评分。
    public func next(_ card: FSRSCard, now: Date, rating: Rating) -> FSRSCard {
        var s = Scheduler(fsrs: self, card: card, now: now)
        return s.review(rating)
    }

    // MARK: 算法本体（对应 FSRSAlgorithm）

    func forgettingCurve(_ elapsedDays: Double, _ stability: Double) -> Double {
        roundTo(pow(1 + factor * elapsedDays / stability, decay), 8)
    }

    func initStability(_ g: Int) -> Double { max(w[g - 1], 0.1) }

    func initDifficulty(_ g: Int) -> Double {
        roundTo(w[4] - exp(Double(g - 1) * w[5]) + 1, 8)
    }

    func nextInterval(_ s: Double) -> Int {
        let ivl = min(max(1, jsRound(s * intervalModifier)), Double(maximumInterval))
        return Int(jsRound(ivl))
    }

    func linearDamping(_ deltaD: Double, _ oldD: Double) -> Double {
        roundTo(deltaD * (10 - oldD) / 9, 8)
    }

    func meanReversion(_ initial: Double, _ current: Double) -> Double {
        roundTo(w[7] * initial + (1 - w[7]) * current, 8)
    }

    func nextDifficulty(_ d: Double, _ g: Int) -> Double {
        let deltaD = -w[6] * Double(g - 3)
        let nextD = d + linearDamping(deltaD, d)
        return clamp(meanReversion(initDifficulty(Rating.easy.rawValue), nextD), 1, 10)
    }

    func nextRecallStability(_ d: Double, _ s: Double, _ r: Double, _ g: Int) -> Double {
        let hardPenalty = g == Rating.hard.rawValue ? w[15] : 1
        let easyBound = g == Rating.easy.rawValue ? w[16] : 1
        let v = s * (1 + exp(w[8]) * (11 - d) * pow(s, -w[9]) * (exp((1 - r) * w[10]) - 1) * hardPenalty * easyBound)
        return roundTo(clamp(v, FSRS.sMin, 36500), 8)
    }

    func nextForgetStability(_ d: Double, _ s: Double, _ r: Double) -> Double {
        let v = w[11] * pow(d, -w[12]) * (pow(s + 1, w[13]) - 1) * exp((1 - r) * w[14])
        return roundTo(clamp(v, FSRS.sMin, 36500), 8)
    }

    func nextShortTermStability(_ s: Double, _ g: Int) -> Double {
        let sinc = pow(s, -w[19]) * exp(w[17] * (Double(g) - 3 + w[18]))
        let masked = g >= Rating.hard.rawValue ? max(sinc, 1) : sinc
        return roundTo(clamp(s * masked, FSRS.sMin, 36500), 8)
    }

    func nextState(d: Double, s: Double, t: Int, g: Int, r: Double?) -> (d: Double, s: Double) {
        if d == 0 && s == 0 {
            return (clamp(initDifficulty(g), 1, 10), initStability(g))
        }
        let rr = r ?? forgettingCurve(Double(t), s)
        let newS: Double
        if t == 0 {
            newS = nextShortTermStability(s, g)
        } else if g == 1 {
            let sAfterFail = nextForgetStability(d, s, rr)
            let nextSMin = s / exp(w[17] * w[18])
            newS = clamp(roundTo(nextSMin, 8), FSRS.sMin, sAfterFail)
        } else {
            newS = nextRecallStability(d, s, rr, g)
        }
        return (nextDifficulty(d, g), newS)
    }

    // MARK: 学习步（对应 BasicLearningStepsStrategy）

    struct StepInfo { let minutes: Int; let nextStep: Int }

    func stepInfo(state: FSRSState, curStep: Int, rating: Rating) -> StepInfo? {
        let steps = (state == .relearning || state == .review) ? relearningSteps : learningSteps
        if steps.isEmpty || curStep >= steps.count { return nil }
        let first = steps[0]
        if state == .review {
            guard rating == .again else { return nil }
            return StepInfo(minutes: steps[max(0, curStep)], nextStep: 0)
        }
        switch rating {
        case .again:
            return StepInfo(minutes: first, nextStep: 0)
        case .hard:
            let m = steps.count == 1 ? jsRound(Double(first) * 1.5) : jsRound(Double(first + steps[1]) / 2)
            return StepInfo(minutes: Int(m), nextStep: curStep)
        case .good:
            let idx = curStep + 1
            guard idx < steps.count, steps[idx] > 0 else { return nil }
            return StepInfo(minutes: steps[idx], nextStep: idx)
        case .easy:
            return nil
        }
    }
}

/// 对应 ts-fsrs 的 BasicScheduler（单次复习的上下文）。
struct Scheduler {
    let fsrs: FSRS
    let last: FSRSCard
    var current: FSRSCard
    let now: Date
    let elapsedDays: Int

    init(fsrs: FSRS, card: FSRSCard, now: Date) {
        self.fsrs = fsrs
        last = card
        current = card
        self.now = now
        var interval = 0
        if card.state != .new, let lr = card.lastReview {
            interval = Scheduler.dateDiffInDays(lr, now)
        }
        current.lastReview = now
        current.elapsedDays = interval
        current.reps += 1
        elapsedDays = interval
    }

    static let utc: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }()

    /// 按 UTC 日历日相减（与 ts-fsrs 的 dateDiffInDays 一致）。
    static func dateDiffInDays(_ a: Date, _ b: Date) -> Int {
        let da = utc.startOfDay(for: a), db = utc.startOfDay(for: b)
        return Int((db.timeIntervalSince(da) / 86400).rounded(.down))
    }

    func schedule(minutes: Int) -> Date { now.addingTimeInterval(Double(minutes) * 60) }
    func schedule(days: Int) -> Date { now.addingTimeInterval(Double(days) * 86400) }

    func nextDS(_ t: Int, _ g: Rating, _ r: Double? = nil) -> FSRSCard {
        let ns = fsrs.nextState(d: current.difficulty, s: current.stability, t: t, g: g.rawValue, r: r)
        var c = current
        c.difficulty = ns.d
        c.stability = ns.s
        return c
    }

    func applyLearningSteps(_ card: inout FSRSCard, _ grade: Rating, toState: FSRSState) {
        let info = fsrs.stepInfo(state: current.state, curStep: current.learningSteps, rating: grade)
        let minutes = max(0, info?.minutes ?? 0)
        let nextSteps = max(0, info?.nextStep ?? 0)
        if minutes > 0 && minutes < 1440 {
            card.learningSteps = nextSteps
            card.scheduledDays = 0
            card.state = toState
            card.due = schedule(minutes: minutes)
        } else {
            card.state = .review
            if minutes >= 1440 {
                card.learningSteps = nextSteps
                card.due = schedule(minutes: minutes)
                card.scheduledDays = minutes / 1440
            } else {
                card.learningSteps = 0
                let ivl = fsrs.nextInterval(card.stability)
                card.scheduledDays = ivl
                card.due = schedule(days: ivl)
            }
        }
    }

    mutating func review(_ grade: Rating) -> FSRSCard {
        switch last.state {
        case .new:
            var next = nextDS(elapsedDays, grade)
            applyLearningSteps(&next, grade, toState: .learning)
            return next
        case .learning, .relearning:
            var next = nextDS(elapsedDays, grade)
            applyLearningSteps(&next, grade, toState: last.state)
            return next
        case .review:
            return reviewState(grade)
        }
    }

    func reviewState(_ grade: Rating) -> FSRSCard {
        let interval = elapsedDays
        let r = fsrs.forgettingCurve(Double(interval), current.stability)
        var again = nextDS(interval, .again, r)
        var hard = nextDS(interval, .hard, r)
        var good = nextDS(interval, .good, r)
        var easy = nextDS(interval, .easy, r)

        var hardI = fsrs.nextInterval(hard.stability)
        var goodI = fsrs.nextInterval(good.stability)
        hardI = min(hardI, goodI)
        goodI = max(goodI, hardI + 1)
        let easyI = max(fsrs.nextInterval(easy.stability), goodI + 1)
        hard.scheduledDays = hardI; hard.due = schedule(days: hardI)
        good.scheduledDays = goodI; good.due = schedule(days: goodI)
        easy.scheduledDays = easyI; easy.due = schedule(days: easyI)
        hard.state = .review; hard.learningSteps = 0
        good.state = .review; good.learningSteps = 0
        easy.state = .review; easy.learningSteps = 0
        applyLearningSteps(&again, .again, toState: .relearning)
        again.lapses += 1
        switch grade {
        case .again: return again
        case .hard: return hard
        case .good: return good
        case .easy: return easy
        }
    }
}

/// 「10分钟 / 3小时 / 5天 / 2个月」——和网页版 fmtInterval 一致。
public func formatInterval(_ seconds: TimeInterval) -> String {
    let m = Int(jsRound(seconds / 60))
    if m < 60 { return "\(m)分钟" }
    let h = Int(jsRound(seconds / 3600))
    if h < 24 { return "\(h)小时" }
    let d = Int(jsRound(seconds / 86400))
    if d < 30 { return "\(d)天" }
    return "\(Int(jsRound(Double(d) / 30)))个月"
}
