import Foundation

/// 把一篇题整理成发给 Claude 的上下文：原文（带句子编号）、题目、选项、学生答案、标准答案、解析
enum ClaudeContext {
    static func build(_ s: ExamSession, title: String) -> String {
        var out: [String] = []
        let part = s.summary?.partNo ?? s.unit.parts.first?.partNum ?? ""
        out.append("# 题目：雅思\(s.isListening ? "听力" : "阅读") \(part) · \(title)")
        if let zh = s.summary?.titleZh, !zh.isEmpty { out.append("中文标题：\(zh)") }

        out.append("\n# \(s.isListening ? "录音原文" : "阅读原文")（[编号] 为句子序号）")
        if let doc = s.document {
            if let t = doc.title, !t.isEmpty, !s.isListening { out.append(t) }
            for seg in doc.segments {
                var line = ""
                if let sp = seg.speaker, !sp.isEmpty { line += "\(sp): " }
                line += seg.sentences.map { "[\($0.index)] \($0.text)" }.joined(separator: " ")
                out.append(line)
            }
        } else if let html = s.unit.parts.first?.articleHTML {
            out.append(HTMLText.plain(html))
        }

        out.append("\n# 题目与作答")
        for g in s.unit.groups {
            var head = "\n## \(g.qRange.map { "Questions \($0)" } ?? "") \(g.displayTypeName)"
            if let t = g.title, !t.isEmpty { head += "\n" + HTMLText.plain(t) }
            if let d = g.typeDescription, !d.isEmpty { head += "\n" + HTMLText.plain(d) }
            out.append(head)
            if let html = g.contentHTML, !html.isEmpty {
                let withGaps = html.replacingOccurrences(of: #"<input[^>]*placeholder="(\d+)"[^>]*>"#,
                                                         with: " ____($1)____ ", options: .regularExpression)
                out.append(HTMLText.plain(withGaps))
            }
            if !g.options.isEmpty {
                out.append(g.options.map { "\($0.label). \(HTMLText.plain($0.text))" }.joined(separator: "\n"))
            }
            for q in g.questions {
                var lines = ["Q\(q.qNumber)" + ((q.text ?? "").isEmpty ? "" : " " + HTMLText.plain(q.text))]
                if !q.options.isEmpty {
                    lines.append(q.options.map { "  \($0.label). \(HTMLText.plain($0.text))" }.joined(separator: "\n"))
                }
                let o = s.outcomes[q.qNumber]
                let user = (o?.user ?? s.answers[q.qNumber] ?? "").trimmingCharacters(in: .whitespaces)
                var status = "  学生答案：\(user.isEmpty ? "未作答" : user)"
                if let key = s.keys[q.qNumber], !key.isEmpty {
                    status += "；标准答案：\(key.replacingOccurrences(of: "|", with: " / "))；\(o?.isCorrect == true ? "答对" : "答错")"
                }
                if let r = q.evidence { status += "；出处句 [\(r.lowerBound)\(r.count > 1 ? "-\(r.upperBound)" : "")]" }
                if let cause = s.causes[q.qNumber] { status += "；学生标注的失分原因：\(cause)" }
                lines.append(status)
                for a in q.analyses {
                    let t = HTMLText.plain(a.content)
                    if !t.isEmpty { lines.append("  \(a.label)：\(t)") }
                }
                out.append(lines.joined(separator: "\n"))
            }
        }
        return out.joined(separator: "\n")
    }
}
