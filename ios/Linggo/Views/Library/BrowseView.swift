import SwiftUI
import SwiftData
import LinggoCore

/// 浏览/搜索：离线目录（103 本 Gutenberg + 94 本 Standard Ebooks）即时出结果，
/// 有关键词或选了分类时再查 Gutendex（Gutenberg 7 万本全库），结果追加在后面。
struct BrowseView: View {
    var initialQuery = ""
    @Environment(\.modelContext) private var context
    @Query private var shelf: [ShelfBook]

    @State private var query = ""
    @State private var filter = "all"
    @State private var online: [BookMeta] = []
    @State private var searching = false
    @State private var detail: BookMeta?
    @State private var seq = 0

    private let data = AppData.shared
    private let filters: [(String, String)] = categoryLabels.filter { !$0.0.hasPrefix("lv-") }

    private var local: [BookMeta] {
        var pool = data.catalog + data.seBooks
        if filter != "all" { pool = pool.filter { $0.categories.contains(filter) } }
        let q = query.trimmingCharacters(in: .whitespaces)
        if q.isEmpty { return pool }
        return BookSearch.search(pool, query: q, limit: 200)
    }

    var body: some View {
        let localBooks = local
        let localIDs = Set(localBooks.compactMap(\.gutenbergID))
        let extra = online.filter { $0.gutenbergID.map { !localIDs.contains($0) } ?? true }
        List {
            Section {
                ChipBar(items: filters, selection: $filter)
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
            }
            Section(localBooks.isEmpty ? "" : "离线目录 · \(localBooks.count) 本") {
                ForEach(localBooks) { row($0) }
            }
            if searching {
                HStack { ProgressView(); Text(query.isEmpty ? "正在加载「\(categoryName(filter))」分类的在线书目…" : "正在搜索 Gutenberg 7 万本全库…").font(.footnote).foregroundStyle(.secondary) }
            }
            if !extra.isEmpty {
                Section("Gutenberg 在线 · \(extra.count) 本") {
                    ForEach(extra) { row($0) }
                }
            }
            if localBooks.isEmpty && extra.isEmpty && !searching {
                ContentUnavailableView.search(text: query)
            }
        }
        .listStyle(.plain)
        .navigationTitle("浏览书目")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "书名、作者")
        .onAppear { if query.isEmpty { query = initialQuery } }
        .task(id: "\(query)|\(filter)") { await searchOnline() }
        .sheet(item: $detail) { BookDetailView(book: $0) }
    }

    private func row(_ b: BookMeta) -> some View {
        let owned = shelf.contains { $0.url == b.url } || data.builtinBooks.contains { $0.url == b.url }
        return HStack {
            Button { detail = b } label: { SearchRow(book: b) }
                .buttonStyle(.plain)
            Button {
                context.insert(ShelfBook(book: b))
                try? context.save()
            } label: {
                Image(systemName: owned ? "checkmark" : "plus.circle")
                    .font(.title3)
            }
            .buttonStyle(.borderless)
            .disabled(owned)
            .accessibilityLabel(owned ? "已在书架" : "加入书架")
        }
        .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 16))
    }

    private func searchOnline() async {
        let q = query.trimmingCharacters(in: .whitespaces)
        let topic = filter == "all" ? nil : GutendexService.topics[filter]
        seq += 1
        let my = seq
        guard !q.isEmpty || topic != nil else { online = []; searching = false; return }
        // 打字防抖
        try? await Task.sleep(for: .milliseconds(400))
        guard !Task.isCancelled, my == seq else { return }
        searching = true
        let res = await GutendexService.search(query: q, topic: topic)
        guard my == seq else { return }
        online = res
        searching = false
    }
}
