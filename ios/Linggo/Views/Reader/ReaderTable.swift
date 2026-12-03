import SwiftUI
import UIKit
import LinggoCore

/// 阅读器排版参数（全局设置，#17）
struct ReaderStyle: Equatable {
    var fontSize: Double
    var lineHeight: Double
    var justified: Bool
    var palette: Palette
    var showTranslation: Bool
    var vocabMode: Bool

    /// 阅读配色：都避开纯黑纯白，护眼纸张色是默认
    enum Palette: Equatable {
        case paper, light, softDark
    }

    private static func rgb(_ hex: UInt32) -> UIColor {
        UIColor(red: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }

    var background: UIColor {
        switch palette {
        case .paper: return Self.rgb(0xF4ECD8)
        case .light: return Self.rgb(0xFAFAF7)
        case .softDark: return Self.rgb(0x22211F)
        }
    }
    var textColor: UIColor {
        switch palette {
        case .paper: return Self.rgb(0x3B3024)
        case .light: return Self.rgb(0x26262A)
        case .softDark: return Self.rgb(0xD6D0C4)
        }
    }
    var secondaryColor: UIColor {
        switch palette {
        case .paper: return Self.rgb(0x7F6E58)
        case .light: return Self.rgb(0x6E6E73)
        case .softDark: return Self.rgb(0x8F897E)
        }
    }
    /// 朗读高亮色：只给字上色 + 下划线，不铺整块底色
    var accent: UIColor {
        switch palette {
        case .paper: return Self.rgb(0xB0571A)
        case .light: return Self.rgb(0x1E6FD9)
        case .softDark: return Self.rgb(0xE8A95B)
        }
    }
    /// 点中的词 / 对齐的中文
    var selectColor: UIColor {
        switch palette {
        case .paper: return Self.rgb(0x2F7D5B)
        case .light: return Self.rgb(0xC2410C)
        case .softDark: return Self.rgb(0x7FC8A9)
        }
    }
}

/// SwiftUI 包一层 UITableView：一段一行、按需渲染，几万段的大书也不卡（替代网页版 setTimeout 分块渲染，#12）。
struct ReaderTable: UIViewControllerRepresentable {
    @ObservedObject var model: ReaderModel
    var style: ReaderStyle
    var sentence: Int
    var wordRange: NSRange?
    var playing: Bool
    var onLongPress: (Int, Int) -> Void
    var onVisibleSentence: (Int) -> Void

    func makeUIViewController(context: Context) -> ReaderTableController {
        let c = ReaderTableController(model: model, style: style, sentence: sentence)
        c.onLongPress = onLongPress
        c.onVisibleSentence = onVisibleSentence
        return c
    }

    func updateUIViewController(_ c: ReaderTableController, context: Context) {
        c.onLongPress = onLongPress
        c.onVisibleSentence = onVisibleSentence
        c.playing = playing
        c.apply(style: style)
        c.update(sentence: sentence, word: wordRange, selection: model.selection)
        if let j = model.jump { c.handle(jump: j) }
    }
}

final class ParagraphCell: UITableViewCell {
    static let id = "p"
    // 自建 TextKit 1 文本栈，换上会画圆角高亮的 layoutManager。
    // 顺序很重要：storage → layoutManager → container 全部连好之后再建 UITextView，
    // 否则 UITextView 拿不到 textStorage，正文整段空白（1.1.1 出过）。
    // layoutManager 对 storage 是弱引用，所以 storage 要自己强持有。
    private let storage: NSTextStorage
    let textView: UITextView
    private var top: NSLayoutConstraint!
    private var bottom: NSLayoutConstraint!

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        let storage = NSTextStorage()
        let lm = HighlightLayoutManager()
        storage.addLayoutManager(lm)
        let container = NSTextContainer(size: CGSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = true
        lm.addTextContainer(container)
        self.storage = storage
        self.textView = UITextView(frame: .zero, textContainer: container)
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        selectionStyle = .none
        backgroundColor = .clear
        textView.isEditable = false
        textView.isSelectable = false
        textView.isScrollEnabled = false
        textView.isUserInteractionEnabled = false
        textView.backgroundColor = .clear
        textView.textContainerInset = .zero
        textView.textContainer.lineFragmentPadding = 0
        textView.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(textView)
        top = textView.topAnchor.constraint(equalTo: contentView.topAnchor)
        bottom = contentView.bottomAnchor.constraint(equalTo: textView.bottomAnchor)
        NSLayoutConstraint.activate([
            top, bottom,
            textView.leadingAnchor.constraint(equalTo: contentView.layoutMarginsGuide.leadingAnchor, constant: 4),
            textView.trailingAnchor.constraint(equalTo: contentView.layoutMarginsGuide.trailingAnchor, constant: -4),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    func setSpacing(top t: CGFloat, bottom b: CGFloat) {
        top.constant = t
        bottom.constant = b
    }
}

extension NSAttributedString.Key {
    static let linggoSentenceHL = NSAttributedString.Key("linggo.hl.sentence")
    static let linggoWordHL = NSAttributedString.Key("linggo.hl.word")
    static let linggoSentence = NSAttributedString.Key("linggo.sentence")
    static let linggoTranslation = NSAttributedString.Key("linggo.translation")
}

final class ReaderTableController: UITableViewController {
    let model: ReaderModel
    private(set) var style: ReaderStyle
    private var sentence: Int
    private var word: NSRange?
    private var selection: WordSelection?
    var playing = false
    var onLongPress: ((Int, Int) -> Void)?
    var onVisibleSentence: ((Int) -> Void)?

    private var lastJump: UUID?
    private var userScrolledAt: Date = .distantPast
    private var didInitialScroll = false
    /// 每行的「句子 → 在本段文字里的起点」，点词和定位用
    private var sentenceStarts: [Int: [Int: Int]] = [:]

    private var doc: ReaderDocument { model.document }

    init(model: ReaderModel, style: ReaderStyle, sentence: Int) {
        self.model = model
        self.style = style
        self.sentence = sentence
        super.init(style: .plain)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        tableView.register(ParagraphCell.self, forCellReuseIdentifier: ParagraphCell.id)
        tableView.separatorStyle = .none
        tableView.rowHeight = UITableView.automaticDimension
        tableView.estimatedRowHeight = 120
        tableView.selfSizingInvalidation = .enabledIncludingConstraints
        tableView.backgroundColor = style.background
        tableView.contentInset.bottom = 40
        tableView.tableHeaderView = makeHeader()

        let tap = UITapGestureRecognizer(target: self, action: #selector(onTap(_:)))
        tableView.addGestureRecognizer(tap)
        let long = UILongPressGestureRecognizer(target: self, action: #selector(onLong(_:)))
        long.minimumPressDuration = 0.45
        tableView.addGestureRecognizer(long)
        tap.require(toFail: long)

        model.onTranslated = { [weak self] i in self?.translationChanged(i) }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        if !didInitialScroll && tableView.bounds.height > 0 {
            didInitialScroll = true
            if sentence > 0 { scroll(toSentence: sentence, animated: false, force: true) }
        }
    }

    private func makeHeader() -> UIView {
        let v = UIView(frame: CGRect(x: 0, y: 0, width: 320, height: 96))
        let title = UILabel()
        title.text = model.session.book.title
        title.font = UIFont.systemFont(ofSize: 24, weight: .bold).withDesign(.serif)
        title.textColor = style.textColor
        title.numberOfLines = 2
        title.textAlignment = .center
        let author = UILabel()
        author.text = model.session.book.author
        author.font = .preferredFont(forTextStyle: .subheadline)
        author.textColor = style.secondaryColor
        author.textAlignment = .center
        let stack = UIStackView(arrangedSubviews: [title, author])
        stack.axis = .vertical
        stack.spacing = 4
        stack.translatesAutoresizingMaskIntoConstraints = false
        v.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerYAnchor.constraint(equalTo: v.centerYAnchor),
            stack.leadingAnchor.constraint(equalTo: v.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: v.trailingAnchor, constant: -20),
        ])
        return v
    }

    // MARK: 外部更新

    func apply(style new: ReaderStyle) {
        guard new != style else { return }
        let anchor = topVisibleSentence() ?? sentence
        style = new
        tableView.backgroundColor = new.background
        tableView.tableHeaderView = makeHeader()
        sentenceStarts.removeAll()
        tableView.reloadData()
        tableView.layoutIfNeeded()
        scroll(toSentence: anchor, animated: false, force: true, topAlign: true)
    }

    func update(sentence s: Int, word w: NSRange?, selection sel: WordSelection?) {
        let oldRow = paragraph(of: sentence)
        let oldSelRow = selection.map { paragraph(of: $0.sentenceIndex) }
        let changedSentence = s != sentence
        guard changedSentence || w != word || sel != selection else { return }
        sentence = s
        word = w
        selection = sel
        var rows = Set([oldRow, paragraph(of: s)])
        if let r = oldSelRow { rows.insert(r) }
        if let sel { rows.insert(paragraph(of: sel.sentenceIndex)) }
        for r in rows { refreshVisible(row: r) }
        if changedSentence && playing && Date().timeIntervalSince(userScrolledAt) > 4 {
            scroll(toSentence: s, animated: true, force: false)
        }
    }

    func handle(jump: ReaderModel.Jump) {
        guard jump.id != lastJump else { return }
        lastJump = jump.id
        userScrolledAt = .distantPast
        scroll(toSentence: jump.sentence, animated: false, force: true, topAlign: true)
    }

    private func translationChanged(_ i: Int) {
        guard i < doc.paragraphOfSentence.count else { return }
        let row = doc.paragraphOfSentence[i]
        let ip = IndexPath(row: row, section: 0)
        guard style.showTranslation, tableView.indexPathsForVisibleRows?.contains(ip) == true else { return }
        // 只改那一行；高度变化交给 selfSizingInvalidation，保持当前阅读位置不跳
        UIView.performWithoutAnimation {
            tableView.reconfigureRows(at: [ip])
        }
    }

    private func paragraph(of s: Int) -> Int {
        guard !doc.paragraphOfSentence.isEmpty else { return 0 }
        return doc.paragraphOfSentence[min(max(0, s), doc.paragraphOfSentence.count - 1)]
    }

    private func refreshVisible(row: Int) {
        let ip = IndexPath(row: row, section: 0)
        guard let cell = tableView.cellForRow(at: ip) as? ParagraphCell else { return }
        // 只换颜色属性，不改文字，行高不变
        cell.textView.attributedText = makeText(row: row)
    }

    // MARK: 数据源

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        doc.paragraphs.count
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: ParagraphCell.id, for: indexPath) as! ParagraphCell
        let para = doc.paragraphs[indexPath.row]
        let gap = CGFloat(style.fontSize) * (para.isHeading ? 1.4 : 0.55)
        cell.setSpacing(top: gap, bottom: para.isHeading ? gap * 0.6 : gap)
        cell.textView.attributedText = makeText(row: indexPath.row)
        return cell
    }

    override func tableView(_ tableView: UITableView, willDisplay cell: UITableViewCell, forRowAt indexPath: IndexPath) {
        guard style.showTranslation else { return }
        // 预取：当前段和后面两段
        for r in indexPath.row..<min(indexPath.row + 3, doc.paragraphs.count) {
            model.requestTranslations(paragraph: r)
        }
    }

    // MARK: 排版

    private func baseFont(heading: Bool) -> UIFont {
        let size = CGFloat(style.fontSize) * (heading ? 1.25 : 1)
        return UIFont.systemFont(ofSize: size, weight: heading ? .bold : .regular).withDesign(.serif)
    }

    private func makeText(row: Int) -> NSAttributedString {
        let para = doc.paragraphs[row]
        let font = baseFont(heading: para.isHeading)
        let ps = NSMutableParagraphStyle()
        ps.lineSpacing = max(0, CGFloat(style.fontSize) * CGFloat(style.lineHeight - 1.3))
        ps.alignment = para.isHeading ? .center : (style.justified ? .justified : .natural)
        ps.hyphenationFactor = style.justified ? 0.9 : 0.2

        let tps = NSMutableParagraphStyle()
        tps.lineSpacing = ps.lineSpacing * 0.5
        tps.paragraphSpacingBefore = 2
        tps.paragraphSpacing = CGFloat(style.fontSize) * 0.45

        let out = NSMutableAttributedString()
        var starts: [Int: Int] = [:]
        let showTrans = style.showTranslation && !para.isHeading
        let transFont = UIFont.systemFont(ofSize: CGFloat(style.fontSize) * 0.78)

        // 当前要强调的对齐词：朗读中的词，或单词卡打开着的词
        var focus: (s: Int, loc: Int)?
        if let w = word { focus = (sentence, w.location) }
        if let sel = selection { focus = (sel.sentenceIndex, sel.range.location) }

        for i in para.sentences {
            let s = doc.sentences[i]
            let start = out.length
            starts[i] = start
            let attrs: [NSAttributedString.Key: Any] = [
                .font: font, .foregroundColor: style.textColor, .paragraphStyle: ps, .linggoSentence: i,
            ]
            out.append(NSAttributedString(string: s, attributes: attrs))
            let len = (s as NSString).length

            // 高亮和网页版一样是圆角底色块（句子黄底、当前词蓝框），由 HighlightLayoutManager
            // 只按文字本身的高度画，不再用 .backgroundColor——那个会把大行距也铺满，成一整块方块
            let night = style.palette == .softDark
            if i == sentence {
                out.addAttribute(.linggoSentenceHL, value: HighlightStyle.sentence(night: night),
                                 range: NSRange(location: start, length: len))
                if let w = word, w.location + w.length <= len {
                    out.addAttribute(.linggoWordHL, value: HighlightStyle.speaking(night: night),
                                     range: NSRange(location: start + w.location, length: w.length))
                }
            }
            if let sel = selection, sel.sentenceIndex == i, sel.range.location + sel.range.length <= len {
                out.addAttribute(.linggoWordHL, value: HighlightStyle.picked(night: night),
                                 range: NSRange(location: start + sel.range.location, length: sel.range.length))
            }
            if style.vocabMode && !para.isHeading {
                // 遮词：字透明 + 浅灰底块，留出空位
                for t in Tokenizer.words(in: s) where model.isMasked(sentence: i, token: t) {
                    let r = NSRange(location: start + t.range.location, length: t.range.length)
                    out.addAttribute(.foregroundColor, value: UIColor.clear, range: r)
                    out.addAttribute(.linggoWordHL, value: HighlightStyle.mask(style.secondaryColor), range: r)
                }
            }

            if showTrans {
                out.append(NSAttributedString(string: "\n", attributes: attrs))
                let tStart = out.length
                let text: String
                var color = style.secondaryColor
                if let zh = model.translations[i] {
                    text = zh
                } else if model.failed.contains(i) {
                    text = "翻译失败，点这里重试"
                    color = .systemOrange
                } else {
                    text = "翻译中…"
                }
                out.append(NSAttributedString(string: text, attributes: [
                    .font: transFont, .foregroundColor: color, .paragraphStyle: tps, .linggoTranslation: i,
                ]))
                if let f = focus, f.s == i, let span = model.alignments[i]?.first(where: { $0.en == f.loc }),
                   model.translations[i] != nil {
                    out.addAttribute(.linggoWordHL, value: HighlightStyle.aligned(night: night),
                                     range: NSRange(location: tStart + span.cn.location, length: span.cn.length))
                }
                if i != para.sentences.upperBound - 1 {
                    out.append(NSAttributedString(string: "\n", attributes: [.font: transFont, .paragraphStyle: tps]))
                }
            } else if i != para.sentences.upperBound - 1 {
                out.append(NSAttributedString(string: " ", attributes: attrs))
            }
        }
        sentenceStarts[row] = starts
        return out
    }

    // MARK: 手势

    private struct Hit { let row: Int; let charIndex: Int; let attrs: [NSAttributedString.Key: Any]; let cell: ParagraphCell }

    private func hit(at point: CGPoint, strict: Bool) -> Hit? {
        guard let ip = tableView.indexPathForRow(at: point),
              let cell = tableView.cellForRow(at: ip) as? ParagraphCell else { return nil }
        let tv = cell.textView
        guard tv.textStorage.length > 0 else { return nil }
        let p = tableView.convert(point, to: tv)
        let lm = tv.layoutManager
        let glyph = lm.glyphIndex(for: p, in: tv.textContainer)
        let rect = lm.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: tv.textContainer)
        if strict && !rect.insetBy(dx: -6, dy: -8).contains(p) { return nil }
        let ci = lm.characterIndexForGlyph(at: glyph)
        guard ci < tv.textStorage.length else { return nil }
        return Hit(row: ip.row, charIndex: ci, attrs: tv.textStorage.attributes(at: ci, effectiveRange: nil), cell: cell)
    }

    /// 点中的 (句子下标, 词)
    private func token(at hit: Hit) -> (Int, WordToken?)? {
        guard let i = hit.attrs[.linggoSentence] as? Int, let start = sentenceStarts[hit.row]?[i] else { return nil }
        return (i, Tokenizer.word(at: hit.charIndex - start, in: doc.sentences[i]))
    }

    @objc private func onTap(_ g: UITapGestureRecognizer) {
        guard let h = hit(at: g.location(in: tableView), strict: true) else { return }
        if let t = h.attrs[.linggoTranslation] as? Int {
            if model.failed.contains(t) { model.retry(t) }
            return
        }
        guard let w = token(at: h), let tok = w.1 else { return }
        let i = w.0
        if style.vocabMode && model.isMasked(sentence: i, token: tok) {
            model.reveal(sentence: i, location: tok.range.location)
            refreshVisible(row: h.row)
        }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        model.select(sentence: i, token: tok)
    }

    @objc private func onLong(_ g: UILongPressGestureRecognizer) {
        guard g.state == .began, let h = hit(at: g.location(in: tableView), strict: false),
              let w = token(at: h) else { return }
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        onLongPress?(w.0, w.1?.range.location ?? 0)
    }

    // MARK: 滚动

    override func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
        userScrolledAt = .now
    }

    override func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        userScrolledAt = .now
        if !decelerate { reportVisible() }
    }

    override func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
        userScrolledAt = .now
        reportVisible()
    }

    /// 没在朗读时，手动翻到哪里，进度就记到哪里（当前句还在屏幕上就不动）
    private func reportVisible() {
        guard !playing, let top = topVisibleSentence() else { return }
        if isSentenceVisible(sentence) { return }
        onVisibleSentence?(top)
    }

    private func topVisibleSentence() -> Int? {
        let y = tableView.contentOffset.y + tableView.adjustedContentInset.top + 24
        let point = CGPoint(x: tableView.layoutMargins.left + 8, y: y)
        if let h = hit(at: point, strict: false), let i = (h.attrs[.linggoSentence] as? Int) ?? (h.attrs[.linggoTranslation] as? Int) {
            return i
        }
        guard let ip = tableView.indexPathForRow(at: point) ?? tableView.indexPathsForVisibleRows?.first,
              ip.row < doc.paragraphs.count else { return nil }
        return doc.paragraphs[ip.row].sentences.lowerBound
    }

    private func sentenceRect(_ s: Int) -> CGRect? {
        let row = paragraph(of: s)
        guard let cell = tableView.cellForRow(at: IndexPath(row: row, section: 0)) as? ParagraphCell,
              let start = sentenceStarts[row]?[s] else { return nil }
        let tv = cell.textView
        let len = (doc.sentences[s] as NSString).length
        guard start + len <= tv.textStorage.length else { return nil }
        let lm = tv.layoutManager
        let gr = lm.glyphRange(forCharacterRange: NSRange(location: start, length: len), actualCharacterRange: nil)
        let r = lm.boundingRect(forGlyphRange: gr, in: tv.textContainer)
        return tv.convert(r, to: tableView)
    }

    private func visibleRect() -> CGRect {
        let inset = tableView.adjustedContentInset
        return CGRect(x: 0, y: tableView.contentOffset.y + inset.top, width: tableView.bounds.width,
                      height: tableView.bounds.height - inset.top - inset.bottom)
    }

    private func isSentenceVisible(_ s: Int) -> Bool {
        guard let r = sentenceRect(s) else { return false }
        return visibleRect().intersects(r)
    }

    private func scroll(toSentence s: Int, animated: Bool, force: Bool, topAlign: Bool = false) {
        guard !doc.paragraphs.isEmpty else { return }
        let row = paragraph(of: s)
        if sentenceRect(s) == nil {
            tableView.scrollToRow(at: IndexPath(row: row, section: 0), at: .top, animated: false)
            tableView.layoutIfNeeded()
        }
        guard let r = sentenceRect(s) else { return }
        let vis = visibleRect()
        let comfortable = vis.insetBy(dx: 0, dy: vis.height * 0.12)
        if !force && comfortable.contains(CGPoint(x: r.minX, y: r.minY)) && r.maxY < comfortable.maxY { return }
        let inset = tableView.adjustedContentInset
        let targetTop = topAlign ? r.minY - 16 : r.minY - vis.height * 0.3
        let maxY = max(-inset.top, tableView.contentSize.height - tableView.bounds.height + inset.bottom)
        let y = min(max(-inset.top, targetTop - inset.top), maxY)
        tableView.setContentOffset(CGPoint(x: 0, y: y), animated: animated)
    }
}

extension UIFont {
    func withDesign(_ design: UIFontDescriptor.SystemDesign) -> UIFont {
        guard let d = fontDescriptor.withDesign(design) else { return self }
        return UIFont(descriptor: d, size: pointSize)
    }
}

// MARK: - 圆角高亮（对应网页版 #sent-hl 黄底 / .word.tts-word 蓝框 / .word.active）

final class HighlightStyle: NSObject {
    let fill: UIColor
    let stroke: UIColor?
    let radius: CGFloat
    let padX: CGFloat
    let padY: CGFloat

    init(fill: UIColor, stroke: UIColor? = nil, radius: CGFloat, padX: CGFloat, padY: CGFloat) {
        self.fill = fill; self.stroke = stroke; self.radius = radius; self.padX = padX; self.padY = padY
    }

    private static func c(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat) -> UIColor {
        UIColor(red: r / 255, green: g / 255, blue: b / 255, alpha: a)
    }

    /// 当前句：暖黄底（网页 rgba(255,206,74,.46) / 夜间 rgba(255,190,55,.24)）
    static func sentence(night: Bool) -> HighlightStyle {
        HighlightStyle(fill: night ? c(255, 190, 55, 0.24) : c(255, 206, 74, 0.46), radius: 7, padX: 2, padY: 2)
    }
    /// 正在读的词：深一点的蓝底 + 蓝框
    static func speaking(night: Bool) -> HighlightStyle {
        night ? HighlightStyle(fill: c(96, 165, 250, 0.28), stroke: c(96, 165, 250, 0.6), radius: 5, padX: 2, padY: 1)
              : HighlightStyle(fill: c(37, 99, 235, 0.22), stroke: c(37, 99, 235, 0.55), radius: 5, padX: 2, padY: 1)
    }
    /// 点中的词：浅蓝底 + 蓝框
    static func picked(night: Bool) -> HighlightStyle {
        night ? HighlightStyle(fill: c(96, 165, 250, 0.2), stroke: c(96, 165, 250, 0.55), radius: 5, padX: 3, padY: 2)
              : HighlightStyle(fill: c(37, 99, 235, 0.16), stroke: c(37, 99, 235, 0.5), radius: 5, padX: 3, padY: 2)
    }
    /// 对齐的中文：橙底
    static func aligned(night: Bool) -> HighlightStyle {
        HighlightStyle(fill: night ? c(251, 146, 60, 0.3) : c(251, 146, 60, 0.28), radius: 4, padX: 1, padY: 1)
    }
    static func mask(_ color: UIColor) -> HighlightStyle {
        HighlightStyle(fill: color.withAlphaComponent(0.18), radius: 4, padX: 0, padY: 0)
    }
}

/// 只按字的高度（字体行高）画圆角底，不含行距；先画句子层再画词层
final class HighlightLayoutManager: NSLayoutManager {
    override func drawBackground(forGlyphRange glyphsToShow: NSRange, at origin: CGPoint) {
        super.drawBackground(forGlyphRange: glyphsToShow, at: origin)
        guard let storage = textStorage, storage.length > 0 else { return }
        let chars = characterRange(forGlyphRange: glyphsToShow, actualGlyphRange: nil)
        for key in [NSAttributedString.Key.linggoSentenceHL, .linggoWordHL] {
            storage.enumerateAttribute(key, in: chars) { value, range, _ in
                guard let hl = value as? HighlightStyle else { return }
                draw(hl, characters: range, storage: storage, origin: origin)
            }
        }
    }

    private func draw(_ hl: HighlightStyle, characters range: NSRange, storage: NSTextStorage, origin: CGPoint) {
        let glyphs = glyphRange(forCharacterRange: range, actualCharacterRange: nil)
        guard glyphs.length > 0 else { return }
        enumerateLineFragments(forGlyphRange: glyphs) { lineRect, _, container, lineGlyphs, _ in
            var part = NSIntersectionRange(lineGlyphs, glyphs)
            guard part.length > 0 else { return }
            // 行尾的空格不算进高亮
            while part.length > 0 {
                let ci = self.characterIndexForGlyph(at: part.location + part.length - 1)
                guard ci < storage.length,
                      let u = Unicode.Scalar((storage.string as NSString).character(at: ci)),
                      CharacterSet.whitespacesAndNewlines.contains(u) else { break }
                part.length -= 1
            }
            guard part.length > 0 else { return }
            let r = self.boundingRect(forGlyphRange: part, in: container)
            let ci = self.characterIndexForGlyph(at: part.location)
            let font = (storage.attribute(.font, at: min(ci, storage.length - 1), effectiveRange: nil) as? UIFont)
                ?? .systemFont(ofSize: 17)
            // 按基线定上下边：基线 - 上伸部 到 基线 - 下伸部，行距和段前距都不算进去
            let baseline = lineRect.minY + self.location(forGlyphAt: part.location).y
            let top = baseline - font.ascender
            let h = font.ascender - font.descender
            let rect = CGRect(x: r.minX - hl.padX + origin.x, y: top - hl.padY + origin.y,
                              width: r.width + hl.padX * 2, height: h + hl.padY * 2)
            let path = UIBezierPath(roundedRect: rect, cornerRadius: hl.radius)
            hl.fill.setFill()
            path.fill()
            if let stroke = hl.stroke {
                stroke.setStroke()
                path.lineWidth = 1.5
                path.stroke()
            }
        }
    }
}
