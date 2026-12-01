import SwiftUI
import LinggoCore

extension Color {
    init(hex: String) {
        var s = hex.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("#") { s.removeFirst() }
        if s.count == 3 { s = s.map { "\($0)\($0)" }.joined() }
        let v = UInt64(s, radix: 16) ?? 0x667EEA
        self.init(red: Double((v >> 16) & 0xFF) / 255, green: Double((v >> 8) & 0xFF) / 255, blue: Double(v & 0xFF) / 255)
    }
}

let categoryLabels: [(String, String)] = [
    ("all", "全部"), ("lv-0", "入门"), ("lv-1", "中级"), ("lv-2", "进阶"),
    ("classic", "经典"), ("mystery", "推理"), ("adventure", "冒险"), ("scifi", "科幻"), ("horror", "恐怖"), ("short", "短篇"),
]

func categoryName(_ c: String) -> String { categoryLabels.first { $0.0 == c }?.1 ?? c }

/// 封面：有 ISBN / Gutenberg 编号就拉网络封面，拉不到用渐变色 + 书名兜底
struct BookCover: View {
    let book: BookMeta
    var width: CGFloat = 104
    var large = false

    private var coverURL: URL? {
        guard let u = book.coverURL else { return nil }
        return large ? URL(string: u.absoluteString.replacingOccurrences(of: "-M.jpg", with: "-L.jpg")) : u
    }

    var body: some View {
        let colors = (book.palette.count >= 2 ? book.palette : ["#667eea", "#764ba2"]).map(Color.init(hex:))
        ZStack {
            LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing)
            VStack(spacing: 6) {
                Text(book.title)
                    .font(.system(size: width * 0.12, weight: .bold, design: .serif))
                    .multilineTextAlignment(.center)
                    .lineLimit(4)
                Text(book.author.split(separator: " ").last.map(String.init) ?? "")
                    .font(.system(size: width * 0.09))
                    .opacity(0.8)
            }
            .foregroundStyle(.white)
            .shadow(radius: 2)
            .padding(8)
            if let url = coverURL {
                AsyncImage(url: url) { phase in
                    if case .success(let img) = phase {
                        // Open Library 查不到封面时返回 1×1 的占位图，太小的当没拿到
                        img.resizable().scaledToFill()
                    }
                }
            }
        }
        .frame(width: width, height: width * 1.5)
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .shadow(color: .black.opacity(0.15), radius: 4, y: 2)
    }
}

struct BookCard: View {
    let book: BookMeta
    @EnvironmentObject private var store: BookStore

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            BookCover(book: book)
                .overlay(alignment: .bottomTrailing) {
                    if store.isCached(book) {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.caption)
                            .foregroundStyle(.white, .green)
                            .padding(4)
                    }
                }
                .overlay(alignment: .bottom) {
                    if let p = store.progress[book.url] {
                        ProgressView(value: p)
                            .tint(.white)
                            .padding(6)
                            .background(.black.opacity(0.35))
                    }
                }
            Text(book.title)
                .font(.footnote.weight(.semibold))
                .lineLimit(2)
                .frame(width: 104, alignment: .leading)
            Text(book.author)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .frame(width: 104, alignment: .leading)
        }
    }
}

struct ChipBar: View {
    let items: [(String, String)]
    @Binding var selection: String

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(items, id: \.0) { item in
                    Button {
                        selection = item.0
                    } label: {
                        Text(item.1)
                            .font(.subheadline.weight(selection == item.0 ? .semibold : .regular))
                            .padding(.horizontal, 14).padding(.vertical, 7)
                            .background(selection == item.0 ? Color.accentColor : Color(.secondarySystemBackground), in: Capsule())
                            .foregroundStyle(selection == item.0 ? .white : .primary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal)
        }
    }
}

struct SectionHeader: View {
    let title: String
    var trailing: String?
    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title).font(.title3.weight(.bold))
            Spacer()
            if let trailing { Text(trailing).font(.caption).foregroundStyle(.secondary) }
        }
        .padding(.horizontal)
    }
}

/// 背面已过的间隔「10分钟」「3天」
struct IntervalLabel: View {
    let seconds: TimeInterval
    var body: some View { Text(formatInterval(seconds)).font(.caption2).opacity(0.85) }
}
