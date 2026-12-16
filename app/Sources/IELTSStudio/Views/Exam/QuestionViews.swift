import SwiftUI

/// 一个题组：标题、说明、题目本体、复盘时的逐题解析。
struct QuestionGroupView: View {
    let group: QuestionGroup
    let session: ExamSession
    let tint: Color
    var only: String? = nil
    var onLocate: (Question) -> Void = { _ in }
    var onDispute: ((String) -> Void)? = nil

    @State private var htmlHeight: CGFloat = 80

    private var numbers: [String] {
        let all = group.questionNumbers
        guard let only else { return all }
        return all.filter { $0 == only }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            if group.kind == .matching, !group.options.isEmpty { OptionsBox(options: group.options, tint: tint) }
            content
            if session.phase == .review, usesHTML {
                VStack(spacing: 8) {
                    ForEach(numbers, id: \.self) { n in
                        if let o = session.outcome(n) {
                            ReviewRow(number: n, question: session.question(n), outcome: o, options: group.options, tint: tint,
                                      session: session, onLocate: onLocate, onDispute: onDispute)
                        }
                    }
                }
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassEffect(.regular, in: .rect(cornerRadius: 24))
    }

    private var usesHTML: Bool { group.kind == .fillBlank || group.kind == .matching }

    /// title / title1 / title2 / subtitle 经常重复（比如两处都是 List of Headings），按纯文本去重
    private var headings: [String] {
        var seen = Set<String>()
        return [group.title, group.title1, group.title2, group.subtitle].compactMap { $0 }.filter { t in
            let key = HTMLText.plain(t).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            return !key.isEmpty && seen.insert(key).inserted
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                if let r = group.qRange, !r.isEmpty { Text(HTMLText.plain(r)).font(.headline) }
                Pill(text: group.displayTypeName, color: tint)
                Spacer()
            }
            if let d = group.typeDescription, !d.isEmpty {
                Text(HTMLText.attributed(d)).font(.callout).foregroundStyle(.secondary)
            }
            ForEach(headings, id: \.self) { t in
                Text(HTMLText.attributed(t)).font(.body.weight(.semibold))
            }
        }
    }

    @ViewBuilder private var content: some View {
        switch group.kind {
        case .fillBlank, .matching:
            HTMLGroupView(html: HTMLGroupView.prepare(group), state: htmlState, accentHex: tint.hexString,
                          height: $htmlHeight,
                          onAnswer: { q, v in session.setAnswer(q, v) },
                          onPick: { q in
                              if let question = session.question(q) { onLocate(question) }
                          })
                .frame(height: htmlHeight)
        case .single:
            VStack(alignment: .leading, spacing: 18) {
                ForEach(group.questions.filter { numbers.contains($0.qNumber) }) { q in
                    SingleChoiceView(question: q, session: session, tint: tint, onLocate: onLocate, onDispute: onDispute)
                }
            }
        case .judgment:
            VStack(alignment: .leading, spacing: 16) {
                ForEach(group.questions.filter { numbers.contains($0.qNumber) }) { q in
                    JudgmentView(question: q, session: session, tint: tint, onLocate: onLocate, onDispute: onDispute)
                }
            }
        case .multiple:
            MultipleChoiceView(group: group, session: session, tint: tint, onLocate: onLocate, onDispute: onDispute)
        case .grid:
            GridMatchView(group: group, numbers: numbers, session: session, tint: tint, onLocate: onLocate, onDispute: onDispute)
        case .unknown:
            FallbackInputs(numbers: numbers, session: session)
        }
    }

    private var htmlState: String {
        var review: [String: [String: Any]] = [:]
        if session.phase == .review {
            for n in group.questionNumbers {
                if let o = session.outcome(n), o.hasKey {
                    review[n] = ["ok": o.isCorrect, "right": Grader.displayKey(o.right)]
                }
            }
        }
        var answers: [String: String] = [:]
        for n in group.questionNumbers { answers[n] = session.answers[n] ?? "" }
        let obj: [String: Any] = ["answers": answers, "locked": session.phase == .review, "review": review,
                                  "focus": session.focusedQuestion ?? only ?? ""]
        let d = (try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys])) ?? Data("{}".utf8)
        return String(data: d, encoding: .utf8) ?? "{}"
    }
}

// MARK: - 题号徽标

struct QNumber: View {
    let number: String
    var state: Bool? = nil
    var tint: Color

    var body: some View {
        Text(number)
            .font(.system(size: 12, weight: .bold, design: .rounded))
            .foregroundStyle(.white)
            .frame(minWidth: 24, minHeight: 24)
            .padding(.horizontal, 3)
            .background(Circle().fill((state.map { $0 ? Color.correct : Color.wrong } ?? tint).gradient))
            .contentTransition(.symbolEffect(.replace))
    }
}

struct OptionsBox: View {
    let options: [Option]
    let tint: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(options) { o in
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(o.label).font(.system(.body, design: .rounded).weight(.bold)).foregroundStyle(tint).frame(minWidth: 26, alignment: .leading)
                    Text(HTMLText.attributed(o.text))
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(tint.opacity(0.07), in: .rect(cornerRadius: 14))
    }
}

// MARK: - 单选

struct SingleChoiceView: View {
    let question: Question
    let session: ExamSession
    let tint: Color
    var onLocate: (Question) -> Void
    var onDispute: ((String) -> Void)?

    var body: some View {
        let outcome = session.outcome(question.qNumber)
        let selected = session.answers[question.qNumber] ?? ""
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                QNumber(number: question.qNumber, state: outcome?.hasKey == true ? outcome?.isCorrect : nil, tint: tint)
                Text(HTMLText.attributed(question.text)).font(.body.weight(.medium))
            }
            VStack(spacing: 6) {
                ForEach(question.options) { opt in
                    let isSel = selected.uppercased() == opt.label.uppercased()
                    let isRight = outcome.map { Grader.optionMatches(user: opt.label, key: $0.right, options: question.options) } ?? false
                    OptionRow(label: opt.label, text: opt.text, selected: isSel, right: outcome == nil ? nil : isRight, tint: tint) {
                        withAnimation(.snappy) { session.setAnswer(question.qNumber, isSel ? "" : opt.label) }
                    }
                }
            }
            .padding(.leading, 34)
            if let outcome {
                ReviewRow(number: question.qNumber, question: question, outcome: outcome, options: question.options, tint: tint,
                          session: session, compact: true, onLocate: onLocate, onDispute: onDispute)
                    .padding(.leading, 34)
            }
        }
    }
}

struct OptionRow: View {
    let label: String
    let text: String
    let selected: Bool
    let right: Bool?
    let tint: Color
    let action: () -> Void
    @State private var hover = false

    private var color: Color {
        if let right {
            if right { return .correct }
            if selected { return .wrong }
        }
        return tint
    }

    var body: some View {
        Button(action: action) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(label)
                    .font(.system(size: 13, weight: .bold, design: .rounded))
                    .frame(width: 26, height: 26)
                    .foregroundStyle(selected || right == true ? .white : color)
                    .background(Circle().fill(selected || right == true ? AnyShapeStyle(color.gradient) : AnyShapeStyle(color.opacity(0.12))))
                Text(HTMLText.attributed(text)).frame(maxWidth: .infinity, alignment: .leading)
                if let right {
                    if right { Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.correct) }
                    else if selected { Image(systemName: "xmark.circle.fill").foregroundStyle(Color.wrong) }
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: 14)
                    .fill(selected || right == true ? color.opacity(0.12) : (hover ? Color.primary.opacity(0.04) : .clear))
            )
            .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(selected ? color.opacity(0.5) : .clear, lineWidth: 1))
            .contentShape(.rect(cornerRadius: 14))
        }
        .buttonStyle(.plain)
        .disabled(right != nil)
        .onHover { hover = $0 }
    }
}

// MARK: - 判断题

struct JudgmentView: View {
    let question: Question
    let session: ExamSession
    let tint: Color
    var onLocate: (Question) -> Void
    var onDispute: ((String) -> Void)?

    var body: some View {
        let outcome = session.outcome(question.qNumber)
        let selected = session.answers[question.qNumber] ?? ""
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                QNumber(number: question.qNumber, state: outcome?.hasKey == true ? outcome?.isCorrect : nil, tint: tint)
                Text(HTMLText.attributed(question.text)).font(.body)
            }
            HStack(spacing: 8) {
                ForEach(question.options) { opt in
                    let isSel = selected == opt.label
                    let isRight = outcome.map { Grader.optionMatches(user: opt.label, key: $0.right, options: question.options) }
                    let color: Color = isRight == true ? .correct : (isRight == false && isSel ? .wrong : tint)
                    Button {
                        withAnimation(.snappy) { session.setAnswer(question.qNumber, isSel ? "" : opt.label) }
                    } label: {
                        Text(opt.text)
                            .font(.callout.weight(.semibold))
                            .padding(.horizontal, 14).padding(.vertical, 6)
                            .foregroundStyle(isSel || isRight == true ? .white : color)
                            .background(Capsule().fill(isSel || isRight == true ? AnyShapeStyle(color.gradient) : AnyShapeStyle(color.opacity(0.1))))
                    }
                    .buttonStyle(.plain)
                    .disabled(outcome != nil)
                }
            }
            .padding(.leading, 34)
            if let outcome {
                ReviewRow(number: question.qNumber, question: question, outcome: outcome, options: question.options, tint: tint,
                          session: session, compact: true, onLocate: onLocate, onDispute: onDispute)
                    .padding(.leading, 34)
            }
        }
    }
}

// MARK: - 多选（几个题号共享一组选项）

struct MultipleChoiceView: View {
    let group: QuestionGroup
    let session: ExamSession
    let tint: Color
    var onLocate: (Question) -> Void
    var onDispute: ((String) -> Void)?

    var body: some View {
        let nums = group.questionNumbers
        let first = group.questions.first
        let options = group.questions.first(where: { !$0.options.isEmpty })?.options ?? group.options
        let selected = Set(nums.compactMap { session.answers[$0] }.filter { !$0.isEmpty })
        let reviewing = session.phase == .review && Grader.completeKeys(session.keys, for: nums)
        let rightSet = Set(nums.compactMap { session.keys[$0]?.uppercased() })
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                ForEach(nums, id: \.self) { n in
                    QNumber(number: n, state: reviewing ? session.outcome(n)?.isCorrect : nil, tint: tint)
                }
                Text(HTMLText.attributed(first?.text)).font(.body.weight(.medium))
            }
            Text("选择 \(nums.count) 项（已选 \(selected.count)）").font(.caption).foregroundStyle(.secondary).padding(.leading, 4)
            VStack(spacing: 6) {
                ForEach(options) { opt in
                    let isSel = selected.contains(opt.label)
                    OptionRow(label: opt.label, text: opt.text, selected: isSel,
                              right: reviewing ? rightSet.contains(opt.label.uppercased()) : nil, tint: tint) {
                        toggle(opt.label, nums: nums, selected: selected)
                    }
                }
            }
            if reviewing, let q = first, let o = session.outcome(q.qNumber) {
                ReviewRow(number: nums.joined(separator: "–"), question: q,
                          outcome: QuestionOutcome(qNumber: q.qNumber,
                                                   user: nums.compactMap { session.answers[$0] }.filter { !$0.isEmpty }.sorted().joined(separator: ", "),
                                                   right: rightSet.sorted().joined(separator: ", "),
                                                   isCorrect: nums.allSatisfy { session.outcome($0)?.isCorrect == true },
                                                   typeKey: o.typeKey, typeName: o.typeName),
                          options: options, tint: tint, session: session, compact: true, onLocate: onLocate, onDispute: onDispute)
            }
        }
    }

    private func toggle(_ label: String, nums: [String], selected: Set<String>) {
        var s = selected
        if s.contains(label) { s.remove(label) } else if s.count < nums.count { s.insert(label) } else { return }
        let sorted = s.sorted()
        withAnimation(.snappy) {
            for (i, n) in nums.enumerated() { session.setAnswer(n, i < sorted.count ? sorted[i] : "") }
        }
    }
}

// MARK: - 网格题（地图题、段落信息匹配）

struct GridMatchView: View {
    let group: QuestionGroup
    let numbers: [String]
    let session: ExamSession
    let tint: Color
    var onLocate: (Question) -> Void
    var onDispute: ((String) -> Void)?
    @State private var zoom = false

    var body: some View {
        let letters = group.gridLetters
        VStack(alignment: .leading, spacing: 14) {
            if let url = group.imageURL {
                AsyncImage(url: url) { img in
                    img.resizable().scaledToFit()
                } placeholder: {
                    RoundedRectangle(cornerRadius: 14).fill(.quaternary).frame(height: 220).overlay(ProgressView())
                }
                .frame(maxHeight: zoom ? 640 : 340)
                .clipShape(.rect(cornerRadius: 14))
                .onTapGesture { withAnimation(.spring) { zoom.toggle() } }
                .help("点击放大/缩小")
            }
            Grid(alignment: .leading, horizontalSpacing: 6, verticalSpacing: 8) {
                GridRow {
                    Text("")
                    Text("")
                    ForEach(letters, id: \.self) { l in
                        Text(l).font(.caption.weight(.bold)).foregroundStyle(.secondary).frame(width: 28)
                    }
                }
                ForEach(group.questions.filter { numbers.contains($0.qNumber) }) { q in
                    let outcome = session.outcome(q.qNumber)
                    let sel = session.answers[q.qNumber] ?? ""
                    GridRow {
                        QNumber(number: q.qNumber, state: outcome?.hasKey == true ? outcome?.isCorrect : nil, tint: tint)
                        Text(HTMLText.attributed(q.text)).frame(minWidth: 160, maxWidth: 360, alignment: .leading)
                        ForEach(letters, id: \.self) { l in
                            let isSel = sel.uppercased() == l.uppercased()
                            let isRight = outcome.map { Grader.optionMatches(user: l, key: $0.right, options: q.options) } ?? false
                            Button {
                                withAnimation(.snappy) { session.setAnswer(q.qNumber, isSel ? "" : l) }
                            } label: {
                                Circle()
                                    .fill(isSel ? AnyShapeStyle((outcome == nil ? tint : (isRight ? Color.correct : Color.wrong)).gradient)
                                                : AnyShapeStyle(Color.primary.opacity(0.06)))
                                    .overlay(Circle().strokeBorder(isRight && outcome != nil ? Color.correct : .clear, lineWidth: 2))
                                    .frame(width: 22, height: 22)
                                    .frame(width: 28)
                                    .contentShape(.rect)
                            }
                            .buttonStyle(.plain)
                            .disabled(outcome != nil)
                        }
                    }
                    if let outcome {
                        GridRow {
                            Text("")
                            ReviewRow(number: q.qNumber, question: q, outcome: outcome, options: q.options, tint: tint,
                                      session: session, compact: true, onLocate: onLocate, onDispute: onDispute)
                                .gridCellColumns(letters.count + 1)
                        }
                    }
                }
            }
        }
    }
}

// MARK: - 未知题型兜底

struct FallbackInputs: View {
    let numbers: [String]
    let session: ExamSession

    var body: some View {
        VStack(alignment: .leading) {
            ForEach(numbers, id: \.self) { n in
                HStack {
                    Text(n).font(.headline).frame(width: 30)
                    TextField("答案", text: Binding(get: { session.answers[n] ?? "" }, set: { session.setAnswer(n, $0) }))
                        .textFieldStyle(.roundedBorder)
                        .frame(maxWidth: 260)
                }
            }
        }
    }
}

// MARK: - 复盘：答案、解析、定位、存疑

struct ReviewRow: View {
    let number: String
    let question: Question?
    let outcome: QuestionOutcome
    let options: [Option]
    let tint: Color
    let session: ExamSession
    var compact = false
    var onLocate: (Question) -> Void
    var onDispute: ((String) -> Void)?
    @Environment(AppModel.self) private var app
    @Environment(\.reviewCompact) private var compactControls
    @State private var editingNote = false

    private var expanded: Bool { session.expandedAnalyses.contains(number) }
    private var note: String? { session.notes[number] }

    /// 题目笔记：手写，或从 Claude 的讲解里存过来
    private var noteButton: some View {
        Button { editingNote = true } label: {
            Image(systemName: note == nil ? "note.text.badge.plus" : "note.text")
                .foregroundStyle(note == nil ? AnyShapeStyle(.secondary) : AnyShapeStyle(tint))
        }
        .buttonStyle(.borderless)
        .help(note == nil ? "给这题记笔记" : "编辑这题的笔记")
        .popover(isPresented: $editingNote, arrowEdge: .bottom) {
            QuestionNoteEditor(initial: note ?? "", isPresented: $editingNote) { text in
                app.study.setQuestionNote(unitId: session.unit.id, qNumber: number, text: text)
                let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
                withAnimation(.snappy) {
                    session.notes[number] = t.isEmpty ? nil : t
                    if !t.isEmpty { session.expandedAnalyses.insert(number) }
                }
                app.refresh()
            }
        }
    }

    /// 错因标签：复盘时标注，统计页按原因汇总
    private func causeMenu(labels: Bool) -> some View {
        let current = session.causes[number]
        return Menu {
            ForEach(WrongCause.allCases) { c in
                Button { setCause(c.rawValue) } label: { Label(c.rawValue, systemImage: c.symbol) }
            }
            if current != nil {
                Divider()
                Button("清除错因") { setCause(nil) }
            }
        } label: {
            if let current {
                if labels {
                    Pill(text: current, symbol: WrongCause(rawValue: current)?.symbol, color: .orange)
                } else {
                    Image(systemName: WrongCause(rawValue: current)?.symbol ?? "tag.fill").foregroundStyle(.orange)
                }
            } else {
                Label("错因", systemImage: "tag").labelStyle(labels ? AnyLabelStyle(.titleAndIcon) : AnyLabelStyle(.iconOnly))
            }
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help(current.map { "错因：\($0)" } ?? "标注这题为什么错，统计页会汇总")
    }

    private func setCause(_ c: String?) {
        withAnimation(.snappy) { session.causes[number] = c }
        app.study.setCause(unitId: session.unit.id, qNumber: number, channel: session.unit.channel, cause: c)
        app.refresh()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                if !compact { QNumber(number: number, state: outcome.hasKey ? outcome.isCorrect : nil, tint: tint) }
                if outcome.hasKey {
                    Image(systemName: outcome.isCorrect ? "checkmark.seal.fill" : "xmark.seal.fill")
                        .foregroundStyle(outcome.isCorrect ? Color.correct : Color.wrong)
                        .symbolEffect(.bounce, value: outcome.isCorrect)
                    if !outcome.isCorrect {
                        Text("你的答案：\(outcome.user.isEmpty ? "未作答" : displayUser)")
                            .foregroundStyle(.secondary)
                        Text("正确答案：\(Grader.displayKey(outcome.right, options: options))")
                            .fontWeight(.semibold)
                            .foregroundStyle(Color.correct)
                    } else {
                        Text("正确").foregroundStyle(Color.correct).fontWeight(.semibold)
                    }
                } else {
                    Image(systemName: "key.slash").foregroundStyle(.secondary)
                    Text("答案还没同步").foregroundStyle(.secondary)
                }
                Spacer(minLength: 4)
                // 题目栏窄的时候（比如开着 Claude 侧边栏）按钮只留图标；由外层按宽度决定，避免每行量两遍
                controls(labels: !compactControls)
            }
            .font(.callout)
            if expanded {
                VStack(alignment: .leading, spacing: 8) {
                    if let q = question, !q.analyses.isEmpty {
                        VStack(alignment: .leading, spacing: 10) {
                            ForEach(q.analyses) { a in
                                HStack(alignment: .firstTextBaseline, spacing: 10) {
                                    Pill(text: a.label, color: tint)
                                    Text(HTMLText.attributed(a.content)).font(.callout).textSelection(.enabled)
                                }
                            }
                        }
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(tint.opacity(0.06), in: .rect(cornerRadius: 12))
                    }
                    if let note { noteBox(note) }
                }
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .padding(compact ? 0 : 10)
        .background(compact ? Color.clear : Color.primary.opacity(0.03), in: .rect(cornerRadius: 12))
        .id("review-" + number)
    }

    @ViewBuilder private func controls(labels: Bool) -> some View {
        let style = labels ? AnyLabelStyle(.titleAndIcon) : AnyLabelStyle(.iconOnly)
        HStack(spacing: labels ? 10 : 8) {
            if outcome.hasKey, let q = question, let w = AnswerWord.word(from: outcome.right) { answerWordButton(w, q) }
            if outcome.hasKey && !outcome.isCorrect { causeMenu(labels: labels) }
            if let q = question, q.evidence != nil {
                Button { onLocate(q) } label: { Label("定位", systemImage: session.isListening ? "waveform" : "text.viewfinder") }
                    .buttonStyle(.borderless)
                    .labelStyle(style)
                    .help(session.isListening ? "播放出题的那几句" : "在原文中高亮出处")
            }
            noteButton
            if !(question?.analyses.isEmpty ?? true) || note != nil {
                let what = (question?.analyses.isEmpty ?? true) ? "笔记" : "解析"
                Button {
                    withAnimation(.snappy) {
                        if expanded { session.expandedAnalyses.remove(number) } else { session.expandedAnalyses.insert(number) }
                    }
                } label: { Label(expanded ? "收起\(what)" : what, systemImage: expanded ? "lightbulb.fill" : "lightbulb") }
                    .buttonStyle(.borderless)
                    .labelStyle(style)
                    .help(expanded ? "收起\(what)" : "展开\(what)")
            }
            if let onDispute, outcome.hasKey {
                Menu {
                    Button("答案存疑，重新核对这一篇") { onDispute(question?.qNumber ?? number) }
                } label: { Image(systemName: "flag") }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .help("觉得答案有误时，重新从题库核对")
            }
        }
        .fixedSize()
    }

    private func noteBox(_ note: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Label("我的笔记", systemImage: "note.text").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                Spacer()
                Button("编辑") { editingNote = true }.buttonStyle(.borderless).font(.caption)
            }
            MarkdownBlocks(text: note, spacing: 5)
                .font(.callout)
                .textSelection(.enabled)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.yellow.opacity(0.09), in: .rect(cornerRadius: 12))
    }

    /// 把这题的答案词加入单词本
    private func answerWordButton(_ w: String, _ q: Question) -> some View {
        let k = Lexicon.key(w)
        let done = session.collected.contains(k) ||
            Lexicon.resolve(w, sentence: nil).map { $0.key != k && session.collected.contains($0.key) } == true
        return Button {
            let title = session.summary?.title ?? session.unit.title
            app.captureVocab(AnswerWord.capture(w, question: q, session: session, title: title), scope: "exam-" + session.unit.id)
        } label: {
            Image(systemName: done ? "character.book.closed.fill" : "character.book.closed")
                .foregroundStyle(done ? AnyShapeStyle(tint) : AnyShapeStyle(.secondary))
        }
        .buttonStyle(.borderless)
        .disabled(done)
        .help(done ? "已在单词本" : "把答案词“\(w)”加入单词本")
    }

    private var displayUser: String {
        if let o = options.first(where: { $0.label == outcome.user }),
           ["TRUE", "FALSE", "NOT GIVEN", "YES", "NO"].contains(o.text.uppercased()) { return o.text }
        return outcome.user
    }
}


/// 题目笔记编辑框
struct QuestionNoteEditor: View {
    let initial: String
    @Binding var isPresented: Bool
    let onSave: (String) -> Void
    @State private var text = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("这题的笔记").font(.headline)
            TextEditor(text: $text)
                .font(.callout)
                .scrollContentBackground(.hidden)
                .padding(6)
                .background(.background.opacity(0.6), in: .rect(cornerRadius: 10))
                .frame(width: 440, height: 240)
            HStack {
                if !initial.isEmpty {
                    Button("删除笔记", role: .destructive) { onSave(""); isPresented = false }
                }
                Spacer()
                Button("取消") { isPresented = false }
                Button("保存") { onSave(text); isPresented = false }
                    .buttonStyle(.glassProminent)
                    .keyboardShortcut(.return, modifiers: .command)
            }
        }
        .padding(14)
        .onAppear { text = initial }
    }
}


/// 让 labelStyle 能按条件切换
struct AnyLabelStyle: LabelStyle {
    private let make: (Configuration) -> AnyView
    init<S: LabelStyle>(_ style: S) { make = { AnyView(style.makeBody(configuration: $0)) } }
    func makeBody(configuration: Configuration) -> some View { make(configuration) }
}


extension EnvironmentValues {
    /// 复盘行是否只显示图标按钮
    @Entry var reviewCompact = false
}
