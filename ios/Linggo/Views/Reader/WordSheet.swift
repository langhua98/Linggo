import SwiftUI
import SwiftData
import UIKit
import LinggoCore

/// 单词卡：词缀拆分、音节、音标、词性、中英释义、发音（1× / 0.75× / 0.5×）、语境、加入生词本、系统词典。
/// 先出框再异步补内容（对应网页版「绝不 await 音节库」的约定）；每次打开都是新视图，
/// 不会播上一个词的发音（#22）。
struct WordSheet: View {
    let selection: WordSelection
    var translation: String?

    @EnvironmentObject private var translator: TranslationService
    @EnvironmentObject private var audio: WordAudio
    @Environment(\.modelContext) private var context
    @Query private var vocab: [VocabEntry]

    @State private var entry: DictEntry?
    @State private var dictDone = false
    @State private var meaning: String?
    @State private var meaningFailed = false
    @State private var showSystemDict = false

    init(selection: WordSelection, translation: String? = nil) {
        self.selection = selection
        self.translation = translation
        let w = selection.word
        _vocab = Query(filter: #Predicate<VocabEntry> { $0.word == w })
    }

    private var word: String { selection.word }
    private var saved: Bool { !vocab.isEmpty }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                header
                speakRow
                meaningBlock
                contextBlock
                actions
            }
            .padding(20)
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .task { await load() }
        .onDisappear { audio.stop() }
        .sheet(isPresented: $showSystemDict) { SystemDictionary(term: word).ignoresSafeArea() }
    }

    // MARK: 头部：词 + 音节 + 词缀

    private var header: some View {
        let syl = AppData.shared.hyphenator?.syllables(word)
        let parts = Affixes.split(word)
        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(word).font(.system(size: 32, weight: .bold, design: .serif))
                if let syl, syl.count > 1 {
                    Text(syl.joined(separator: "·")).font(.title3).foregroundStyle(.secondary)
                }
            }
            HStack(spacing: 8) {
                if let ph = entry?.phonetic, !ph.isEmpty {
                    Text(ph).font(.callout).foregroundStyle(.secondary)
                } else if !dictDone {
                    Text("查询音标…").font(.caption).foregroundStyle(.tertiary)
                }
                if let pos = entry?.partOfSpeech, !pos.isEmpty { Tag(pos) }
            }
            if !parts.pre.isEmpty || !parts.suf.isEmpty {
                HStack(spacing: 2) {
                    if !parts.pre.isEmpty { affix(parts.pre + "-", .orange, "前缀") }
                    affix(parts.stem, .accentColor, "词干")
                    if !parts.suf.isEmpty { affix("-" + parts.suf, .purple, "后缀") }
                }
            }
        }
    }

    private func affix(_ t: String, _ c: Color, _ label: String) -> some View {
        VStack(spacing: 1) {
            Text(t).font(.callout.weight(.semibold)).foregroundStyle(c)
            Text(label).font(.caption2).foregroundStyle(.secondary)
        }
        .padding(.horizontal, 8).padding(.vertical, 4)
        .background(c.opacity(0.1), in: RoundedRectangle(cornerRadius: 6))
    }

    private var speakRow: some View {
        HStack(spacing: 10) {
            ForEach([1.0, 0.75, 0.5], id: \.self) { r in
                Button {
                    audio.play(word, mp3: entry?.audioURL, rate: r)
                } label: {
                    Label(r == 1 ? "发音" : String(format: "%g×", r), systemImage: r == 1 ? "speaker.wave.2.fill" : "tortoise.fill")
                        .font(.subheadline)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
            if case .loading(let w) = audio.state, w == word { ProgressView().controlSize(.small) }
        }
    }

    // MARK: 释义

    private var meaningBlock: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let meaning {
                Text(meaning).font(.title3)
            } else if meaningFailed {
                Button("中文释义获取失败，点此重试") { Task { await loadMeaning() } }.font(.callout)
            } else {
                Text("查询中文释义…").font(.callout).foregroundStyle(.secondary)
            }
            if let def = entry?.definition, !def.isEmpty {
                Text(def).font(.callout).foregroundStyle(.secondary)
            } else if dictDone && entry == nil {
                Text("词典里没查到英文释义").font(.caption).foregroundStyle(.tertiary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12))
    }

    /// 修 #24：语境用纯文本 + 加粗，不再拼 HTML
    private var contextBlock: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("语境").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            Text(contextText).font(.callout)
            if let translation { Text(translation).font(.footnote).foregroundStyle(.secondary) }
            if let t = selection.bookTitle { Text("——《\(t)》").font(.caption2).foregroundStyle(.tertiary) }
        }
    }

    private var contextText: AttributedString {
        let ns = selection.sentence as NSString
        guard selection.range.location + selection.range.length <= ns.length else { return AttributedString(selection.sentence) }
        var a = AttributedString(ns.substring(to: selection.range.location))
        var w = AttributedString(ns.substring(with: selection.range))
        w.font = .callout.bold()
        w.foregroundColor = .accentColor
        a += w
        a += AttributedString(ns.substring(from: selection.range.location + selection.range.length))
        return a
    }

    private var actions: some View {
        HStack(spacing: 10) {
            Button {
                if saved {
                    StudyService.removeVocab(word, context)
                } else {
                    StudyService.addVocab(word, meaning: meaning ?? "", sentence: selection.sentence,
                                          book: selection.bookTitle, context)
                    UINotificationFeedbackGenerator().notificationOccurred(.success)
                }
            } label: {
                Label(saved ? "已在生词本" : "加入生词本", systemImage: saved ? "bookmark.fill" : "bookmark")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .tint(saved ? .green : .accentColor)

            Button { showSystemDict = true } label: { Image(systemName: "character.book.closed") }
                .buttonStyle(.bordered)
                .accessibilityLabel("系统词典")
            Button { UIPasteboard.general.string = word; AppRouter.shared.show("已复制") } label: { Image(systemName: "doc.on.doc") }
                .buttonStyle(.bordered)
                .accessibilityLabel("复制")
        }
        .controlSize(.large)
    }

    // MARK: 加载

    private func load() async {
        async let m: Void = loadMeaning()
        entry = await DictionaryService.shared.lookup(word)
        dictDone = true
        _ = await m
    }

    private func loadMeaning() async {
        meaningFailed = false
        if let m = AppData.shared.lexicon.lookup(word) { meaning = m; return }
        do { meaning = try await translator.translate(word) } catch { meaningFailed = true }
    }
}

/// iOS 自带词典（「查询」那个界面，可装牛津英汉等词典）
struct SystemDictionary: UIViewControllerRepresentable {
    let term: String
    func makeUIViewController(context: Context) -> UIReferenceLibraryViewController {
        UIReferenceLibraryViewController(term: term)
    }
    func updateUIViewController(_ vc: UIReferenceLibraryViewController, context: Context) {}
}
