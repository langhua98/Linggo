import SwiftUI
import SwiftData
import UniformTypeIdentifiers
import LinggoCore

/// 「背单词」页：生词本复习 + 词书列表（新词 / 待复习 / 已掌握），自备词书导入。
struct DeckPanelView: View {
    @EnvironmentObject private var settings: AppSettings
    @Environment(\.modelContext) private var context
    @Query(sort: \UserDeck.addedAt) private var userDecks: [UserDeck]
    @Query private var vocab: [VocabEntry]
    @Query private var allCards: [ReviewCard]

    struct Launch: Identifiable { let deck: String; let name: String; let size: Int; var id: String { deck } }

    @State private var launch: Launch?
    @State private var stats: [String: DeckStats] = [:]
    @State private var importing = false
    @State private var importError: String?
    @State private var resetTarget: (id: String, name: String)?

    private var decks: [(id: String, name: String, subtitle: String)] {
        AppData.builtinDecks.map { ($0.id, $0.name, $0.subtitle) } +
            userDecks.map { ("user:" + $0.id, $0.name, "自备词书 · \($0.count) 词") }
    }

    private var bookStats: DeckStats {
        let status = Dictionary(allCards.filter { $0.deck == "book" }.map { ($0.word, $0.status) }, uniquingKeysWith: { a, _ in a })
        return DeckStats.compute(words: vocab.map(\.word), status: status, now: .now)
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack(spacing: 16) {
                        streakBadge
                        VStack(alignment: .leading, spacing: 4) {
                            Text(settings.currentStreak > 0 ? "已连续学习 \(settings.currentStreak) 天" : "今天还没开始")
                                .font(.headline)
                            Text("每轮 \(settings.deckSessionSize) 个词 · FSRS 智能排期").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 4)
                    Stepper("每轮词数：\(settings.deckSessionSize)", value: $settings.deckSessionSize, in: 6...60, step: 6)
                }

                Section("生词本") {
                    let s = bookStats
                    deckRow(id: "book", name: "我的生词", subtitle: "阅读时收藏的 \(vocab.count) 个词", stats: s)
                        .disabled(vocab.isEmpty)
                }

                Section("词书") {
                    ForEach(decks, id: \.id) { d in
                        deckRow(id: d.id, name: d.name, subtitle: d.subtitle, stats: stats[d.id])
                            .swipeActions {
                                if d.id.hasPrefix("user:") {
                                    Button(role: .destructive) { deleteUserDeck(d.id) } label: { Label("删除", systemImage: "trash") }
                                }
                                Button { resetTarget = (d.id, d.name) } label: { Label("重置进度", systemImage: "arrow.counterclockwise") }
                                    .tint(.orange)
                            }
                    }
                    Button { importing = true } label: {
                        Label("导入自备词书（JSON / CSV / TXT）", systemImage: "square.and.arrow.down")
                    }
                }
            }
            .navigationTitle("背单词")
            .task(id: allCards.count + userDecks.count) { await computeStats() }
            .fullScreenCover(item: $launch) { l in
                FlashcardView(deck: l.deck, name: l.name, size: l.size)
            }
            .fileImporter(isPresented: $importing, allowedContentTypes: [.json, .commaSeparatedText, .plainText, .text]) { result in
                if case .success(let url) = result { importDeck(url) }
            }
            .alert("导入失败", isPresented: Binding(get: { importError != nil }, set: { if !$0 { importError = nil } })) {
                Button("好") {}
            } message: { Text(importError ?? "") }
            .confirmationDialog("重置「\(resetTarget?.name ?? "")」的学习进度？", isPresented: Binding(get: { resetTarget != nil }, set: { if !$0 { resetTarget = nil } }), titleVisibility: .visible) {
                Button("重置", role: .destructive) {
                    if let t = resetTarget {
                        StudyService.deleteDeckProgress(t.id, context)
                        StudyService.deleteDeckProgress("roots:" + t.id, context)
                    }
                    resetTarget = nil
                }
            } message: { Text("所有词会变回新词，不能撤销。") }
        }
    }

    private var streakBadge: some View {
        ZStack {
            Circle().fill(Color.orange.opacity(0.15)).frame(width: 52, height: 52)
            VStack(spacing: 0) {
                Image(systemName: "flame.fill").foregroundStyle(.orange)
                Text("\(settings.currentStreak)").font(.caption.weight(.bold))
            }
        }
    }

    private func deckRow(id: String, name: String, subtitle: String, stats s: DeckStats?) -> some View {
        Button {
            launch = Launch(deck: id, name: name, size: settings.deckSessionSize)
        } label: {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(name).font(.headline).foregroundStyle(.primary)
                        Text(subtitle).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if let s, s.due > 0 {
                        Text("\(s.due) 待复习").font(.caption.weight(.semibold))
                            .padding(.horizontal, 8).padding(.vertical, 3)
                            .background(Color.red.opacity(0.12), in: Capsule()).foregroundStyle(.red)
                    }
                    Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
                }
                if let s {
                    ProgressView(value: Double(s.mastered), total: Double(max(1, s.total))).tint(.green)
                    HStack(spacing: 12) {
                        Text("新词 \(s.new)")
                        Text("学习中 \(s.learning)")
                        Text("已掌握 \(s.mastered)（\(s.masteredPercent)%）")
                    }
                    .font(.caption2).foregroundStyle(.secondary)
                } else {
                    ProgressView().controlSize(.small)
                }
            }
            .padding(.vertical, 4)
        }
    }

    /// 词表在后台解析（词霸一 7424 词），统计在主线程算
    private func computeStats() async {
        let ids = decks.map(\.id)
        let lists = await Task.detached(priority: .utility) { () -> [String: [String]] in
            var out: [String: [String]] = [:]
            for id in ids { out[id] = AppData.shared.words(for: id).map(\.w) }
            return out
        }.value
        var bucket: [String: [String: CardStatus]] = [:]
        for c in allCards { bucket[c.deck, default: [:]][c.word] = c.status }
        var res: [String: DeckStats] = [:]
        for id in ids {
            res[id] = DeckStats.compute(words: lists[id] ?? [], status: bucket[id] ?? [:], now: .now)
        }
        stats = res
    }

    private func importDeck(_ url: URL) {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        guard let data = try? Data(contentsOf: url) else { importError = "读取文件失败"; return }
        let text = String(data: data, encoding: .utf8) ?? String(decoding: data, as: UTF8.self)
        do {
            let words = try DeckParser.parse(text)
            let id = UUID().uuidString.prefix(8).lowercased()
            try DeckStore.save(id: String(id), words: words)
            context.insert(UserDeck(id: String(id), name: url.deletingPathExtension().lastPathComponent, count: words.count))
            try? context.save()
            AppRouter.shared.show("已导入 \(words.count) 个词")
        } catch {
            importError = error.localizedDescription
        }
    }

    private func deleteUserDeck(_ deck: String) {
        let id = String(deck.dropFirst(5))
        DeckStore.delete(id: id)
        AppData.shared.invalidateDeck(deck)
        StudyService.deleteDeckProgress(deck, context)
        for d in userDecks where d.id == id { context.delete(d) }
        try? context.save()
    }
}
