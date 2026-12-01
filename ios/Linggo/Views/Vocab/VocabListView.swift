import SwiftUI
import SwiftData
import UniformTypeIdentifiers
import LinggoCore

/// 生词本：搜索、左滑删除、复习、导出（TXT / CSV / JSON）、导入网页版导出的 JSON。
struct VocabListView: View {
    @Environment(\.modelContext) private var context
    @Query(sort: \VocabEntry.addedAt, order: .reverse) private var vocab: [VocabEntry]
    @EnvironmentObject private var settings: AppSettings

    @State private var query = ""
    @State private var selection: WordSelection?
    @State private var reviewing = false
    @State private var shareURL: URL?
    @State private var importing = false

    private var filtered: [VocabEntry] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return vocab }
        return vocab.filter { $0.word.contains(q) || $0.meaning.contains(q) }
    }

    var body: some View {
        NavigationStack {
            List {
                if !vocab.isEmpty {
                    Button { reviewing = true } label: {
                        Label("复习生词（每轮 \(settings.flashcardSize) 个）", systemImage: "rectangle.on.rectangle.angled")
                            .font(.headline)
                    }
                }
                ForEach(filtered) { v in
                    Button { selection = selectionFor(v) } label: { row(v) }
                        .buttonStyle(.plain)
                }
                .onDelete { idx in
                    for i in idx { context.delete(filtered[i]) }
                    try? context.save()
                }
            }
            .overlay {
                if vocab.isEmpty {
                    ContentUnavailableView("生词本是空的", systemImage: "bookmark",
                                           description: Text("阅读时点一个词，在单词卡里点「加入生词本」。"))
                } else if filtered.isEmpty {
                    ContentUnavailableView.search(text: query)
                }
            }
            .searchable(text: $query, prompt: "搜索单词或释义")
            .navigationTitle("生词本 · \(vocab.count)")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Section("导出") {
                            Button("文本（TXT）") { export(.txt) }
                            Button("表格（CSV，可导入 Anki）") { export(.csv) }
                            Button("备份（JSON）") { export(.json) }
                        }
                        Button { importing = true } label: { Label("导入 JSON（网页版导出的也行）", systemImage: "square.and.arrow.down") }
                    } label: { Image(systemName: "ellipsis.circle") }
                }
            }
            .sheet(item: $selection) { WordSheet(selection: $0) }
            .fullScreenCover(isPresented: $reviewing) {
                FlashcardView(deck: "book", name: "生词本", size: settings.flashcardSize)
            }
            .sheet(item: Binding(get: { shareURL.map(ShareItem.init) }, set: { if $0 == nil { shareURL = nil } })) { item in
                ActivitySheet(items: [item.url]).presentationDetents([.medium, .large])
            }
            .fileImporter(isPresented: $importing, allowedContentTypes: [.json, .plainText]) { r in
                if case .success(let url) = r { importJSON(url) }
            }
        }
    }

    private func row(_ v: VocabEntry) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline) {
                Text(v.word).font(.headline)
                Text(v.meaning).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
            }
            if !v.sentence.isEmpty {
                Text(v.sentence).font(.caption).foregroundStyle(.tertiary).lineLimit(2)
            }
        }
        .padding(.vertical, 2)
        .contentShape(Rectangle())
    }

    private func selectionFor(_ v: VocabEntry) -> WordSelection {
        let s = v.sentence.isEmpty ? v.word : v.sentence
        let tok = Tokenizer.words(in: s).first { $0.word == v.word }
        let r = tok?.range ?? (s as NSString).range(of: v.word, options: .caseInsensitive)
        return WordSelection(word: v.word, display: v.word, sentence: s, sentenceIndex: -1,
                             range: r.location == NSNotFound ? NSRange(location: 0, length: 0) : r, bookTitle: v.bookTitle)
    }

    // MARK: 导出 / 导入

    enum Format { case txt, csv, json }

    private func export(_ f: Format) {
        let items = vocab.sorted { $0.addedAt < $1.addedAt }
        let name: String
        let data: Data
        switch f {
        case .txt:
            name = "linggo-vocab.txt"
            data = Data(items.map { "\($0.word)\t\($0.meaning)" }.joined(separator: "\n").utf8)
        case .csv:
            name = "linggo-vocab.csv"
            func q(_ s: String) -> String { "\"" + s.replacingOccurrences(of: "\"", with: "\"\"") + "\"" }
            let lines = ["word,meaning,sentence,book"] + items.map { [q($0.word), q($0.meaning), q($0.sentence), q($0.bookTitle ?? "")].joined(separator: ",") }
            data = Data(("\u{FEFF}" + lines.joined(separator: "\n")).utf8)
        case .json:
            name = "linggo-vocab.json"
            let arr = items.map { ["word": $0.word, "meaning": $0.meaning, "sent": $0.sentence,
                                   "book": $0.bookTitle ?? "", "time": Int($0.addedAt.timeIntervalSince1970 * 1000)] as [String: Any] }
            data = (try? JSONSerialization.data(withJSONObject: arr, options: [.prettyPrinted])) ?? Data()
        }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(name)
        do {
            try data.write(to: url)
            shareURL = url
        } catch {
            AppRouter.shared.show("导出失败")
        }
    }

    /// 兼容网页版的 [{word, meaning, sent, time}]
    private func importJSON(_ url: URL) {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        guard let data = try? Data(contentsOf: url),
              let arr = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            AppRouter.shared.show("文件格式不对，需要 JSON 数组")
            return
        }
        var existing = Set(vocab.map(\.word))
        var added = 0
        for o in arr {
            guard let w = (o["word"] as? String)?.lowercased().trimmingCharacters(in: .whitespaces), w.count >= 2,
                  !existing.contains(w) else { continue }
            let time = (o["time"] as? Double).map { Date(timeIntervalSince1970: $0 > 1e11 ? $0 / 1000 : $0) } ?? .now
            context.insert(VocabEntry(word: w, meaning: o["meaning"] as? String ?? "", sentence: o["sent"] as? String ?? "",
                                      bookTitle: (o["book"] as? String).flatMap { $0.isEmpty ? nil : $0 }, addedAt: time))
            existing.insert(w)
            added += 1
        }
        try? context.save()
        AppRouter.shared.show(added > 0 ? "导入了 \(added) 个新词" : "没有新词（都已经在生词本里了）")
    }
}

struct ShareItem: Identifiable {
    let url: URL
    var id: String { url.absoluteString }
}

struct ActivitySheet: UIViewControllerRepresentable {
    let items: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }
    func updateUIViewController(_ vc: UIActivityViewController, context: Context) {}
}
