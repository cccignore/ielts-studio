import SwiftUI

// MARK: - 背景：网格渐变，铺在玻璃层下面

/// 静止的网格渐变。之前用 TimelineView 每秒重画 20 次，玻璃层要跟着逐帧重新合成，
/// 空闲时也占 10% 以上 CPU，滚动和动画会被它拖慢。
struct AmbientBackground: View {
    var tint: Color = .accentColor
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let base = scheme == .dark ? Color(white: 0.08) : Color(white: 0.97)
        let dark = scheme == .dark
        MeshGradient(
            width: 3, height: 3,
            points: [
                [0, 0], [0.56, 0], [1, 0],
                [0, 0.52], [0.6, 0.45], [1, 0.5],
                [0, 1], [0.48, 1], [1, 1],
            ],
            colors: [
                base, tint.opacity(dark ? 0.28 : 0.18), base,
                tint.opacity(dark ? 0.16 : 0.10), base, Color.purple.opacity(dark ? 0.14 : 0.08),
                base, Color.cyan.opacity(dark ? 0.12 : 0.08), base,
            ]
        )
        .ignoresSafeArea()
        .allowsHitTesting(false)
    }
}

// MARK: - 玻璃卡片

struct GlassCard<Content: View>: View {
    var cornerRadius: CGFloat = 22
    var tint: Color? = nil
    var padding: CGFloat = 18
    @ViewBuilder var content: Content

    var body: some View {
        content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .glassEffect(tint.map { Glass.regular.tint($0.opacity(0.18)) } ?? .regular, in: .rect(cornerRadius: cornerRadius))
    }
}

struct SectionTitle: View {
    var title: String
    var subtitle: String? = nil
    var symbol: String? = nil

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            if let symbol { Image(systemName: symbol).foregroundStyle(.secondary) }
            Text(title).font(.title3.weight(.semibold))
            if let subtitle { Text(subtitle).font(.callout).foregroundStyle(.secondary) }
            Spacer()
        }
    }
}

struct Pill: View {
    var text: String
    var symbol: String? = nil
    var color: Color = .secondary

    var body: some View {
        HStack(spacing: 4) {
            if let symbol { Image(systemName: symbol) }
            Text(text)
        }
        .font(.caption.weight(.medium))
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .foregroundStyle(color)
        .background(color.opacity(0.12), in: Capsule())
    }
}

struct ProgressRing: View {
    var value: Double
    var color: Color
    var lineWidth: CGFloat = 6

    var body: some View {
        ZStack {
            Circle().stroke(color.opacity(0.15), lineWidth: lineWidth)
            // 进度为 0 时不画（圆头线帽会在顶端留一个点）
            Circle()
                .trim(from: 0, to: max(0, min(1, value)))
                .stroke(color.gradient, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .opacity(value > 0.001 ? 1 : 0)
        }
        .animation(.spring(duration: 0.8), value: value)
    }
}

struct EmptyState: View {
    var symbol: String
    var title: String
    var message: String

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: symbol)
                .font(.system(size: 44, weight: .light))
                .foregroundStyle(.secondary)
                .symbolEffect(.breathe, options: .repeating)
            Text(title).font(.title3.weight(.semibold))
            Text(message).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 380)
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - 简单 HTML → AttributedString（处理粗体、斜体、换行和常见实体）

enum HTMLText {
    static func plain(_ html: String?) -> String {
        guard let html else { return "" }
        var s = html.replacingOccurrences(of: #"<br\s*/?>"#, with: "\n", options: .regularExpression)
        s = s.replacingOccurrences(of: #"</p>|</div>|</li>|</tr>"#, with: "\n", options: .regularExpression)
        s = s.replacingOccurrences(of: #"<[^>]+>"#, with: "", options: .regularExpression)
        return decodeEntities(s).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func decodeEntities(_ s: String) -> String {
        var t = s
        let map = ["&nbsp;": " ", "&amp;": "&", "&lt;": "<", "&gt;": ">", "&quot;": "\"", "&#39;": "'", "&rsquo;": "’", "&lsquo;": "‘", "&ldquo;": "“", "&rdquo;": "”", "&hellip;": "…", "&ndash;": "–", "&mdash;": "—"]
        for (k, v) in map { t = t.replacingOccurrences(of: k, with: v) }
        return t
    }

    static func attributed(_ html: String?) -> AttributedString {
        guard let html, !html.isEmpty else { return AttributedString() }
        var src = html.replacingOccurrences(of: #"<br\s*/?>"#, with: "\n", options: .regularExpression)
        src = src.replacingOccurrences(of: #"</p>\s*<p[^>]*>"#, with: "\n", options: .regularExpression)
        var out = AttributedString()
        var bold = 0, italic = 0
        let scanner = Scanner(string: src)
        scanner.charactersToBeSkipped = nil
        while !scanner.isAtEnd {
            if let text = scanner.scanUpToString("<"), !text.isEmpty {
                var run = AttributedString(decodeEntities(text))
                var font = Font.body
                if bold > 0 { font = font.bold() }
                if italic > 0 { font = font.italic() }
                if bold > 0 || italic > 0 { run.font = font }
                out += run
            }
            if scanner.scanString("<") != nil {
                let tag = (scanner.scanUpToString(">") ?? "").lowercased()
                _ = scanner.scanString(">")
                let name = tag.split(whereSeparator: { $0 == " " || $0 == "/" }).first.map(String.init) ?? ""
                let closing = tag.hasPrefix("/")
                let closeName = closing ? String(tag.dropFirst()).split(separator: " ").first.map(String.init) ?? "" : name
                switch closeName {
                case "strong", "b": bold += closing ? -1 : 1
                case "i", "em": italic += closing ? -1 : 1
                default: break
                }
                bold = max(0, bold); italic = max(0, italic)
            }
        }
        return out
    }
}

extension View {
    /// 统一的“悬浮玻璃条”外观
    func floatingGlass(cornerRadius: CGFloat = 28) -> some View {
        self.glassEffect(.regular.interactive(), in: .rect(cornerRadius: cornerRadius))
    }
}

extension TimeInterval {
    var mmss: String {
        let s = Int(self)
        return String(format: "%02d:%02d", s / 60, s % 60)
    }
}
