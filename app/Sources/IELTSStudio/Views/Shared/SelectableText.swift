import AppKit
import SwiftUI

/// 可选中、可收词的原文段落（NSTextView）。
/// 选中文字后右键「加入单词本」或按 ⌘D；单击句子可回调（听力原文用来播放这一句）。
/// 已收进单词本的词显示虚线下划线。
struct SelectableText: NSViewRepresentable {
    struct Run: Hashable {
        var text: String
        var tag: Int?
        var highlight = false
        var dim = false
    }

    var runs: [Run]
    var font: NSFont
    var color: NSColor = .labelColor
    var dimColor: NSColor = .secondaryLabelColor
    var lineSpacing: CGFloat = 0
    var highlightColor: NSColor = .controlAccentColor.withAlphaComponent(0.2)
    var markColor: NSColor = .systemOrange
    var marked: Set<String> = []
    var onCapture: (_ text: String, _ tag: Int?) -> Void
    var onClick: ((_ tag: Int?) -> Void)?
    var onAsk: ((_ text: String, _ tag: Int?) -> Void)?

    static let tagKey = NSAttributedString.Key("ieltsSentenceTag")

    func makeNSView(context: Context) -> CaptureTextView {
        let tv = CaptureTextView(frame: .zero)
        tv.isEditable = false
        tv.isSelectable = true
        tv.drawsBackground = false
        tv.isRichText = true
        tv.textContainerInset = .zero
        tv.textContainer?.lineFragmentPadding = 0
        tv.textContainer?.widthTracksTextView = true
        tv.isVerticallyResizable = false
        tv.isHorizontallyResizable = false
        tv.linkTextAttributes = [:]
        tv.setContentHuggingPriority(.defaultLow, for: .horizontal)
        tv.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return tv
    }

    func updateNSView(_ tv: CaptureTextView, context: Context) {
        tv.onCapture = onCapture
        tv.onClick = onClick
        tv.onAsk = onAsk
        let sig = Signature(runs: runs, font: font, color: color, dim: dimColor, spacing: lineSpacing,
                            hl: highlightColor, mark: markColor, marked: marked)
        guard tv.signature != sig else { return }
        tv.signature = sig
        tv.textStorage?.setAttributedString(attributed())
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView tv: CaptureTextView, context: Context) -> CGSize? {
        let width = max(40, proposal.width ?? 600)
        guard let lm = tv.layoutManager, let tc = tv.textContainer else { return nil }
        tc.containerSize = NSSize(width: width, height: .greatestFiniteMagnitude)
        lm.ensureLayout(for: tc)
        let h = lm.usedRect(for: tc).height
        // 探测完把容器宽度还原成视图当前宽度，否则实际排版会沿用探测时的宽度
        if tv.frame.width > 0 { tc.containerSize = NSSize(width: tv.frame.width, height: .greatestFiniteMagnitude) }
        return CGSize(width: width, height: ceil(h) + 1)
    }

    private func attributed() -> NSAttributedString {
        let para = NSMutableParagraphStyle()
        para.lineSpacing = lineSpacing
        let out = NSMutableAttributedString()
        for r in runs {
            var attrs: [NSAttributedString.Key: Any] = [
                .font: font, .foregroundColor: r.dim ? dimColor : color, .paragraphStyle: para,
            ]
            if let t = r.tag { attrs[Self.tagKey] = t }
            if r.highlight {
                attrs[.backgroundColor] = highlightColor
                attrs[.underlineStyle] = NSUnderlineStyle.single.rawValue
                attrs[.underlineColor] = highlightColor.withAlphaComponent(1)
            }
            out.append(NSAttributedString(string: r.text, attributes: attrs))
        }
        if !marked.isEmpty { markWords(in: out) }
        return out
    }

    /// 给已收的词加虚线下划线（按小写词形匹配，短语整体匹配）
    private func markWords(in s: NSMutableAttributedString) {
        let text = s.string as NSString
        let words = marked.filter { !$0.contains(" ") }
        let phrases = marked.filter { $0.contains(" ") }
        text.enumerateSubstrings(in: NSRange(location: 0, length: text.length), options: .byWords) { sub, range, _, _ in
            guard let w = sub?.lowercased().replacingOccurrences(of: "’", with: "'"), words.contains(w) else { return }
            self.underline(s, range)
        }
        let lower = text.lowercased as NSString
        for p in phrases {
            var r = lower.range(of: p)
            while r.location != NSNotFound {
                underline(s, r)
                let next = r.location + r.length
                r = lower.range(of: p, range: NSRange(location: next, length: lower.length - next))
            }
        }
    }

    private func underline(_ s: NSMutableAttributedString, _ r: NSRange) {
        s.addAttributes([
            .underlineStyle: NSUnderlineStyle.single.rawValue | NSUnderlineStyle.patternDot.rawValue,
            .underlineColor: markColor,
        ], range: r)
    }

    struct Signature: Equatable {
        var runs: [Run]
        var font: NSFont
        var color: NSColor
        var dim: NSColor
        var spacing: CGFloat
        var hl: NSColor
        var mark: NSColor
        var marked: Set<String>
    }
}

final class CaptureTextView: NSTextView {
    var onCapture: ((String, Int?) -> Void)?
    var onClick: ((Int?) -> Void)?
    var onAsk: ((String, Int?) -> Void)?
    var signature: SelectableText.Signature?

    override var acceptsFirstResponder: Bool { true }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        if let tc = textContainer, newSize.width > 0, tc.containerSize.width != newSize.width {
            tc.containerSize = NSSize(width: newSize.width, height: .greatestFiniteMagnitude)
        }
    }

    private var selectedText: String? {
        let r = selectedRange()
        guard r.length > 0, let s = textStorage?.string as NSString? else { return nil }
        let t = s.substring(with: r).trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? nil : t
    }

    private func tag(at index: Int) -> Int? {
        guard let ts = textStorage, ts.length > 0 else { return nil }
        let i = min(max(0, index), ts.length - 1)
        return ts.attribute(SelectableText.tagKey, at: i, effectiveRange: nil) as? Int
    }

    private func charIndex(for event: NSEvent) -> Int? {
        let p = convert(event.locationInWindow, from: nil)
        guard let lm = layoutManager, let tc = textContainer else { return nil }
        let pt = NSPoint(x: p.x - textContainerOrigin.x, y: p.y - textContainerOrigin.y)
        var frac: CGFloat = 0
        let g = lm.glyphIndex(for: pt, in: tc, fractionOfDistanceThroughGlyph: &frac)
        let rect = lm.boundingRect(forGlyphRange: NSRange(location: g, length: 1), in: tc)
        guard rect.insetBy(dx: -2, dy: -2).contains(pt) else { return nil }
        return lm.characterIndexForGlyph(at: g)
    }

    func captureSelection() {
        guard let t = selectedText else { NSSound.beep(); return }
        onCapture?(t, tag(at: selectedRange().location))
    }

    @objc private func captureAction(_ sender: Any?) { captureSelection() }

    @objc private func askAction(_ sender: Any?) {
        guard let t = selectedText else { return }
        onAsk?(t, tag(at: selectedRange().location))
    }

    @objc private func speakAction(_ sender: Any?) {
        if let t = selectedText { Speaker.shared.say(t) }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        // 没有选中时，右键选中鼠标下的词（和系统“查询”的习惯一致）
        if selectedRange().length == 0, let i = charIndex(for: event) {
            setSelectedRange(selectionRange(forProposedRange: NSRange(location: i, length: 0), granularity: .selectByWord))
        }
        let menu = super.menu(for: event) ?? NSMenu()
        guard let t = selectedText else { return menu }
        let short = t.count > 24 ? String(t.prefix(24)) + "…" : t
        let add = NSMenuItem(title: "加入单词本：“\(short)”", action: #selector(captureAction(_:)), keyEquivalent: "d")
        add.keyEquivalentModifierMask = .command
        add.target = self
        add.image = NSImage(systemSymbolName: "character.book.closed", accessibilityDescription: nil)
        let speak = NSMenuItem(title: "朗读", action: #selector(speakAction(_:)), keyEquivalent: "")
        speak.target = self
        speak.image = NSImage(systemSymbolName: "speaker.wave.2", accessibilityDescription: nil)
        menu.insertItem(add, at: 0)
        var at = 1
        if onAsk != nil {
            let ask = NSMenuItem(title: "问 Claude", action: #selector(askAction(_:)), keyEquivalent: "")
            ask.target = self
            ask.image = NSImage(systemSymbolName: "sparkles", accessibilityDescription: nil)
            menu.insertItem(ask, at: at)
            at += 1
        }
        menu.insertItem(speak, at: at)
        menu.insertItem(.separator(), at: at + 1)
        return menu
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
           event.charactersIgnoringModifiers == "d", window?.firstResponder === self, selectedText != nil {
            captureSelection()
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    override func mouseDown(with event: NSEvent) {
        super.mouseDown(with: event)
        // 单击（没有拖选）时回调所在句子
        if let onClick, event.clickCount == 1, selectedRange().length == 0, let i = charIndex(for: event) {
            onClick(tag(at: i))
        }
    }

    // 只读文本：失去焦点时清掉选区，避免多个段落同时显示选区
    override func resignFirstResponder() -> Bool {
        setSelectedRange(NSRange(location: selectedRange().location, length: 0))
        return super.resignFirstResponder()
    }
}

