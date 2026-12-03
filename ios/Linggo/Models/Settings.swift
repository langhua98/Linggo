import SwiftUI
import AVFoundation

/// 全局阅读/朗读偏好（UserDefaults）。修 #17：字号、夜间、双语这些不再存进每本书的存档里。
@MainActor
final class AppSettings: ObservableObject {
    static let shared = AppSettings()

    enum Theme: String, CaseIterable, Identifiable {
        case system, light, dark, sepia
        var id: String { rawValue }
        var label: String {
            switch self {
            case .system: return "跟随系统"
            case .light: return "白天"
            case .dark: return "柔和夜间"
            case .sepia: return "护眼纸张"
            }
        }
        var colorScheme: ColorScheme? {
            switch self {
            case .system: return nil
            case .light, .sepia: return .light
            case .dark: return .dark
            }
        }
    }

    enum ReadingMode: String, CaseIterable, Identifiable {
        case normal, immersive, vocab
        var id: String { rawValue }
        var label: String {
            switch self {
            case .normal: return "正常"
            case .immersive: return "沉浸（仅英文）"
            case .vocab: return "背单词（遮词）"
            }
        }
    }

    enum Engine: String, CaseIterable, Identifiable {
        case system, localKokoro, kokoro
        var id: String { rawValue }
        var label: String {
            switch self {
            case .system: return "系统语音（离线）"
            case .localKokoro: return "Kokoro 本地（离线 · 推荐）"
            case .kokoro: return "Kokoro 联网（服务器）"
            }
        }
    }

    enum TextAlign: String, CaseIterable, Identifiable {
        case left, justified
        var id: String { rawValue }
        var label: String { self == .left ? "左对齐" : "两端对齐" }
    }

    @Published var fontSize: Double { didSet { UserDefaults.standard.set(fontSize, forKey: "fontSize") } }
    @Published var lineHeight: Double { didSet { UserDefaults.standard.set(lineHeight, forKey: "lineHeight") } }
    @Published var textAlignRaw: String { didSet { UserDefaults.standard.set(textAlignRaw, forKey: "textAlign") } }
    @Published var themeRaw: String { didSet { UserDefaults.standard.set(themeRaw, forKey: "theme2") } }
    @Published var bilingual: Bool { didSet { UserDefaults.standard.set(bilingual, forKey: "bilingual") } }
    @Published var readingModeRaw: String { didSet { UserDefaults.standard.set(readingModeRaw, forKey: "readingMode") } }
    @Published var speed: Double { didSet { UserDefaults.standard.set(speed, forKey: "speed") } }
    @Published var engineRaw: String { didSet { UserDefaults.standard.set(engineRaw, forKey: "engine") } }
    @Published var systemVoiceID: String { didSet { UserDefaults.standard.set(systemVoiceID, forKey: "systemVoice") } }
    @Published var kokoroVoice: String { didSet { UserDefaults.standard.set(kokoroVoice, forKey: "kokoroVoice") } }
    @Published var onlineTranslationFallback: Bool { didSet { UserDefaults.standard.set(onlineTranslationFallback, forKey: "onlineTranslationFallback") } }
    @Published var reviewReminders: Bool { didSet { UserDefaults.standard.set(reviewReminders, forKey: "reviewReminders") } }
    @Published var flashcardSize: Int { didSet { UserDefaults.standard.set(flashcardSize, forKey: "fcSize") } }
    @Published var deckSessionSize: Int { didSet { UserDefaults.standard.set(deckSessionSize, forKey: "deckSize") } }
    @Published var selectedDeck: String { didSet { UserDefaults.standard.set(selectedDeck, forKey: "selectedDeck") } }
    @Published var streakDay: String { didSet { UserDefaults.standard.set(streakDay, forKey: "streakDay") } }
    @Published var streakCount: Int { didSet { UserDefaults.standard.set(streakCount, forKey: "streakCount") } }

    private init() {
        let d = UserDefaults.standard
        fontSize = d.object(forKey: "fontSize") == nil ? 19 : d.double(forKey: "fontSize")
        lineHeight = d.object(forKey: "lineHeight") == nil ? 2.05 : d.double(forKey: "lineHeight")
        textAlignRaw = d.string(forKey: "textAlign") ?? TextAlign.left.rawValue
        // 默认护眼纸张色（换了新键，旧的「跟随系统」= 纯黑背景不再沿用）
        themeRaw = d.string(forKey: "theme2") ?? Theme.sepia.rawValue
        bilingual = d.object(forKey: "bilingual") == nil ? false : d.bool(forKey: "bilingual")
        readingModeRaw = d.string(forKey: "readingMode") ?? ReadingMode.normal.rawValue
        speed = d.object(forKey: "speed") == nil ? 1.0 : d.double(forKey: "speed")
        engineRaw = d.string(forKey: "engine") ?? Engine.system.rawValue
        systemVoiceID = d.string(forKey: "systemVoice") ?? ""
        kokoroVoice = d.string(forKey: "kokoroVoice") ?? "af_heart"
        onlineTranslationFallback = d.object(forKey: "onlineTranslationFallback") == nil ? true : d.bool(forKey: "onlineTranslationFallback")
        reviewReminders = d.object(forKey: "reviewReminders") == nil ? true : d.bool(forKey: "reviewReminders")
        flashcardSize = d.object(forKey: "fcSize") == nil ? 12 : d.integer(forKey: "fcSize")
        deckSessionSize = d.object(forKey: "deckSize") == nil ? 12 : d.integer(forKey: "deckSize")
        selectedDeck = d.string(forKey: "selectedDeck") ?? "cet4"
        streakDay = d.string(forKey: "streakDay") ?? ""
        streakCount = d.object(forKey: "streakCount") == nil ? 0 : d.integer(forKey: "streakCount")
    }

    var theme: Theme {
        get { Theme(rawValue: themeRaw) ?? .sepia }
        set { themeRaw = newValue.rawValue }
    }
    var readingMode: ReadingMode {
        get { ReadingMode(rawValue: readingModeRaw) ?? .normal }
        set { readingModeRaw = newValue.rawValue }
    }
    var engine: Engine {
        get { Engine(rawValue: engineRaw) ?? .system }
        set { engineRaw = newValue.rawValue }
    }
    var textAlign: TextAlign {
        get { TextAlign(rawValue: textAlignRaw) ?? .left }
        set { textAlignRaw = newValue.rawValue }
    }

    /// 连续学习天数：今天第一次评分时调用
    func markStudiedToday() {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        let today = f.string(from: .now)
        let yesterday = f.string(from: .now.addingTimeInterval(-86400))
        if streakDay == today { return }
        streakCount = streakDay == yesterday ? streakCount + 1 : 1
        streakDay = today
    }

    var currentStreak: Int {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        let today = f.string(from: .now)
        let yesterday = f.string(from: .now.addingTimeInterval(-86400))
        return (streakDay == today || streakDay == yesterday) ? streakCount : 0
    }

    static let kokoroVoices: [(id: String, label: String)] = [
        ("af_heart", "Heart（美式女声 · A级）"), ("af_bella", "Bella（美式女声）"),
        ("af_nicole", "Nicole（美式女声 · 自然）"), ("af_sky", "Sky（美式女声 · 活泼）"),
        ("am_michael", "Michael（美式男声）"), ("am_adam", "Adam（美式男声 · 沉稳）"),
        ("bf_emma", "Emma（英式女声）"), ("bf_isabella", "Isabella（英式女声 · 优雅）"),
        ("bm_fable", "Fable（英式男声）"), ("bm_george", "George（英式男声）"),
    ]
}

/// 系统语音列表（修 #18：网页版下拉框永远只有一个选项，还会覆盖用户的选择）
enum SystemVoices {
    private static let novelty = try! NSRegularExpression(
        pattern: "albert|bad news|bahh|bells|boing|bubbles|cellos|deranged|fred|good news|hysterical|jester|junior|organ|princess|ralph|superstar|trinoids|whisper|wobble|zarvox|eloquence",
        options: [.caseInsensitive])

    static func quality(_ v: AVSpeechSynthesisVoice) -> Int {
        switch v.quality {
        case .premium: return 3
        case .enhanced: return 2
        default: return 1
        }
    }

    static var english: [AVSpeechSynthesisVoice] {
        AVSpeechSynthesisVoice.speechVoices()
            .filter { $0.language.hasPrefix("en") }
            .filter { v in
                let s = v.name + " " + v.identifier
                return novelty.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) == nil
            }
            .sorted {
                let q0 = quality($0), q1 = quality($1)
                if q0 != q1 { return q0 > q1 }
                if $0.language != $1.language { return $0.language == "en-US" }
                return $0.name < $1.name
            }
    }

    /// 用户选的；没选就挑质量最高的美式音（Samantha 等增强/高品质语音需要在系统设置里下载）
    static func preferred(_ id: String) -> AVSpeechSynthesisVoice? {
        if !id.isEmpty, let v = AVSpeechSynthesisVoice(identifier: id) { return v }
        return english.first { $0.language == "en-US" } ?? english.first ?? AVSpeechSynthesisVoice(language: "en-US")
    }

    static func label(_ v: AVSpeechSynthesisVoice) -> String {
        let flag = v.language == "en-US" ? "🇺🇸" : v.language == "en-GB" ? "🇬🇧" : v.language == "en-AU" ? "🇦🇺" : "🌐"
        let q = v.quality == .premium ? " · 高品质" : v.quality == .enhanced ? " · 增强" : ""
        return "\(flag) \(v.name)\(q)"
    }
}
