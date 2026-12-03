import SwiftUI
import SwiftData
import LinggoCore

/// 书的详情：封面、简介（英文 + 系统翻译的中文）、开始阅读 / 加入书架。
/// 打开时就在后台预下载正文，点「开始阅读」基本秒开。
struct BookDetailView: View {
    let book: BookMeta
    @EnvironmentObject private var store: BookStore
    @EnvironmentObject private var translation: TranslationService
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Query private var shelf: [ShelfBook]

    @State private var summary: String?
    @State private var summaryZh: String?
    @State private var thumbnail: URL?
    @State private var prefetchFailed = false

    private var owned: Bool {
        AppData.shared.builtinBooks.contains { $0.url == book.url } || shelf.contains { $0.url == book.url }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 18) {
                    ZStack {
                        if let thumbnail, book.coverURL == nil {
                            AsyncImage(url: thumbnail) { $0.resizable().scaledToFill() } placeholder: { BookCover(book: book, width: 150, large: true) }
                                .frame(width: 150, height: 225).clipShape(RoundedRectangle(cornerRadius: 10))
                        } else {
                            BookCover(book: book, width: 150, large: true)
                        }
                    }
                    .padding(.top, 8)

                    VStack(spacing: 6) {
                        Text(book.title).font(.title2.weight(.bold)).multilineTextAlignment(.center)
                        Text(book.author + (book.year.map { " · \($0)" } ?? "")).foregroundStyle(.secondary)
                        HStack { ForEach(book.categories, id: \.self) { Tag(categoryName($0)) } }
                    }

                    status

                    HStack(spacing: 12) {
                        Button {
                            dismiss()
                            Task { await BookOpener.open(book) }
                        } label: {
                            Label("开始阅读", systemImage: "book.fill").frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.large)

                        if !owned {
                            Button {
                                context.insert(ShelfBook(book: book))
                                try? context.save()
                                AppRouter.shared.show("已加入书架")
                            } label: {
                                Label("加入书架", systemImage: "plus").frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.large)
                        }
                    }
                    .padding(.horizontal)

                    VStack(alignment: .leading, spacing: 10) {
                        Text("简介").font(.headline)
                        Text(summary ?? "加载简介中…").font(.callout).foregroundStyle(.secondary)
                        if let summaryZh {
                            Text(summaryZh).font(.callout)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding()
                    .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12))
                    .padding(.horizontal)
                }
                .padding(.bottom, 30)
            }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("关闭") { dismiss() }
                }
            }
        }
        .presentationDetents([.large])
        .task { await loadSummary() }
        .task { await prefetch() }
    }

    @ViewBuilder private var status: some View {
        if store.isCached(book) {
            Label("已下载，可离线阅读", systemImage: "checkmark.circle.fill")
                .font(.footnote).foregroundStyle(.green)
        } else if let p = store.progress[book.url] {
            VStack(spacing: 4) {
                ProgressView(value: p).frame(width: 200)
                Text(p > 0 ? "下载中 \(Int(p * 100))%" : "连接中…").font(.caption).foregroundStyle(.secondary)
            }
        } else if prefetchFailed {
            Label("预下载失败，点开始阅读会再试一次", systemImage: "exclamationmark.triangle")
                .font(.footnote).foregroundStyle(.orange)
        }
    }

    private func prefetch() async {
        guard !store.isCached(book), book.source != .local else { return }
        do { _ = try await store.text(for: book) } catch { prefetchFailed = true }
    }

    private func loadSummary() async {
        guard book.source != .local else { summary = "本地导入的文本。"; return }
        if let s = await WikipediaService.summary(for: book.title) {
            summary = s.text
            thumbnail = s.thumbnail
            summaryZh = try? await translation.translate(s.text)
        } else {
            summary = "暂无简介。"
        }
    }
}
