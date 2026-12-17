import SwiftUI

extension View {
    /// Wake once for a short relearning step. Day changes, activation and
    /// dismissing the practice sheet also refresh both pages.
    func onWordReviewDue(_ due: Date?, perform action: @escaping @MainActor () -> Void) -> some View {
        task(id: due) {
            guard let due, Calendar.current.isDateInToday(due) else { return }
            do { try await Task.sleep(for: .seconds(max(0, due.timeIntervalSinceNow) + 0.1)) }
            catch { return }
            action()
        }
    }
}

struct ExampleSourcePicker: View {
    @AppStorage("wordSentenceSource") private var source = WordSentenceSource.claude
    var body: some View {
        Picker("背词例句", selection: $source) {
            ForEach(WordSentenceSource.allCases) { option in Text(option.label).tag(option) }
        }
    }
}

struct WordBankSearch: View {
    let term: String

    var body: some View {
        let results = WordBank.shared.search(term)
        if results.isEmpty {
            ContentUnavailableView.search(text: term)
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    Text("内置词库 · \(results.count) 个结果").foregroundStyle(.secondary)
                    ForEach(results) { item in
                        Divider()
                        HStack(alignment: .firstTextBaseline, spacing: 12) {
                            Button { Speaker.shared.say(item.word) } label: {
                                Image(systemName: "speaker.wave.2.fill").foregroundStyle(.orange)
                            }.buttonStyle(.plain).help("朗读 \(item.word)")
                            VStack(alignment: .leading, spacing: 4) {
                                Text(item.word).font(.headline)
                                if !item.alternate.isEmpty { Text(item.alternate).foregroundStyle(.secondary) }
                            }.frame(width: 160, alignment: .leading)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(item.meaning)
                                if !item.phrase.isEmpty { Text(item.phrase).italic().foregroundStyle(.secondary) }
                            }
                            Spacer()
                            VStack(alignment: .trailing, spacing: 4) {
                                Text(item.topic)
                                Text(item.uses.map(\.rawValue).joined(separator: " · "))
                            }.font(.caption).foregroundStyle(.secondary)
                        }.textSelection(.enabled)
                    }
                }
            }.id(term)
        }
    }
}

struct DailyWordsView: View {
    @Environment(AppModel.self) private var app
    @AppStorage("examDate") private var examDate: Double = 0
    @AppStorage("todayOverride") private var adjustment = Data()
    @AppStorage("dailyWordMinutes") private var defaultMinutes = 6
    @AppStorage("wordAutoSpeak") private var autoSpeak = true
    @AppStorage(WordScope.key) private var scope = WordScope.frequent
    private enum Practice: String, Identifiable {
        case standard, focus, applied
        var id: String { rawValue }
    }
    @State private var practicing: Practice?
    @State private var info: RoundDashboard?
    @State private var issue: String?
    @State private var now = Date()
    @State private var editToday = false

    private var minutes: Int {
        DayOverride.goals(in: adjustment, on: now)?.minutes ?? defaultMinutes
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if let info {
                    plan(info)
                    stats(info)
                    WordInsightsView(info: info) { practicing = .focus }
                    if !info.day.studied.isEmpty { todayList(info.day) }
                    Text("词库参考 ECDICT 的 IELTS 标签，含自编场景搭配。真题高频按本机题库的听力原文和阅读文章统计。采用 FSRS-6 安排间隔，目标记忆保持率为 90%。")
                        .font(.caption).foregroundStyle(.secondary)
                } else if let issue {
                    ContentUnavailableView {
                        Label("无法读取学习计划", systemImage: "exclamationmark.triangle")
                    } description: { Text(issue) } actions: { Button("重试") { load() } }
                } else { ProgressView().frame(maxWidth: .infinity) }
            }.padding(.vertical, 4)
        }
        .onChange(of: "\(app.revision)-\(minutes)-\(examDate)", initial: true) { load() }
        .onChange(of: scope) {
            app.updateWordScope()
            load()
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in load() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in load() }
        .onWordReviewDue(info?.refreshAt) {
            if practicing == nil { load() }
        }
        .sheet(item: $practicing, onDismiss: { app.refresh() }) { selection in
            if selection == .applied { WordUseHome().environment(app) }
            else { WordSession(focusOnly: selection == .focus).environment(app) }
        }
    }

    private func load() {
        now = Date()
        do {
            info = try app.study.roundDashboard(exam: examDate > 0 ? Date(timeIntervalSince1970: examDate) : nil, on: now)
            issue = nil
        } catch {
            info = nil
            issue = error.localizedDescription
        }
    }

    private func plan(_ info: RoundDashboard) -> some View {
        GlassCard(tint: .orange, padding: 22) {
            VStack(alignment: .leading, spacing: 18) {
                HStack(spacing: 10) {
                    Label("今日词汇", systemImage: "character.book.closed.fill").font(.title3.bold())
                    Pill(text: minutes > 0 ? (info.complete ? "今日已达标" : "一轮达标") : "自由练习", color: .orange)
                    Spacer()
                    Toggle("自动发音", isOn: $autoSpeak).toggleStyle(.switch).controlSize(.small)
                    Button { editToday.toggle() } label: {
                        Label("背词设置", systemImage: "slider.horizontal.3")
                    }.buttonStyle(.glass)
                    .popover(isPresented: $editToday) {
                        VStack(alignment: .leading, spacing: 12) {
                            Picker("词库范围", selection: $scope) {
                                ForEach(WordScope.allCases) { Text($0.title).tag($0) }
                            }
                            Text(scope.detail).font(.callout).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                            Divider()
                            WordGoalToggle(minutes: $defaultMinutes)
                            ExampleSourcePicker()
                            Text("普通背词生成例句只发送内置词条、释义和搭配。语境实练中，点「提交 AI 批改」才会发送造句和目标词。选择仅本地可停用生成。")
                                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                            if DayOverride.goals(in: adjustment, on: now) != nil {
                                Text("今天的目标已临时调整。前往「今日」可更改。").font(.caption)
                            }
                        }.padding(18).frame(width: 295)
                    }
                }
                HStack(spacing: 26) {
                    ZStack {
                        ProgressRing(value: info.complete ? 1 : info.round.progress,
                                     color: info.complete ? .green : .orange, lineWidth: 8)
                        VStack(spacing: 2) {
                            Text("\(info.count) 轮").font(.system(size: 22, weight: .bold, design: .rounded))
                            Text(WordRound.clock(info.activeTime)).font(.caption.monospacedDigit())
                        }
                    }.frame(width: 110, height: 110)
                    VStack(alignment: .leading, spacing: 8) {
                        Text(info.subtitle).font(.title2.bold())
                        Text(info.detail).foregroundStyle(.secondary)
                        HStack(spacing: 12) {
                            if info.available {
                                Button { practicing = .standard } label: {
                                    Label(info.button, systemImage: "play.fill").padding(.horizontal, 8)
                                }.buttonStyle(.glassProminent).tint(.orange)
                            }
                            Button { practicing = .applied } label: {
                                Label("语境实练", systemImage: "text.book.closed")
                            }.buttonStyle(.glass).help("短文串词、整句听写和自主造句 · 约 6 分钟")
                            if info.appliedWords > 0 {
                                Text("今日实练 \(info.appliedWords) 词").font(.callout).foregroundStyle(.secondary)
                                    .help("按不同词条统计。未完成新词三遍的词不计入新学。")
                            }
                        }.controlSize(.large).padding(.top, 3)
                    }
                    Spacer(minLength: 0)
                }
                if !info.pending.isEmpty {
                    Text("\(info.pending.count) 个词暂缺新例句，备好后将自动补练。").font(.callout).foregroundStyle(.secondary)
                }
            }
        }
    }

    private func stats(_ info: RoundDashboard) -> some View {
        let day = info.day
        let pool = app.study.wordPool ?? WordBank.shared.entries.map(\.word)
        let learned = pool.reduce(0) { $0 + (day.memory[$1] == nil ? 0 : 1) }
        let known = info.known > 0 ? "已认识 \(info.known) · " : ""
        return HStack(spacing: Metrics.gap) {
            metric("今日完成", "新学 \(info.fresh) · 复习 \(info.reviewed)", "\(known)\(scope.title) 已学 \(learned) / \(pool.count)")
            metric("近 7 天回忆率", day.pace.recall.map { "\(Int(($0 * 100).rounded()))%" } ?? "—",
                   day.pace.reviews > 0 ? "隔日首答 \(day.pace.recalled)/\(day.pace.reviews)" : "隔日复习后统计")
            metric("今日拼写", info.spelling.rate, "独立答对 \(info.spelling.correct)/\(info.spelling.total)")
            metric("今日语境", info.context.rate, "独立答对 \(info.context.correct)/\(info.context.total)")
        }
    }

    private func metric(_ label: String, _ number: String, _ caption: String) -> some View {
        GlassCard {
            VStack(alignment: .leading, spacing: 6) {
                Text(label).font(.callout).foregroundStyle(.secondary)
                Text(number).font(.system(.title2, design: .rounded).bold()).monospacedDigit()
                Text(caption).font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func todayList(_ day: WordDay) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionHeader(title: "今天学过", subtitle: "按首次作答顺序排列") { EmptyView() }
            ListPanel {
                ForEach(day.studied, id: \.self) { key in
                    if let item = WordBank.shared.byWord[key], let memory = day.memory[key] {
                        if key != day.studied.first { RowDivider() }
                        HStack(spacing: 12) {
                            Button { Speaker.shared.say(item.word) } label: {
                                Image(systemName: "speaker.wave.2.fill").foregroundStyle(.orange)
                            }.buttonStyle(.plain).help("朗读 \(item.word)")
                            Text(item.word).font(.system(.body, design: .serif).weight(.semibold))
                                .frame(width: 150, alignment: .leading).textSelection(.enabled)
                            Text(item.meaning).foregroundStyle(.secondary).lineLimit(2)
                            Spacer()
                            Text(memory.due <= now ? "已到期" : memory.due.formatted(.dateTime.month().day().hour().minute()))
                                .font(.caption).foregroundStyle(.secondary).help("下次复习")
                        }.padding(.vertical, 11).padding(.horizontal, 16)
                    }
                }
            }
        }
    }
}
