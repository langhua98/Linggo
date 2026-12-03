import Foundation
import SwiftData
import LinggoCore

/// 「打开一本书」：取正文（缓存或下载）→ 后台解析成段落/句子/章节 → 全屏打开阅读器。
/// 解析一次性做完再显示，彻底避免网页版「快速换书时上一本的段落混进新书」（#12）。
@MainActor
enum BookOpener {
    private static var opening: String?

    static func open(_ book: BookMeta) async {
        let router = AppRouter.shared
        if router.reading?.book.url == book.url { return }
        // 同一本书正在被打开（连点两下）就不重复
        if opening == book.url { return }
        opening = book.url
        defer { if opening == book.url { opening = nil } }
        do {
            let text = try await BookStore.shared.text(for: book)
            guard opening == book.url else { return }
            let doc = await Task.detached(priority: .userInitiated) { ReaderDocument(text: text) }.value
            guard opening == book.url else { return }
            if doc.sentences.isEmpty {
                router.show("这本书没有解析出正文")
                return
            }
            router.reading = ReaderSession(book: book, document: doc)
        } catch {
            if opening == book.url { router.show("加载失败，请检查网络后重试") }
        }
    }

    /// 本地 TXT（文件 App 里选的）
    static func openLocal(url: URL, context: ModelContext) async {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        guard let data = try? Data(contentsOf: url) else { AppRouter.shared.show("读取文件失败"); return }
        if data.count > 50 * 1024 * 1024 { AppRouter.shared.show("文件过大，请选 50MB 以内的 TXT"); return }
        let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) ?? String(decoding: data, as: UTF8.self)
        let title = url.deletingPathExtension().lastPathComponent
        let book = BookMeta(title: title, author: "本地文件", url: "local://\(UUID().uuidString)",
                            palette: ["#667eea", "#764ba2"], source: .local)
        do {
            try BookStore.shared.save(text, for: book.url)
            context.insert(ShelfBook(book: book))
            try? context.save()
            await open(book)
        } catch {
            AppRouter.shared.show("保存失败")
        }
    }
}
