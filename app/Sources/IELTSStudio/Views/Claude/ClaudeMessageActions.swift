import AppKit
import SwiftUI

/// 从 Claude 的回答里取题号、某一题的那一段，以及加粗的英文词组
enum ClaudeExtract {
    /// 回答里提到的题号，按出现顺序
    static func questions(in text: String, valid: [String]) -> [String] {
        let validSet = Set(valid)
        var out: [String] = []
        for m in text.matches(of: #/(?:[Qq]\s*(\d{1,2})(?!\d))|(?:第\s*(\d{1,2})\s*题)/#) {
            guard let n = (m.1 ?? m.2).map(String.init), validSet.contains(n), !out.contains(n) else { continue }
            out.append(n)
        }
        return out
    }

    /// 行首是题号（Q3、**Q3**、### 第 3 题）时返回题号
    private static func leadingQuestion(_ line: String) -> String? {
        let l = line.trimmingCharacters(in: CharacterSet(charactersIn: "#*-•> ").union(.whitespaces))
        if let m = l.firstMatch(of: #/^[Qq]\s*(\d{1,2})(?!\d)/#) { return String(m.1) }
        if let m = l.firstMatch(of: #/^第\s*(\d{1,2})\s*题/#) { return String(m.1) }
        return nil
    }

    /// 一条回答逐题讲了好几题时，只取讲这一题的那一段；否则取全文
    static func section(of text: String, for q: String) -> String {
        let lines = text.components(separatedBy: "\n")
        let heads = lines.enumerated().compactMap { i, l in leadingQuestion(l).map { (i, $0) } }
        guard Set(heads.map(\.1)).count >= 2, let k = heads.firstIndex(where: { $0.1 == q }) else {
            return text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let from = heads[k].0
        let to = heads[(k + 1)...].first(where: { $0.1 != q })?.0 ?? lines.count
        return lines[from..<to].joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    struct Term: Identifiable, Hashable {
        var phrase: String
        var gloss: String
        var id: String { phrase.lowercased() }
    }

    /// 加粗的英文词或词组，连同同一行后面的中文意思
    static func terms(in text: String) -> [Term] {
        var out: [Term] = []
        for line in text.components(separatedBy: "\n") {
            for m in line.matches(of: #/\*\*([^*\n]{2,60})\*\*/#) {
                let phrase = String(m.1).trimmingCharacters(in: .whitespaces)
                    .trimmingCharacters(in: CharacterSet(charactersIn: ".,;:：，。"))
                guard isEnglishTerm(phrase), !out.contains(where: { $0.id == phrase.lowercased() }) else { continue }
                var rest = String(line[m.range.upperBound...])
                // 只认“**词**：意思”这种写法，粗体后面接着正文的不算释义
                guard rest.range(of: #"^\s*[：:—–\-]"#, options: .regularExpression) != nil else {
                    out.append(Term(phrase: phrase, gloss: ""))
                    continue
                }
                rest = rest.replacingOccurrences(of: #"^[\s：:—–\-]+"#, with: "", options: .regularExpression)
                for sep in ["｜", "|", "原文", "原句", "例句", "（原", "(原", "→"] {
                    if let r = rest.range(of: sep) { rest = String(rest[..<r.lowerBound]) }
                }
                rest = rest.replacingOccurrences(of: "**", with: "")
                    .trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: "；;，,。()（）")))
                let gloss = rest.range(of: #"\p{Han}"#, options: .regularExpression) != nil ? String(rest.prefix(40)) : ""
                out.append(Term(phrase: phrase, gloss: gloss))
            }
        }
        return Array(out.prefix(16))
    }

    static func isEnglishTerm(_ s: String) -> Bool {
        guard s.range(of: #"^[A-Za-z][A-Za-z'’\- ]*[A-Za-z]$"#, options: .regularExpression) != nil else { return false }
        let n = s.split(separator: " ").count
        // 全大写的是 TRUE / NOT GIVEN / TR 这类标签
        return (1...6).contains(n) && s != s.uppercased()
    }
}

/// 每条 Claude 回答下面的一行操作：存为题目笔记、把加粗的词收进单词本、复制
struct ClaudeMessageActions: View {
    let text: String
    let session: ExamSession
    let title: String
    let tint: Color
    var isLast = false
    @Environment(AppModel.self) private var app
    @State private var feedback: String?
    @State private var showVocab = false
    @State private var picks: Set<String> = []

    private var wrong: [String] {
        session.outcomes.values.filter { $0.hasKey && !$0.isCorrect }.map(\.qNumber)
            .sorted { (Int($0) ?? 0) < (Int($1) ?? 0) }
    }

    /// 菜单里优先列出：回答提到的题、当前选中的题、做错的题
    private var candidates: [String] {
        var out = ClaudeExtract.questions(in: text, valid: session.unit.questionNumbers)
        if let f = session.focusedQuestion, !out.contains(f) { out.append(f) }
        for q in wrong where !out.contains(q) { out.append(q) }
        return Array(out.prefix(8))
    }

    private var terms: [ClaudeExtract.Term] { ClaudeExtract.terms(in: text) }

    var body: some View {
        HStack(spacing: 14) {
            Menu {
                Section("存到这题的笔记") {
                    ForEach(candidates, id: \.self) { q in
                        Button("Q\(q)" + (session.notes[q] == nil ? "" : "（追加）")) { saveNote(q) }
                    }
                }
                let others = session.unit.questionNumbers.filter { !candidates.contains($0) }
                if !others.isEmpty {
                    Menu("其他题") {
                        ForEach(others, id: \.self) { q in Button("Q\(q)") { saveNote(q) } }
                    }
                }
            } label: {
                Label("存为笔记", systemImage: "note.text.badge.plus").font(.caption)
            }
            .controlSize(.small)
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("把这段讲解存进题目笔记，复盘和错题复习时都能看到")

            if !terms.isEmpty {
                Button {
                    picks = defaultPicks
                    showVocab = true
                } label: {
                    Label("收词（\(terms.count)）", systemImage: "character.book.closed")
                }
                .buttonStyle(.borderless)
                .help("把回答里加粗的英文词组加入单词本")
                .popover(isPresented: $showVocab, arrowEdge: .bottom) { vocabPicker }
            }

            Button {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(text, forType: .string)
                flash("已复制")
            } label: { Label("复制", systemImage: "doc.on.doc") }
                .buttonStyle(.borderless)

            if let feedback {
                Text(feedback).foregroundStyle(Color.correct).transition(.opacity)
            }
            Spacer(minLength: 0)
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .task {
            // 调试用：启动参数 -claudeDemoActions YES，把最后一条回答存为笔记并收词
            guard isLast, UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)["claudeDemoActions"] != nil
            else { return }
            session.showResult = false
            if let q = candidates.first { saveNote(q) }
            picks = defaultPicks
            addPicked()
        }
    }

    private var vocabPicker: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("加入单词本").font(.headline)
            VStack(alignment: .leading, spacing: 8) {
                ForEach(terms) { t in
                    let done = isCollected(t)
                    Toggle(isOn: Binding(get: { picks.contains(t.id) },
                                         set: { on in if on { picks.insert(t.id) } else { picks.remove(t.id) } })) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(t.phrase).fontWeight(.medium)
                            if done || !t.gloss.isEmpty {
                                Text(done ? "已在单词本" : t.gloss).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                    .toggleStyle(.checkbox)
                    .disabled(done)
                }
            }
            HStack {
                Text("出处记为本篇里出现它的那一句").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("加入 \(picks.count) 个") { addPicked() }
                    .buttonStyle(.glassProminent)
                    .tint(tint)
                    .disabled(picks.isEmpty)
            }
        }
        .padding(14)
        .frame(width: 360)
    }

    /// 默认只勾带中文释义的（“值得积累”这类列表），讲题时加粗的原句片段留给自己勾
    private var defaultPicks: Set<String> {
        Set(terms.filter { !isCollected($0) && !$0.gloss.isEmpty }.map(\.id))
    }

    private func isCollected(_ t: ClaudeExtract.Term) -> Bool {
        session.collected.contains(Lexicon.key(t.phrase))
    }

    private func saveNote(_ q: String) {
        let part = ClaudeExtract.section(of: text, for: q)
        let full = app.study.appendQuestionNote(unitId: session.unit.id, qNumber: q, text: part)
        withAnimation(.snappy) {
            session.notes[q] = full
            session.expandedAnalyses.insert(q)
        }
        session.scrollToReview = q
        app.refresh()
        flash("已存到 Q\(q) 的笔记")
    }

    private func addPicked() {
        var n = 0
        let doc = session.document
        for t in terms where picks.contains(t.id) {
            var c = VocabCapture(text: t.phrase, sentence: nil)
            c.unitId = session.unit.id
            c.channel = session.unit.channel
            c.title = title
            c.part = session.summary?.partNo ?? session.unit.parts.first?.partNum ?? ""
            if let s = doc?.sentences.first(where: { $0.text.range(of: t.phrase, options: [.caseInsensitive, .diacriticInsensitive]) != nil }) {
                c.sentence = s.text
                c.sentenceIndex = s.index
                c.kind = .text
                if session.isListening { c.audioStart = s.start; c.audioEnd = s.end }
            } else {
                c.kind = .manual
            }
            guard let added = app.captureVocab(c, scope: "exam-" + session.unit.id, announce: false) else { continue }
            if (added.brief ?? "").isEmpty, !t.gloss.isEmpty { app.study.setVocabBrief(added.key, t.gloss) }
            session.collected.insert(added.key)
            n += 1
        }
        showVocab = false
        picks = []
        flash(n > 0 ? "已加入 \(n) 个词" : "没有加入新词")
    }

    private func flash(_ s: String) {
        withAnimation(.snappy) { feedback = s }
        Task {
            try? await Task.sleep(for: .seconds(3))
            withAnimation(.snappy) { if feedback == s { feedback = nil } }
        }
    }
}
