import SwiftUI
import SwiftData
import LinggoCore

struct RootView: View {
    @EnvironmentObject private var router: AppRouter
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var translation: TranslationService
    @EnvironmentObject private var player: ReadingPlayer
    @Environment(\.modelContext) private var context
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        TabView(selection: $router.tab) {
            LibraryView()
                .tabItem { Label("书库", systemImage: "books.vertical") }
                .tag(AppRouter.Tab.library)
            DeckPanelView()
                .tabItem { Label("背单词", systemImage: "rectangle.on.rectangle.angled") }
                .tag(AppRouter.Tab.study)
            VocabListView()
                .tabItem { Label("生词本", systemImage: "bookmark") }
                .tag(AppRouter.Tab.vocab)
            SettingsView()
                .tabItem { Label("设置", systemImage: "gearshape") }
                .tag(AppRouter.Tab.settings)
        }
        .safeAreaInset(edge: .bottom) {
            // 关掉阅读器后还在朗读：底部一条迷你播放条，点一下回到书里
            if router.reading == nil, player.book != nil, player.isPlaying || player.sentenceIndex > 0 {
                MiniPlayerBar()
                    .padding(.bottom, 52)
            }
        }
        .fullScreenCover(item: $router.reading) { session in
            ReaderView(session: session)
        }
        .overlay(alignment: .top) {
            if let t = router.toast {
                Text(t)
                    .font(.subheadline.weight(.medium))
                    .padding(.horizontal, 16).padding(.vertical, 10)
                    .background(.thinMaterial, in: Capsule())
                    .padding(.top, 8)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(.spring(duration: 0.3), value: router.toast)
        .preferredColorScheme(settings.theme.colorScheme)
        // 系统翻译会话挂在根视图上，整个 App 共用一个
        .translationTask(translation.configuration) { session in
            await translation.run(session)
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background {
                Task { await StudyService.rescheduleReminders(context) }
            }
        }
        .task {
            await StudyService.rescheduleReminders(context)
        }
    }
}

struct MiniPlayerBar: View {
    @EnvironmentObject private var player: ReadingPlayer
    @EnvironmentObject private var router: AppRouter
    @EnvironmentObject private var store: BookStore

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "waveform")
                .symbolEffect(.variableColor.iterative, isActive: player.isPlaying)
                .foregroundStyle(.tint)
            VStack(alignment: .leading, spacing: 2) {
                Text(player.book?.title ?? "")
                    .font(.footnote.weight(.semibold)).lineLimit(1)
                if player.sentenceIndex < player.sentences.count {
                    Text(player.sentences[player.sentenceIndex])
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer()
            Button { player.toggle() } label: {
                Image(systemName: player.isPlaying ? "pause.fill" : "play.fill").font(.title3)
            }
            Button { player.unload() } label: {
                Image(systemName: "xmark").font(.footnote.weight(.bold)).foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 10)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
        .padding(.horizontal, 12)
        .contentShape(Rectangle())
        .onTapGesture {
            guard let book = player.book else { return }
            Task { await BookOpener.open(book) }
        }
    }
}
