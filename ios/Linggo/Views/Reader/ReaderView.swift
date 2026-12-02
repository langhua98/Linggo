import SwiftUI
import SwiftData
import LinggoCore

/// 全屏阅读器：正文表格 + 顶栏（关闭 / 目录 / 搜索 / 设置）+ 底部朗读控制条
struct ReaderView: View {
    let session: ReaderSession
    @StateObject private var model: ReaderModel
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var player: ReadingPlayer
    @EnvironmentObject private var router: AppRouter
    @Environment(\.modelContext) private var context
    @Environment(\.colorScheme) private var colorScheme

    @State private var showChapters = false
    @State private var showSearch = false
    @State private var showSettings = false
    @State private var resumeAfterWord = false

    init(session: ReaderSession) {
        self.session = session
        _model = StateObject(wrappedValue: ReaderModel(session: session))
    }

    private var style: ReaderStyle {
        ReaderStyle(fontSize: settings.fontSize, lineHeight: settings.lineHeight,
                    justified: settings.textAlign == .justified, palette: palette,
                    showTranslation: settings.bilingual && settings.readingMode != .immersive,
                    vocabMode: settings.readingMode == .vocab)
    }

    private var palette: ReaderStyle.Palette {
        switch settings.theme {
        case .sepia: return .paper
        case .light: return .light
        case .dark: return .softDark
        case .system: return colorScheme == .dark ? .softDark : .paper
        }
    }

    private var isMine: Bool { player.book?.url == session.book.url }
    private var count: Int { session.document.sentences.count }

    var body: some View {
        ReaderTable(model: model, style: style,
                    sentence: isMine ? player.sentenceIndex : 0,
                    wordRange: isMine ? player.wordRange : nil,
                    playing: isMine && player.isPlaying,
                    onLongPress: { i, offset in player.play(from: i, charOffset: offset) },
                    onVisibleSentence: { i in if !player.isPlaying { player.seek(to: i) } })
            .ignoresSafeArea(edges: .bottom)
            .background(Color(style.background).ignoresSafeArea())
            .safeAreaInset(edge: .top, spacing: 0) { topBar }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                ReaderPlayerBar(document: session.document) { model.jumpTo($0) }
            }
            .sheet(item: $model.selection, onDismiss: {
                if resumeAfterWord { resumeAfterWord = false; player.resume() }
            }) { sel in
                WordSheet(selection: sel, translation: model.translations[sel.sentenceIndex])
                    .onAppear {
                        if player.isPlaying { resumeAfterWord = true; player.pause() }
                    }
            }
            .sheet(isPresented: $showChapters) {
                ChapterSheet(document: session.document, current: player.sentenceIndex) { i in
                    showChapters = false
                    player.seek(to: i)
                    model.jumpTo(i)
                }
            }
            .sheet(isPresented: $showSearch) {
                BookSearchSheet(sentences: session.document.sentences) { i in
                    showSearch = false
                    player.seek(to: i)
                    model.jumpTo(i)
                }
            }
            .sheet(isPresented: $showSettings) {
                ReaderSettingsSheet()
                    .presentationDetents([.medium, .large])
            }
            .preferredColorScheme(settings.theme.colorScheme)
            .onAppear(perform: start)
    }

    private var topBar: some View {
        HStack(spacing: 18) {
            Button { router.reading = nil } label: {
                Image(systemName: "chevron.down").font(.body.weight(.semibold))
            }
            .accessibilityLabel("关闭阅读器")
            VStack(spacing: 1) {
                Text(session.book.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                if let ci = session.document.chapterIndex(forSentence: player.sentenceIndex), isMine {
                    Text(session.document.chapters[ci].title).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity)
            if !session.document.chapters.isEmpty {
                Button { showChapters = true } label: { Image(systemName: "list.bullet") }
                    .accessibilityLabel("目录")
            }
            Button { showSearch = true } label: { Image(systemName: "magnifyingglass") }
                .accessibilityLabel("书内搜索")
            Button { showSettings = true } label: { Image(systemName: "textformat.size") }
                .accessibilityLabel("阅读设置")
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 10)
        .background(.bar)
    }

    private func start() {
        let book = session.book
        let total = count
        let ctx = context
        let startIndex = isMine ? player.sentenceIndex : (ProgressSaver.saved(book.url, ctx) ?? 0)
        player.load(book: book, document: session.document, start: min(startIndex, max(0, total - 1)))
        player.onSentenceChange = { i in ProgressSaver.save(book: book, index: i, count: total, ctx) }
        ProgressSaver.save(book: book, index: player.sentenceIndex, count: total, ctx)
        if player.sentenceIndex > 0 { model.jumpTo(player.sentenceIndex) }
    }
}

/// 底部朗读控制：进度条（按句）+ 上一词/上一句/播放/下一句/下一词 + 语速
struct ReaderPlayerBar: View {
    let document: ReaderDocument
    var onJump: (Int) -> Void
    @EnvironmentObject private var player: ReadingPlayer
    @EnvironmentObject private var settings: AppSettings
    @State private var dragging: Double?

    private static let speeds: [Double] = [0.6, 0.75, 0.9, 1.0, 1.15, 1.3, 1.5, 1.75, 2.0]

    var body: some View {
        let total = max(1, document.sentences.count)
        let shown = dragging ?? Double(player.sentenceIndex)
        VStack(spacing: 6) {
            if let s = player.status {
                Text(s).font(.caption).foregroundStyle(.secondary).transition(.opacity)
            }
            HStack(spacing: 10) {
                Text("\(Int(shown / Double(total) * 100))%")
                    .font(.caption2.monospacedDigit()).foregroundStyle(.secondary).frame(width: 36, alignment: .leading)
                Slider(value: Binding(get: { shown }, set: { dragging = $0 }),
                       in: 0...Double(max(1, total - 1)), step: 1, onEditingChanged: { editing in
                    if !editing, let d = dragging {
                        player.seek(to: Int(d))
                        onJump(Int(d))
                        dragging = nil
                    }
                })
                Text(dragging.flatMap { d in document.chapterIndex(forSentence: Int(d)).map { document.chapters[$0].title } } ?? "\(player.sentenceIndex + 1)/\(total)")
                    .font(.caption2).foregroundStyle(.secondary).lineLimit(1).frame(width: 74, alignment: .trailing)
            }
            HStack {
                Button { player.stepWord(-1) } label: { Image(systemName: "backward.end") }
                    .accessibilityLabel("上一个词")
                Spacer()
                Button { player.previous() } label: { Image(systemName: "backward.fill") }
                    .accessibilityLabel("上一句")
                Spacer()
                Button { player.toggle() } label: {
                    Image(systemName: player.isPlaying ? "pause.circle.fill" : "play.circle.fill")
                        .font(.system(size: 44))
                }
                .accessibilityLabel(player.isPlaying ? "暂停" : "朗读")
                Spacer()
                Button { player.next() } label: { Image(systemName: "forward.fill") }
                    .accessibilityLabel("下一句")
                Spacer()
                Button { player.stepWord(1) } label: { Image(systemName: "forward.end") }
                    .accessibilityLabel("下一个词")
                Spacer()
                Menu {
                    ForEach(Self.speeds, id: \.self) { s in
                        Button {
                            settings.speed = s
                            player.settingsChanged()
                        } label: {
                            if abs(settings.speed - s) < 0.01 { Label(speedLabel(s), systemImage: "checkmark") } else { Text(speedLabel(s)) }
                        }
                    }
                } label: {
                    Text(speedLabel(settings.speed)).font(.footnote.weight(.semibold).monospacedDigit())
                        .padding(.horizontal, 8).padding(.vertical, 4)
                        .background(Color(.tertiarySystemFill), in: Capsule())
                }
            }
            .font(.title3)
            .padding(.horizontal, 6)
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .padding(.bottom, 4)
        .background(.bar)
        .animation(.default, value: player.status)
    }

    private func speedLabel(_ s: Double) -> String {
        s == floor(s) ? "\(Int(s))×" : String(format: "%g×", s)
    }
}

struct ChapterSheet: View {
    let document: ReaderDocument
    let current: Int
    var onPick: (Int) -> Void

    var body: some View {
        let cur = document.chapterIndex(forSentence: current)
        NavigationStack {
            ScrollViewReader { proxy in
                List(Array(document.chapters.enumerated()), id: \.offset) { idx, ch in
                    Button { onPick(ch.sentenceIndex) } label: {
                        HStack {
                            Text(ch.title).foregroundStyle(idx == cur ? Color.accentColor : .primary)
                                .fontWeight(idx == cur ? .semibold : .regular)
                            Spacer()
                            Text("\(Int(Double(ch.sentenceIndex) / Double(max(1, document.sentences.count)) * 100))%")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .id(idx)
                }
                .listStyle(.plain)
                .onAppear { if let cur { proxy.scrollTo(cur, anchor: .center) } }
            }
            .navigationTitle("目录 · \(document.chapters.count) 章")
            .navigationBarTitleDisplayMode(.inline)
        }
        .presentationDetents([.medium, .large])
    }
}

/// 书内搜索（大书也在后台线程扫，不卡界面）
struct BookSearchSheet: View {
    let sentences: [String]
    var onPick: (Int) -> Void
    @State private var query = ""
    @State private var results: [Int] = []
    @State private var searching = false

    var body: some View {
        NavigationStack {
            List(results, id: \.self) { i in
                Button { onPick(i) } label: {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(highlighted(sentences[i])).font(.callout).foregroundStyle(.primary).lineLimit(3)
                        Text("\(Int(Double(i) / Double(max(1, sentences.count)) * 100))%").font(.caption2).foregroundStyle(.secondary)
                    }
                }
            }
            .listStyle(.plain)
            .overlay {
                if searching { ProgressView() }
                else if !query.isEmpty && results.isEmpty { ContentUnavailableView.search(text: query) }
            }
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "在本书中搜索")
            .navigationTitle(results.isEmpty ? "书内搜索" : "找到 \(results.count >= 500 ? "500+" : String(results.count)) 处")
            .navigationBarTitleDisplayMode(.inline)
            .task(id: query) { await search() }
        }
        .presentationDetents([.large])
    }

    private func highlighted(_ s: String) -> AttributedString {
        var a = AttributedString(s)
        let q = query.trimmingCharacters(in: .whitespaces)
        if !q.isEmpty, let r = a.range(of: q, options: [.caseInsensitive, .diacriticInsensitive]) {
            a[r].font = .callout.bold()
            a[r].backgroundColor = .yellow.opacity(0.35)
        }
        return a
    }

    private func search() async {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard q.count >= 2 else { results = []; return }
        try? await Task.sleep(for: .milliseconds(250))
        guard !Task.isCancelled else { return }
        searching = true
        let all = sentences
        let found = await Task.detached(priority: .userInitiated) { () -> [Int] in
            var out: [Int] = []
            for (i, s) in all.enumerated() where s.range(of: q, options: [.caseInsensitive, .diacriticInsensitive]) != nil {
                out.append(i)
                if out.count >= 500 { break }
            }
            return out
        }.value
        searching = false
        guard !Task.isCancelled else { return }
        results = found
    }
}
