import SwiftUI

/// 块级 Markdown：标题、列表、引用、分隔线和段落。行内的粗体、斜体和代码交给 AttributedString。
struct MarkdownBlocks: View {
    let text: String
    var spacing: CGFloat = 7

    enum Block: Hashable {
        case heading(Int, String)
        case bullet(Int, String)
        case numbered(String, String)
        case quote(String)
        case rule
        case para(String)
    }

    static func parse(_ s: String) -> [Block] {
        var out: [Block] = []
        var para: [String] = []
        func flush() {
            if !para.isEmpty { out.append(.para(para.joined(separator: "\n"))); para = [] }
        }
        for raw in s.components(separatedBy: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            let indent = raw.prefix(while: { $0 == " " || $0 == "\t" }).count
            if line.isEmpty { flush(); continue }
            if line.hasPrefix("#") {
                let level = line.prefix(while: { $0 == "#" }).count
                if level <= 6, line.dropFirst(level).first == " " {
                    flush()
                    out.append(.heading(level, String(line.dropFirst(level + 1))))
                    continue
                }
            }
            if line == "---" || line == "***" || line == "___" { flush(); out.append(.rule); continue }
            if line.hasPrefix("- ") || line.hasPrefix("* ") || line.hasPrefix("• ") {
                flush()
                out.append(.bullet(indent >= 2 ? 1 : 0, String(line.dropFirst(2))))
                continue
            }
            if let m = line.firstMatch(of: #/^(\d{1,2})[.)、]\s+(.*)$/#) {
                flush()
                out.append(.numbered(String(m.1), String(m.2)))
                continue
            }
            if line.hasPrefix(">") {
                flush()
                out.append(.quote(line.dropFirst().trimmingCharacters(in: .whitespaces)))
                continue
            }
            para.append(line)
        }
        flush()
        return out
    }

    /// 行内代码（多用来引用英文原句）不用等宽字体，改成浅色底，长句读起来不累
    static func inline(_ s: String) -> AttributedString {
        guard var a = try? AttributedString(markdown: s, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))
        else { return AttributedString(s) }
        let code = a.runs.compactMap { run -> (Range<AttributedString.Index>, InlinePresentationIntent)? in
            guard let i = run.inlinePresentationIntent, i.contains(.code) else { return nil }
            return (run.range, i)
        }
        for (r, i) in code {
            var rest = i
            rest.remove(.code)
            a[r].inlinePresentationIntent = rest.isEmpty ? nil : rest
            a[r].backgroundColor = Color.primary.opacity(0.07)
        }
        return a
    }

    var body: some View {
        VStack(alignment: .leading, spacing: spacing) {
            ForEach(Array(Self.parse(text).enumerated()), id: \.offset) { i, b in
                block(b, first: i == 0)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private func block(_ b: Block, first: Bool) -> some View {
        switch b {
        case .heading(let level, let t):
            Text(Self.inline(t))
                .font(level <= 2 ? .headline : .subheadline.weight(.semibold))
                .padding(.top, first ? 0 : 6)
        case .bullet(let level, let t):
            HStack(alignment: .firstTextBaseline, spacing: 7) {
                Text(level == 0 ? "•" : "◦").foregroundStyle(.secondary)
                Text(Self.inline(t)).frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.leading, CGFloat(level) * 16)
        case .numbered(let n, let t):
            HStack(alignment: .firstTextBaseline, spacing: 7) {
                Text("\(n).").monospacedDigit().foregroundStyle(.secondary)
                Text(Self.inline(t)).frame(maxWidth: .infinity, alignment: .leading)
            }
        case .quote(let t):
            Text(Self.inline(t))
                .foregroundStyle(.secondary)
                .padding(.leading, 10)
                .overlay(alignment: .leading) { Capsule().fill(.tertiary).frame(width: 3) }
        case .rule:
            Divider().padding(.vertical, 2)
        case .para(let t):
            Text(Self.inline(t)).frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
