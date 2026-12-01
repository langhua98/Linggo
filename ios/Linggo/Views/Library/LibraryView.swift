import SwiftUI
import SwiftData
import UniformTypeIdentifiers
import LinggoCore

struct LibraryView: View {
    @EnvironmentObject private var store: BookStore
    @Environment(\.modelContext) private var context
    @Query(sort: \ReadingProgress.updatedAt, order: .reverse) private var recent: [ReadingProgress]
    @Query(sort: \ShelfBook.addedAt, order: .reverse) private var shelf: [ShelfBook]

    @State private var filter = "all"
    @State private var query = ""
    @State private var detail: BookMeta?
    @State private var showBrowse = false
    @State private var importing = false
    @State private var articles: [WikipediaService.Article] = []
    @State private var loadingArticle: String?

    private let data = AppData.shared
    private let levelNames = ["入门", "中级", "进阶"]

    private var shelfBooks: [BookMeta] { shelf.compactMap(\.book) }

    private func matches(_ b: BookMeta) -> Bool {
        if filter == "all" { return true }
        if filter.hasPrefix("lv-") { return b.level.map { "lv-\($0)" == filter } ?? false }
        return b.categories.contains(filter)
    }

    private func levelBooks(_ lv: Int) -> [BookMeta] {
        data.builtinBooks.filter { $0.level == lv && matches($0) }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                if query.trimmingCharacters(in: .whitespaces).isEmpty {
                    browseContent
                } else {
                    searchContent
                }
            }
            .navigationTitle("Linggo")
            .searchable(text: $query, prompt: "搜索书名或作者")
            .toolbar {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button { importing = true } label: { Image(systemName: "doc.badge.plus") }
                        .accessibilityLabel("导入 TXT")
                    Button { showBrowse = true } label: { Image(systemName: "globe") }
                        .accessibilityLabel("浏览更多书")
                }
            }
            .navigationDestination(isPresented: $showBrowse) { BrowseView(initialQuery: query) }
            .sheet(item: $detail) { BookDetailView(book: $0) }
            .fileImporter(isPresented: $importing, allowedContentTypes: [.plainText, .text]) { result in
                if case .success(let url) = result {
                    Task { await BookOpener.openLocal(url: url, context: context) }
                }
            }
            .task {
                if articles.isEmpty { articles = await WikipediaService.randomArticles() }
            }
        }
    }

    // MARK: 浏览

    @ViewBuilder private var browseContent: some View {
        VStack(alignment: .leading, spacing: 22) {
            ChipBar(items: categoryLabels, selection: $filter)
                .padding(.top, 4)

            let continuing = recent.prefix(10).compactMap { p -> (BookMeta, Int)? in
                guard let b = p.book, matches(b) || filter == "all" else { return nil }
                return (b, p.percent)
            }
            if filter == "all" && !continuing.isEmpty {
                SectionHeader(title: "继续阅读")
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(alignment: .top, spacing: 14) {
                        ForEach(continuing, id: \.0.url) { b, pct in
                            Button { Task { await BookOpener.open(b) } } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    BookCard(book: b)
                                    ProgressView(value: Double(pct), total: 100).frame(width: 104)
                                    Text("已读 \(pct)%").font(.caption2).foregroundStyle(.secondary)
                                }
                            }
                            .buttonStyle(.plain)
                            .contextMenu { bookMenu(b) }
                        }
                    }
                    .padding(.horizontal)
                }
            }

            // 修 #19：我的书架同样参与分类筛选，空状态把所有分区都算进去
            let mine = shelfBooks.filter(matches)
            if !mine.isEmpty {
                SectionHeader(title: "我的书架", trailing: "\(mine.count) 本")
                bookRow(mine, removable: true)
            }

            ForEach(0..<3, id: \.self) { lv in
                let books = levelBooks(lv)
                if !books.isEmpty {
                    SectionHeader(title: levelNames[lv], trailing: "\(books.count) 本")
                    bookRow(books)
                }
            }

            if filter == "all" && !articles.isEmpty {
                SectionHeader(title: "每日英语", trailing: "Simple Wikipedia")
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 12) {
                        ForEach(articles) { a in articleCard(a) }
                    }
                    .padding(.horizontal)
                }
            }

            let anyVisible = !mine.isEmpty || (0..<3).contains { !levelBooks($0).isEmpty }
            if !anyVisible {
                ContentUnavailableView("没有找到相关书籍", systemImage: "books.vertical",
                                       description: Text("换个分类，或点右上角的地球去 Gutenberg 全库找找"))
                    .padding(.top, 40)
            }

            Button { showBrowse = true } label: {
                Label("浏览离线目录、Standard Ebooks 和 Gutenberg 7 万本", systemImage: "magnifyingglass")
                    .font(.subheadline.weight(.medium))
                    .frame(maxWidth: .infinity)
                    .padding()
                    .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12))
            }
            .padding(.horizontal)
            .padding(.bottom, 80)
        }
    }

    private func bookRow(_ books: [BookMeta], removable: Bool = false) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(alignment: .top, spacing: 14) {
                ForEach(books) { b in
                    Button { detail = b } label: { BookCard(book: b) }
                        .buttonStyle(.plain)
                        .contextMenu {
                            bookMenu(b)
                            if removable {
                                Button(role: .destructive) { removeFromShelf(b) } label: { Label("从书架移除", systemImage: "trash") }
                            }
                        }
                }
            }
            .padding(.horizontal)
        }
    }

    @ViewBuilder private func bookMenu(_ b: BookMeta) -> some View {
        Button { Task { await BookOpener.open(b) } } label: { Label("开始阅读", systemImage: "book") }
        Button { detail = b } label: { Label("详情", systemImage: "info.circle") }
        if store.isCached(b) {
            Button(role: .destructive) { store.delete(b.url) } label: { Label("删除已下载的正文", systemImage: "arrow.down.circle.dotted") }
        }
    }

    private func removeFromShelf(_ b: BookMeta) {
        for s in shelf where s.url == b.url { context.delete(s) }
        try? context.save()
    }

    private func articleCard(_ a: WikipediaService.Article) -> some View {
        Button {
            loadingArticle = a.id
            Task {
                await BookOpener.open(a.book)
                loadingArticle = nil
            }
        } label: {
            ZStack(alignment: .bottomLeading) {
                LinearGradient(colors: [Color(hex: "#0f3460"), Color(hex: "#533483")], startPoint: .topLeading, endPoint: .bottomTrailing)
                if let img = a.image {
                    AsyncImage(url: img) { $0.resizable().scaledToFill() } placeholder: { Color.clear }
                }
                LinearGradient(colors: [.clear, .black.opacity(0.75)], startPoint: .top, endPoint: .bottom)
                VStack(alignment: .leading, spacing: 4) {
                    Text(a.title).font(.headline).lineLimit(2)
                    Text(a.extract).font(.caption).lineLimit(2).opacity(0.85)
                }
                .foregroundStyle(.white)
                .padding(10)
                if loadingArticle == a.id {
                    ProgressView().tint(.white).frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .frame(width: 220, height: 140)
            .clipShape(RoundedRectangle(cornerRadius: 12))
        }
        .buttonStyle(.plain)
    }

    // MARK: 搜索

    @ViewBuilder private var searchContent: some View {
        let pool = shelfBooks + data.builtinBooks + data.catalog + data.seBooks
        let results = BookSearch.search(pool, query: query)
        LazyVStack(alignment: .leading, spacing: 0) {
            ForEach(results) { b in
                Button { detail = b } label: { SearchRow(book: b) }
                    .buttonStyle(.plain)
                Divider().padding(.leading, 84)
            }
            Button { showBrowse = true } label: {
                Label("在 Gutenberg 7 万本里搜「\(query)」", systemImage: "globe")
                    .frame(maxWidth: .infinity)
                    .padding()
            }
        }
        .padding(.bottom, 80)
    }
}

struct SearchRow: View {
    let book: BookMeta
    var body: some View {
        HStack(spacing: 14) {
            BookCover(book: book, width: 54)
            VStack(alignment: .leading, spacing: 3) {
                Text(book.title).font(.subheadline.weight(.semibold)).lineLimit(2)
                Text(book.author + (book.year.map { " · \($0)" } ?? "")).font(.caption).foregroundStyle(.secondary)
                HStack(spacing: 4) {
                    if let lv = book.level, book.source == .gutenberg, AppData.shared.builtinBooks.contains(where: { $0.url == book.url }) {
                        Tag(["入门", "中级", "进阶"][min(lv, 2)])
                    }
                    if book.source == .standardEbooks { Tag("Standard Ebooks") }
                    ForEach(book.categories.prefix(2), id: \.self) { Tag(categoryName($0)) }
                }
            }
            Spacer()
        }
        .padding(.horizontal)
        .padding(.vertical, 8)
        .contentShape(Rectangle())
    }
}

struct Tag: View {
    let text: String
    init(_ t: String) { text = t }
    var body: some View {
        Text(text).font(.caption2).padding(.horizontal, 6).padding(.vertical, 2)
            .background(Color.accentColor.opacity(0.12), in: Capsule())
            .foregroundStyle(Color.accentColor)
    }
}
