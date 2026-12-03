import SwiftUI
import SwiftData
import LinggoCore

/// 闪卡复习：点卡翻面；右滑 = 认识、左滑 = 不认识、上滑 = 模糊；底部三个按钮带 FSRS 下次间隔预览；可撤销。
struct FlashcardView: View {
    @StateObject private var session: FlashcardSession
    let size: Int
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var audio: WordAudio
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @State private var drag: CGSize = .zero
    @State private var built = false

    init(deck: String, name: String, size: Int) {
        _session = StateObject(wrappedValue: FlashcardSession(deck: deck, deckName: name))
        self.size = size
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 16) {
                if !built {
                    ProgressView("组卡中…").frame(maxHeight: .infinity)
                } else if session.queue.isEmpty {
                    ContentUnavailableView("这本词书暂时没有要背的词", systemImage: "checkmark.seal",
                                           description: Text("新词都学过了，到期的词也复习完了。过段时间再来。"))
                } else if session.finished {
                    resultView
                } else if let card = session.current {
                    ProgressView(value: Double(session.index), total: Double(session.queue.count))
                        .padding(.horizontal)
                    cardView(card)
                        .id(card.id)
                        .transition(.asymmetric(insertion: .scale(scale: 0.95).combined(with: .opacity), removal: .opacity))
                    controls(card)
                }
            }
            .padding(.vertical)
            .navigationTitle(session.deckName)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("结束") { finish() }
                }
                ToolbarItem(placement: .principal) {
                    if built && !session.queue.isEmpty && !session.finished {
                        Text(session.progressText).font(.subheadline.monospacedDigit())
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button { withAnimation { session.undo(context) } } label: { Image(systemName: "arrow.uturn.backward") }
                        .disabled(!session.canUndo)
                        .accessibilityLabel("撤销")
                }
            }
            .animation(.spring(duration: 0.3), value: session.index)
        }
        .task {
            guard !built else { return }
            session.build(size: size, context)
            built = true
            autoPlay()
        }
        .onChange(of: session.index) { _, _ in autoPlay() }
    }

    private func autoPlay() {
        if case .word(let w, _)? = session.current?.kind { audio.play(w.w, mp3: nil) }
    }

    // MARK: 卡面

    @ViewBuilder private func cardView(_ card: FlashcardSession.Card) -> some View {
        switch card.kind {
        case .word(let w, _):
            wordCard(w)
        case .intro(let group, let meta):
            FamilyIntroCard(group: group, meta: meta)
        case .quiz(let target, let options):
            QuizCard(target: target, options: options, pick: $session.quizPick)
        case .recall(let meta, let words):
            RecallCard(meta: meta, words: words)
        }
    }

    private func wordCard(_ w: DeckWord) -> some View {
        let parts = RootSplit.split(w.w, chain: w.root)
        return VStack(spacing: 14) {
            Spacer()
            if let parts {
                (Text(parts.pre) + Text(parts.stem).foregroundColor(.accentColor).bold() + Text(parts.post))
                    .font(.system(size: 40, weight: .semibold, design: .serif))
            } else {
                Text(w.w).font(.system(size: 40, weight: .semibold, design: .serif))
            }
            if let ph = w.ph, !ph.isEmpty { Text(ph).foregroundStyle(.secondary) }
            if let root = w.root, let ri = session.rootIndex[w.w] {
                Text("\(root) · \(ri.pos) / \(ri.size)").font(.caption).foregroundStyle(.secondary)
            }
            Button { audio.play(w.w, mp3: nil) } label: { Image(systemName: "speaker.wave.2.fill") }
                .buttonStyle(.bordered)
            if session.flipped {
                Divider().padding(.horizontal, 40)
                Text(w.cn).font(.title3).multilineTextAlignment(.center).padding(.horizontal)
                if let syl = AppData.shared.hyphenator?.syllables(w.w), syl.count > 1 {
                    Text(syl.joined(separator: "·")).font(.callout).foregroundStyle(.secondary)
                }
            } else {
                Text("点卡片看释义").font(.footnote).foregroundStyle(.tertiary).padding(.top, 20)
            }
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(cardBackground)
        .overlay(alignment: .top) { swipeHint }
        .padding(.horizontal)
        .offset(drag)
        .rotationEffect(.degrees(Double(drag.width) / 25))
        .contentShape(Rectangle())
        .onTapGesture { withAnimation(.easeInOut(duration: 0.2)) { session.flipped.toggle() } }
        .gesture(
            DragGesture()
                .onChanged { drag = $0.translation }
                .onEnded { v in
                    let t = v.translation
                    if t.width > 110 { rate(.good) } else if t.width < -110 { rate(.again) } else if t.height < -110 { rate(.hard) }
                    withAnimation(.spring) { drag = .zero }
                }
        )
    }

    private var cardBackground: some View {
        RoundedRectangle(cornerRadius: 20)
            .fill(Color(.secondarySystemBackground))
            .shadow(color: .black.opacity(0.08), radius: 8, y: 4)
    }

    @ViewBuilder private var swipeHint: some View {
        if drag.width > 40 {
            Text("认识").hintStyle(.green)
        } else if drag.width < -40 {
            Text("不认识").hintStyle(.red)
        } else if drag.height < -40 {
            Text("模糊").hintStyle(.orange)
        }
    }

    // MARK: 按钮

    @ViewBuilder private func controls(_ card: FlashcardSession.Card) -> some View {
        switch card.kind {
        case .word(let w, _):
            let pv = StudyService.preview(deck: session.deck, word: w.w, context)
            HStack(spacing: 10) {
                rateButton("不认识", .again, .red, pv[.again])
                rateButton("模糊", .hard, .orange, pv[.hard])
                rateButton("认识", .good, .green, pv[.good])
            }
            .padding(.horizontal)
        case .recall:
            HStack(spacing: 10) {
                rateButton("没想全", .again, .orange, nil)
                rateButton("都想起来了", .good, .green, nil)
            }
            .padding(.horizontal)
        case .quiz:
            Button(session.quizPick == nil ? "跳过" : "下一张") { advance() }
                .buttonStyle(.borderedProminent).controlSize(.large)
        case .intro:
            Button("开始这一组") { advance() }
                .buttonStyle(.borderedProminent).controlSize(.large)
        }
    }

    private func rateButton(_ title: String, _ r: Rating, _ color: Color, _ interval: TimeInterval?) -> some View {
        Button { rate(r) } label: {
            VStack(spacing: 2) {
                Text(title).font(.subheadline.weight(.semibold))
                if let interval { IntervalLabel(seconds: interval) }
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 6)
        }
        .buttonStyle(.bordered)
        .tint(color)
        .controlSize(.large)
    }

    private func rate(_ r: Rating) {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        withAnimation { session.rate(r, context) }
    }

    private func advance() {
        withAnimation { session.proceed() }
    }

    // MARK: 结果

    private var resultView: some View {
        let r = session.results
        return VStack(spacing: 18) {
            Spacer()
            Image(systemName: "party.popper.fill").font(.system(size: 56)).foregroundStyle(.tint)
            Text("这一轮完成了").font(.title2.weight(.bold))
            HStack(spacing: 24) {
                stat("认识", r.good + r.easy, .green)
                stat("模糊", r.hard, .orange)
                stat("不认识", r.again, .red)
            }
            if r.quizRight + r.quizWrong > 0 {
                Text("辨析题 \(r.quizRight) / \(r.quizRight + r.quizWrong) 正确").foregroundStyle(.secondary)
            }
            if settings.currentStreak > 0 {
                Label("已连续学习 \(settings.currentStreak) 天", systemImage: "flame.fill").foregroundStyle(.orange)
            }
            Spacer()
            HStack {
                Button("再来一轮") {
                    session.build(size: size, context)
                    autoPlay()
                }
                .buttonStyle(.bordered)
                Button("完成") { finish() }.buttonStyle(.borderedProminent)
            }
            .controlSize(.large)
        }
        .padding()
    }

    private func stat(_ t: String, _ n: Int, _ c: Color) -> some View {
        VStack {
            Text("\(n)").font(.title.weight(.bold)).foregroundStyle(c)
            Text(t).font(.caption).foregroundStyle(.secondary)
        }
    }

    private func finish() {
        audio.stop()
        let ctx = context
        Task {
            if settings.reviewReminders { await StudyService.requestNotificationPermission() }
            await StudyService.rescheduleReminders(ctx)
        }
        dismiss()
    }
}

private extension Text {
    func hintStyle(_ c: Color) -> some View {
        self.font(.headline).foregroundStyle(.white)
            .padding(.horizontal, 14).padding(.vertical, 6)
            .background(c, in: Capsule())
            .padding(.top, 16)
    }
}

// MARK: - 词根训练卡

/// 组前对照表：新组开始前一次性摆出整组词的拆解 + 释义
struct FamilyIntroCard: View {
    let group: SessionBuilder.FamilyGroup
    let meta: RootMeta?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                RootHeader(chain: group.root ?? "", meta: meta)
                Divider()
                ForEach(group.words, id: \.w) { w in
                    HStack(alignment: .firstTextBaseline) {
                        RootWord(word: w).frame(width: 140, alignment: .leading)
                        Text(w.cn).font(.callout).foregroundStyle(.secondary)
                    }
                }
            }
            .padding()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(RoundedRectangle(cornerRadius: 20).fill(Color(.secondarySystemBackground)))
        .padding(.horizontal)
    }
}

struct RootHeader: View {
    let chain: String
    let meta: RootMeta?
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("词根 \(meta?.root ?? chain)").font(.title2.weight(.bold)).foregroundStyle(.tint)
            if let m = meta?.mean, !m.isEmpty { Text("本义：\(m)").font(.callout) }
            if let e = meta?.extend, !e.isEmpty { Text("引申：\(e)").font(.callout).foregroundStyle(.secondary) }
            if let s = meta?.src, let word = s.word {
                Text("来源：\(s.lang ?? "") \(word)\(s.gloss.map { "（\($0)）" } ?? "")")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
    }
}

struct RootWord: View {
    let word: DeckWord
    var body: some View {
        if let p = RootSplit.split(word.w, chain: word.root) {
            (Text(p.pre) + Text(p.stem).foregroundColor(.accentColor).bold() + Text(p.post)).font(.body.weight(.medium))
        } else {
            Text(word.w).font(.body.weight(.medium))
        }
    }
}

/// 辨析题：给中文释义，从同族词里选正确的那个
struct QuizCard: View {
    let target: DeckWord
    let options: [DeckWord]
    @Binding var pick: String?

    var body: some View {
        VStack(spacing: 16) {
            Text("哪个词的意思是").font(.subheadline).foregroundStyle(.secondary)
            Text(target.cn).font(.title3.weight(.semibold)).multilineTextAlignment(.center).padding(.horizontal)
            VStack(spacing: 10) {
                ForEach(options, id: \.w) { o in
                    Button { if pick == nil { pick = o.w } } label: {
                        HStack {
                            RootWord(word: o)
                            Spacer()
                            if let pick {
                                if o.w == target.w { Image(systemName: "checkmark.circle.fill").foregroundStyle(.green) }
                                else if o.w == pick { Image(systemName: "xmark.circle.fill").foregroundStyle(.red) }
                            }
                        }
                        .padding()
                        .background(Color(.tertiarySystemBackground), in: RoundedRectangle(cornerRadius: 12))
                    }
                    .buttonStyle(.plain)
                }
            }
            if let pick, pick != target.w, let chosen = options.first(where: { $0.w == pick }) {
                Text("\(chosen.w)：\(chosen.cn)").font(.footnote).foregroundStyle(.secondary).padding(.horizontal)
            }
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(RoundedRectangle(cornerRadius: 20).fill(Color(.secondarySystemBackground)))
        .padding(.horizontal)
    }
}

/// 词族回忆卡：先看词根，自己回想这一族有哪些词，再揭晓
struct RecallCard: View {
    let meta: RootMeta
    let words: [DeckWord]
    @State private var revealed = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                RootHeader(chain: meta.root, meta: meta)
                Text("回想一下：带这个词根的词你记得哪些？").font(.callout).foregroundStyle(.secondary)
                if revealed {
                    Divider()
                    ForEach(words, id: \.w) { w in
                        HStack(alignment: .firstTextBaseline) {
                            RootWord(word: w).frame(width: 140, alignment: .leading)
                            Text(w.cn).font(.callout).foregroundStyle(.secondary)
                        }
                    }
                } else {
                    Button("揭晓这一族的 \(words.count) 个词") { withAnimation { revealed = true } }
                        .buttonStyle(.bordered)
                        .frame(maxWidth: .infinity)
                        .padding(.top, 20)
                }
            }
            .padding()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(RoundedRectangle(cornerRadius: 20).fill(Color(.secondarySystemBackground)))
        .padding(.horizontal)
    }
}
