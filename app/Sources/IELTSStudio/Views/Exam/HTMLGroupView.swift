import SwiftUI
import WebKit

/// 填空题、配对题的题干是带 `<input placeholder="N">` 的 HTML 表格。
/// 用 WKWebView 渲染，把空位换成好看的输入框或下拉框，并和 ExamSession 双向同步。
struct HTMLGroupView: NSViewRepresentable {
    let html: String
    let state: String
    let accentHex: String
    @Binding var height: CGFloat
    var onAnswer: (String, String) -> Void
    var onPick: (String) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> WKWebView {
        let ucc = WKUserContentController()
        for name in ["answer", "height", "pick"] { ucc.add(context.coordinator, name: name) }
        let cfg = WKWebViewConfiguration()
        cfg.userContentController = ucc
        let wv = PassthroughWebView(frame: .zero, configuration: cfg)
        wv.setValue(false, forKey: "drawsBackground")
        wv.underPageBackgroundColor = .clear
        wv.navigationDelegate = context.coordinator
        context.coordinator.load(wv)
        return wv
    }

    func updateNSView(_ wv: WKWebView, context: Context) {
        let c = context.coordinator
        c.parent = self
        if c.loadedHTML != html {
            c.load(wv)
        } else {
            c.push(wv)
        }
    }

    static func dismantleNSView(_ wv: WKWebView, coordinator: Coordinator) {
        wv.configuration.userContentController.removeAllScriptMessageHandlers()
    }

    final class Coordinator: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
        var parent: HTMLGroupView
        var loadedHTML = ""
        var pushedState = ""
        var ready = false

        init(_ p: HTMLGroupView) { parent = p }

        func load(_ wv: WKWebView) {
            loadedHTML = parent.html
            ready = false
            pushedState = ""
            wv.loadHTMLString(HTMLGroupView.page(body: parent.html, accent: parent.accentHex),
                              baseURL: URL(string: "https://static.9fnnn.com/"))
        }

        func push(_ wv: WKWebView) {
            guard ready, pushedState != parent.state else { return }
            pushedState = parent.state
            wv.evaluateJavaScript("window.applyState(\(parent.state))")
        }

        func webView(_ wv: WKWebView, didFinish navigation: WKNavigation!) {
            ready = true
            push(wv)
        }

        func userContentController(_ ucc: WKUserContentController, didReceive message: WKScriptMessage) {
            switch message.name {
            case "answer":
                if let d = message.body as? [String: Any], let q = d["q"] as? String {
                    parent.onAnswer(q, d["v"] as? String ?? "")
                }
            case "height":
                if let h = message.body as? Double, abs(parent.height - h) > 1 {
                    DispatchQueue.main.async { self.parent.height = CGFloat(h) }
                } else if let h = message.body as? Int, abs(parent.height - CGFloat(h)) > 1 {
                    DispatchQueue.main.async { self.parent.height = CGFloat(h) }
                }
            case "pick":
                if let q = message.body as? String { parent.onPick(q) }
            default: break
            }
        }
    }

    // MARK: HTML 预处理

    static func prepare(_ group: QuestionGroup) -> String {
        var html = group.contentHTML ?? ""
        let re = try! NSRegularExpression(pattern: #"<input[^>]*placeholder="(\d+)"[^>]*/?>"#)
        let letters: [String] = {
            let fromGroup = group.options.map(\.label)
            if !fromGroup.isEmpty { return fromGroup }
            let fromQ = group.questions.first?.options.map(\.label) ?? []
            return fromQ
        }()
        let useSelect = group.kind == .matching && !letters.isEmpty
        let ns = html as NSString
        for m in re.matches(in: html, range: NSRange(location: 0, length: ns.length)).reversed() {
            let q = ns.substring(with: m.range(at: 1))
            let control: String
            if useSelect {
                let opts = ([""] + letters).map { "<option value=\"\($0)\">\($0.isEmpty ? "–" : $0)</option>" }.joined()
                control = "<select class=\"ans\" data-q=\"\(q)\">\(opts)</select>"
            } else {
                control = "<input class=\"ans\" data-q=\"\(q)\" autocomplete=\"off\" autocorrect=\"off\" autocapitalize=\"off\" spellcheck=\"false\">"
            }
            let slot = "<span class=\"slot\" data-q=\"\(q)\"><span class=\"qn\">\(q)</span>\(control)<span class=\"right\"></span></span>"
            html = (html as NSString).replacingCharacters(in: m.range, with: slot)
        }
        return html
    }

    static func page(body: String, accent: String) -> String {
        """
        <!doctype html><html><head><meta charset="utf-8">
        <style>
        :root { color-scheme: light dark; --accent: \(accent); --ok: #2eae6b; --bad: #e54d5c; }
        html, body { margin: 0; padding: 0; background: transparent; }
        body { font: 15px/1.75 -apple-system, "SF Pro Text", "PingFang SC", sans-serif; color: CanvasText; -webkit-font-smoothing: antialiased; }
        #root { padding: 2px 2px 6px; overflow-x: auto; }
        table { border-collapse: collapse; max-width: 100%; margin: 4px 0 !important; line-height: 1.95 !important; }
        td, th { padding: 4px 10px !important; vertical-align: middle; }
        [style*="border"] { border-color: rgba(128,128,128,.32) !important; }
        div[style*="inline-block"] { border-radius: 12px; padding: 4px 10px; }
        strong, b { font-weight: 650; }
        img { max-width: 100%; height: auto; border-radius: 10px; }
        .slot { display: inline-flex; align-items: center; gap: 5px; margin: 1px 3px; vertical-align: middle; white-space: nowrap; }
        .qn { font: 650 11px/1 -apple-system; color: white; background: var(--accent); border-radius: 9px; min-width: 18px; height: 18px;
              display: inline-flex; align-items: center; justify-content: center; padding: 0 5px; transition: box-shadow .2s; }
        .ans { font: 15px -apple-system, "PingFang SC"; padding: 3px 10px; border-radius: 9px; border: 1px solid rgba(128,128,128,.35);
               background: rgba(255,255,255,.65); color: CanvasText; outline: none; transition: all .18s ease; }
        input.ans { width: 150px; }
        select.ans { min-width: 64px; -webkit-appearance: none; padding-right: 24px; cursor: pointer;
               background-image: url("data:image/svg+xml;utf8,<svg xmlns='http://www.w3.org/2000/svg' width='10' height='6'><path d='M1 1l4 4 4-4' stroke='%23888' fill='none' stroke-width='1.5'/></svg>");
               background-repeat: no-repeat; background-position: right 8px center; }
        @media (prefers-color-scheme: dark) { .ans { background-color: rgba(255,255,255,.08); } }
        .ans:focus { border-color: var(--accent); box-shadow: 0 0 0 3px color-mix(in srgb, var(--accent) 28%, transparent); }
        .ans:disabled { opacity: 1; cursor: default; }
        .focus .qn { box-shadow: 0 0 0 3px color-mix(in srgb, var(--accent) 35%, transparent); }
        .ok .ans { border-color: var(--ok); background-color: color-mix(in srgb, var(--ok) 14%, transparent); }
        .ok .qn { background: var(--ok); }
        .bad .ans { border-color: var(--bad); background-color: color-mix(in srgb, var(--bad) 12%, transparent); color: color-mix(in srgb, CanvasText 70%, var(--bad)); }
        .bad .qn { background: var(--bad); }
        .right { display: none; font-weight: 650; font-size: 14px; color: var(--ok); }
        .bad .right, .missing .right { display: inline; }
        .locked .slot { cursor: pointer; }
        </style></head>
        <body><div id="root">\(body)</div>
        <script>
        const post = (n, b) => window.webkit.messageHandlers[n].postMessage(b);
        const root = document.getElementById('root');
        document.querySelectorAll('.ans').forEach(el => {
          const q = el.dataset.q;
          const send = () => post('answer', { q: q, v: el.value });
          el.addEventListener('input', send);
          el.addEventListener('change', send);
          el.addEventListener('keydown', e => {
            if (e.key === 'Enter') {
              const all = Array.from(document.querySelectorAll('.ans'));
              const i = all.indexOf(el);
              if (i >= 0 && i + 1 < all.length) { e.preventDefault(); all[i + 1].focus(); }
            }
          });
        });
        document.querySelectorAll('.slot').forEach(s => s.addEventListener('click', () => {
          if (document.body.classList.contains('locked')) post('pick', s.dataset.q);
        }));
        const report = () => post('height', Math.ceil(root.getBoundingClientRect().height) + 4);
        new ResizeObserver(report).observe(root);
        window.addEventListener('load', report);
        window.applyState = (s) => {
          document.body.classList.toggle('locked', !!s.locked);
          document.querySelectorAll('.slot').forEach(slot => {
            const q = slot.dataset.q;
            const el = slot.querySelector('.ans');
            const v = (s.answers && s.answers[q]) || '';
            if (document.activeElement !== el && el.value !== v) el.value = v;
            el.disabled = !!s.locked;
            slot.classList.remove('ok', 'bad', 'missing');
            const r = s.review && s.review[q];
            const right = slot.querySelector('.right');
            right.textContent = '';
            if (r) {
              if (r.right === '') { slot.classList.add('missing'); }
              else { slot.classList.add(r.ok ? 'ok' : 'bad'); right.textContent = r.ok ? '' : '✓ ' + r.right; }
            }
            slot.classList.toggle('focus', s.focus === q);
          });
          report();
        };
        </script></body></html>
        """
    }
}

/// 把滚轮事件交给外层 ScrollView，避免鼠标停在题干上时页面滚不动
final class PassthroughWebView: WKWebView {
    override func scrollWheel(with event: NSEvent) {
        nextResponder?.scrollWheel(with: event)
    }
}

extension Color {
    var hexString: String {
        let c = NSColor(self).usingColorSpace(.sRGB) ?? .systemBlue
        return String(format: "#%02X%02X%02X", Int(c.redComponent * 255), Int(c.greenComponent * 255), Int(c.blueComponent * 255))
    }
}
