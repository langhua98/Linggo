import SwiftUI
import SwiftData
import AVFoundation
import UserNotifications

/// 设置页
struct SettingsView: View {
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var translation: TranslationService
    @EnvironmentObject private var store: BookStore
    @Environment(\.modelContext) private var context
    @State private var bytes: Int64 = 0
    @State private var confirmClear = false
    @State private var notifDenied = false

    var body: some View {
        NavigationStack {
            Form {
                VoiceSettingsSection()
                ReadingSettingsSection()

                Section {
                    LabeledContent("系统翻译（中文）", value: translation.systemStatus)
                    Toggle("系统翻译不可用时联网翻译", isOn: $settings.onlineTranslationFallback)
                    Button("重新检测 / 我刚下载了语言包") {
                        translation.resetSystemFailures()
                        Task { await translation.checkAvailability() }
                    }
                } header: { Text("翻译") } footer: {
                    Text("优先用 iOS 自带的离线翻译（设置 → 通用 → 语言与地区 → 翻译语言，下载「中文（简体）」）。")
                }

                Section {
                    Toggle("复习提醒", isOn: $settings.reviewReminders)
                        .onChange(of: settings.reviewReminders) { _, on in
                            Task {
                                if on { await StudyService.requestNotificationPermission() }
                                await StudyService.rescheduleReminders(context)
                                let s = await UNUserNotificationCenter.current().notificationSettings()
                                notifDenied = on && s.authorizationStatus == .denied
                            }
                        }
                    if notifDenied {
                        Button("通知权限被关了，去系统设置打开") {
                            if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                        }
                        .font(.footnote)
                    }
                    Stepper("生词本每轮 \(settings.flashcardSize) 张", value: $settings.flashcardSize, in: 6...60, step: 6)
                } header: { Text("背单词") } footer: {
                    Text("按 FSRS 算出的最早到期时间提醒一次（夜里到期的挪到早上 8 点），桌面角标显示待复习数。")
                }

                Section("存储") {
                    LabeledContent("已下载的书", value: "\(store.cached.count) 本 · \(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))")
                    Button("清空已下载的正文", role: .destructive) { confirmClear = true }
                        .disabled(store.cached.isEmpty)
                }

                Section("关于") {
                    LabeledContent("版本", value: "\(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?") (\(Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?"))")
                    Text("书源：Project Gutenberg、Standard Ebooks、Simple English Wikipedia。所有数据只存在这台手机上。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            .navigationTitle("设置")
            .task {
                bytes = store.totalBytes
                await translation.checkAvailability()
                let s = await UNUserNotificationCenter.current().notificationSettings()
                notifDenied = settings.reviewReminders && s.authorizationStatus == .denied
            }
            .confirmationDialog("删除所有已下载的书？阅读进度和生词不受影响。", isPresented: $confirmClear, titleVisibility: .visible) {
                Button("删除", role: .destructive) {
                    store.deleteAll()
                    bytes = store.totalBytes
                }
            }
        }
    }
}

/// 朗读设置（设置页和阅读器里共用）
struct VoiceSettingsSection: View {
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var player: ReadingPlayer
    @State private var voices: [AVSpeechSynthesisVoice] = []

    var body: some View {
        Section {
            Picker("朗读引擎", selection: $settings.engineRaw) {
                ForEach(AppSettings.Engine.allCases) { Text($0.label).tag($0.rawValue) }
            }
            if settings.engine == .system {
                Picker("系统语音", selection: $settings.systemVoiceID) {
                    Text("自动（质量最高的美式）").tag("")
                    ForEach(voices, id: \.identifier) { Text(SystemVoices.label($0)).tag($0.identifier) }
                }
            } else {
                Picker("Kokoro 音色", selection: $settings.kokoroVoice) {
                    ForEach(AppSettings.kokoroVoices, id: \.id) { Text($0.label).tag($0.id) }
                }
            }
            if settings.engine == .localKokoro { LocalModelRow() }
            VStack(alignment: .leading) {
                Text("语速 \(String(format: "%.2g", settings.speed))×")
                Slider(value: $settings.speed, in: 0.5...2.0, step: 0.05, onEditingChanged: { editing in
                    if !editing { player.settingsChanged() }
                })
            }
        } header: { Text("朗读") } footer: {
            switch settings.engine {
            case .system:
                Text("想要更自然的声音：系统设置 → 辅助功能 → 朗读内容 → 声音 → 英语，下载「增强」或「高品质」语音。")
            case .localKokoro:
                Text("模型在手机上运行，离线可用、没有网络等待。首次需下载约 340 MB（建议连 Wi-Fi）。锁屏后改用 CPU 合成，会稍慢；跟不上时自动改用系统语音。")
            case .kokoro:
                Text("Kokoro 需要联网，服务器空闲后首次唤醒约 30–60 秒；失败时自动改用系统语音。")
            }
        }
        .onAppear { voices = SystemVoices.english }
        .onChange(of: settings.engineRaw) { _, _ in player.settingsChanged() }
        .onChange(of: settings.systemVoiceID) { _, _ in player.settingsChanged() }
        .onChange(of: settings.kokoroVoice) { _, _ in player.settingsChanged() }
    }
}

/// 阅读排版设置
struct ReadingSettingsSection: View {
    @EnvironmentObject private var settings: AppSettings

    var body: some View {
        Section("阅读") {
            Picker("主题", selection: $settings.themeRaw) {
                ForEach(AppSettings.Theme.allCases) { Text($0.label).tag($0.rawValue) }
            }
            Stepper("字号 \(Int(settings.fontSize))", value: $settings.fontSize, in: 13...34, step: 1)
            VStack(alignment: .leading) {
                Text("行距 \(String(format: "%.2f", settings.lineHeight))")
                Slider(value: $settings.lineHeight, in: 1.3...2.6, step: 0.05)
            }
            Picker("对齐", selection: $settings.textAlignRaw) {
                ForEach(AppSettings.TextAlign.allCases) { Text($0.label).tag($0.rawValue) }
            }
            .pickerStyle(.segmented)
            Toggle("中英对照", isOn: $settings.bilingual)
            Picker("阅读模式", selection: $settings.readingModeRaw) {
                ForEach(AppSettings.ReadingMode.allCases) { Text($0.label).tag($0.rawValue) }
            }
        }
    }
}

/// 阅读器里点「Aa」弹出的设置
struct ReaderSettingsSheet: View {
    var body: some View {
        NavigationStack {
            Form {
                ReadingSettingsSection()
                VoiceSettingsSection()
            }
            .navigationTitle("阅读设置")
            .navigationBarTitleDisplayMode(.inline)
        }
    }
}

/// 本地 Kokoro 模型：下载 / 进度 / 删除
struct LocalModelRow: View {
    @ObservedObject private var model = LocalKokoroModel.shared

    var body: some View {
        switch model.state {
        case .missing:
            Button { model.download() } label: {
                Label("下载本地语音模型（约 340 MB）", systemImage: "arrow.down.circle")
            }
        case .downloading(let p):
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("下载中 \(Int(p * 100))%")
                    Spacer()
                    Button("取消") { model.cancel() }.font(.footnote)
                }
                ProgressView(value: p)
            }
        case .ready:
            HStack {
                Label("本地模型已就绪", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                Spacer()
                Button("删除", role: .destructive) { model.delete() }.font(.footnote)
            }
        case .failed(let msg):
            VStack(alignment: .leading, spacing: 4) {
                Text(msg).font(.footnote).foregroundStyle(.orange)
                Button("重新下载") { model.download() }
            }
        }
    }
}
