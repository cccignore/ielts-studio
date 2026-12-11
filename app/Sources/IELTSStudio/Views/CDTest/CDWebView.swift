import SwiftUI
import WebKit

/// 机考作答页的 WKWebView。页面只加载一次；之后由 SwiftUI 推送切换 Part、跳题、标记、字号和配色。
struct CDWebView: NSViewRepresentable {
    let test: TestSession
    let prefs: CDPrefs
    /// 右键“加入单词本”：part 序号、选中文字、所在段落和偏移、题号、题目上下文
    var onVocab: ((CDVocabPick) -> Void)? = nil

    func makeCoordinator() -> Coordinator { Coordinator(test: test) }

    func makeNSView(context: Context) -> WKWebView {
        let ucc = WKUserContentController()
        for name in ["answer", "current", "flag", "ready", "vocab"] { ucc.add(context.coordinator, name: name) }
        let cfg = WKWebViewConfiguration()
        cfg.userContentController = ucc
        let wv = WKWebView(frame: .zero, configuration: cfg)
        wv.allowsMagnification = false
        wv.navigationDelegate = context.coordinator
        context.coordinator.webView = wv
        wv.loadHTMLString(CDPage.build(test: test), baseURL: URL(string: "https://static.9fnnn.com/"))
        return wv
    }

    func updateNSView(_ wv: WKWebView, context: Context) {
        let c = context.coordinator
        c.test = test
        c.prefs = prefs
        c.onVocab = onVocab
        c.sync()
    }

    static func dismantleNSView(_ wv: WKWebView, coordinator: Coordinator) {
        wv.configuration.userContentController.removeAllScriptMessageHandlers()
    }

    final class Coordinator: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
        var test: TestSession
        var prefs = CDPrefs()
        var onVocab: ((CDVocabPick) -> Void)?
        weak var webView: WKWebView?
        var ready = false
        private var pushedNav = -1
        private var pushedFlags: Set<String>?
        private var pushedPrefs: CDPrefs?
        private var pushedLocked: Bool?

        init(test: TestSession) { self.test = test }

        /// 把 SwiftUI 这边的状态推给页面（只推变化的部分）
        func sync() {
            guard ready, let wv = webView else { return }
            if pushedPrefs != prefs {
                pushedPrefs = prefs
                wv.evaluateJavaScript("window.setPrefs(\(CDPage.json(["size": prefs.size, "theme": prefs.theme])))")
            }
            if pushedFlags != test.flags {
                pushedFlags = test.flags
                wv.evaluateJavaScript("window.setFlags(\(CDPage.json(Array(test.flags))))")
            }
            if pushedNav != test.navSeq {
                pushedNav = test.navSeq
                if let q = test.navTarget {
                    wv.evaluateJavaScript("window.focusQ(\(CDPage.json([q]).dropFirst().dropLast()))")
                } else {
                    wv.evaluateJavaScript("window.showPart(\(test.currentPart))")
                }
            }
            let locked = test.phase == .review || test.hidden
            if pushedLocked != locked {
                pushedLocked = locked
                wv.evaluateJavaScript("window.setLocked(\(locked))")
            }
        }

        func userContentController(_ ucc: WKUserContentController, didReceive message: WKScriptMessage) {
            switch message.name {
            case "answer":
                if let d = message.body as? [String: Any], let q = d["q"] as? String {
                    test.setAnswer(q, d["v"] as? String ?? "")
                }
            case "current":
                if let q = message.body as? String { test.currentQ = q }
            case "flag":
                if let q = message.body as? String { test.toggleFlag(q) }
            case "vocab":
                if let d = message.body as? [String: Any], let t = d["text"] as? String {
                    onVocab?(CDVocabPick(text: t, part: (d["part"] as? NSNumber)?.intValue ?? 0,
                                         segment: (d["seg"] as? NSNumber)?.intValue ?? -1,
                                         offset: (d["offset"] as? NSNumber)?.intValue ?? -1,
                                         qNumber: d["q"] as? String ?? "", context: d["context"] as? String ?? ""))
                }
            case "ready":
                ready = true
                sync()
                // 调试用：启动参数 -cdEval <文件路径>，页面就绪后执行其中的脚本（检查拖放、高亮等交互）
                if let path = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)["cdEval"] as? String,
                   let js = try? String(contentsOfFile: path, encoding: .utf8) {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in self?.webView?.evaluateJavaScript(js) }
                }
            default: break
            }
        }

        // 页面里的外链不在做题窗口里打开
        func webView(_ wv: WKWebView, decidePolicyFor action: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            decisionHandler(action.navigationType == .linkActivated ? .cancel : .allow)
        }
    }
}

struct CDVocabPick {
    var text: String
    var part: Int
    var segment: Int
    var offset: Int
    var qNumber: String
    var context: String
}

/// 机考页的显示偏好：字号（标准/大/特大）和配色（白底黑字/黑底白字/黑底黄字）
struct CDPrefs: Equatable {
    var size = "m"
    var theme = "bw"
}
