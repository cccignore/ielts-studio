import Foundation

/// 生成机考仿真的作答页：每个 Part 一个 section；阅读左文右题（中间分隔条可拖动），听力题目整页。
/// 交互（作答、拖放配对、右键高亮和笔记、标记待查）都在页面里完成，通过消息回传给 TestSession。
enum CDPage {
    static func build(test: TestSession) -> String {
        var sections = ""
        for (i, s) in test.parts.enumerated() {
            sections += part(s, index: i, listening: test.isListening)
        }
        var answers: [String: String] = [:]
        for q in test.questionNumbers { answers[q] = test.answer(q) }
        let state = json(["answers": answers, "flags": Array(test.flags)])
        return """
        <!doctype html><html><head><meta charset="utf-8"><style>\(css)</style></head>
        <body class="size-m theme-bw">
        <div id="parts">\(sections)</div>
        <div id="ctx" class="ctx"></div>
        <div id="vtoast" class="vtoast"></div>
        <div id="notepop" class="notepop"><div class="nphead">Notes</div><textarea id="notetext" placeholder="在这里写笔记"></textarea>
          <div class="npbtns"><button id="notedel">删除</button><button id="notesave">保存</button></div></div>
        <script>const INITIAL = \(state);\n\(js)</script>
        </body></html>
        """
    }

    // MARK: Part

    private static func part(_ s: ExamSession, index: Int, listening: Bool) -> String {
        let nums = s.unit.questionNumbers
        let range = nums.isEmpty ? "" : (nums.count == 1 ? nums[0] : "\(nums.first!)–\(nums.last!)")
        let p = s.unit.parts.first
        let partNo = s.summary?.partNo?.replacingOccurrences(of: "Part ", with: "") ?? p?.partNum.filter(\.isNumber) ?? "\(index + 1)"
        let instruction = listening ? "Listen and answer questions \(range)." : "Read the text and answer questions \(range)."
        let bar = "<div class=\"partbar\"><b>Part \(esc(partNo))</b><span>\(instruction)</span></div>"

        // 段落标题配对：有段落序号时，把放置框放到原文对应段落前面
        var headingDrops: [Int: [(q: String, g: String)]] = [:]
        var headingGroups = Set<String>()
        if !listening, let doc = p?.document {
            for g in s.unit.groups where g.subtype == "reading_heading" {
                let qs = g.questions.filter { $0.headingParagraphIndex != nil }
                guard !qs.isEmpty, qs.count == g.questions.count,
                      qs.allSatisfy({ ($0.headingParagraphIndex ?? 0) >= 1 && ($0.headingParagraphIndex ?? 0) <= doc.segments.count })
                else { continue }
                headingGroups.insert(g.id)
                for q in qs { headingDrops[q.headingParagraphIndex! - 1, default: []].append((q.qNumber, g.id)) }
            }
        }

        var questions = ""
        for g in s.unit.groups { questions += group(g, headingsInPassage: headingGroups.contains(g.id), listening: listening) }

        if listening {
            return """
            <section class="part" data-part="\(index)">\(bar)
            <div class="single"><div class="pane full" data-pane="q">\(questions)</div></div></section>
            """
        }
        let passage = passageHTML(s, drops: headingDrops)
        return """
        <section class="part" data-part="\(index)">\(bar)
        <div class="split"><div class="pane left" data-pane="p">\(passage)</div>
        <div class="divider" title="拖动调整左右宽度"><span></span></div>
        <div class="pane right" data-pane="q">\(questions)</div></div></section>
        """
    }

    private static func passageHTML(_ s: ExamSession, drops: [Int: [(q: String, g: String)]]) -> String {
        let p = s.unit.parts.first
        if let doc = p?.document {
            var h = "<h2 class=\"ptitle\">\(esc(doc.title ?? s.summary?.title ?? s.unit.title))</h2>"
            for (i, seg) in doc.segments.enumerated() {
                for d in drops[i] ?? [] {
                    h += "<div class=\"drop hdrop\" id=\"q-\(d.q)\" data-q=\"\(d.q)\" data-g=\"\(d.g)\"><span class=\"ph\">\(d.q)</span></div>"
                }
                h += "<p data-seg=\"\(i)\">" + seg.sentences.map { esc($0.text) }.joined(separator: " ") + "</p>"
            }
            return h
        }
        if let html = p?.articleHTML, !html.isEmpty { return html }
        return "<p class=\"muted\">这篇没有原文数据。</p>"
    }

    // MARK: 题组

    private static func headings(_ g: QuestionGroup) -> [String] {
        var seen = Set<String>()
        return [g.title, g.title1, g.title2, g.subtitle].compactMap { $0 }.filter { t in
            let k = HTMLText.plain(t).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            return !k.isEmpty && seen.insert(k).inserted
        }
    }

    private static func group(_ g: QuestionGroup, headingsInPassage: Bool, listening: Bool) -> String {
        var h = "<div class=\"group\" data-g=\"\(g.id)\">"
        if let r = g.qRange, !r.isEmpty { h += "<h4>\(r)</h4>" }
        if let d = g.typeDescription, !d.isEmpty { h += "<div class=\"instr\">\(d)</div>" }
        let titles = headings(g)
        switch g.kind {
        case .fillBlank:
            for t in titles { h += "<div class=\"gtitle\">\(t)</div>" }
            if let url = g.imageURL { h += "<img class=\"gimg\" src=\"\(esc(url.absoluteString))\">" }
            h += "<div class=\"content\">\(gaps(g))</div>"
        case .matching:
            let opts = matchOptions(g)
            h += optionBox(g, options: opts, title: titles.first)
            for t in titles.dropFirst() { h += "<div class=\"gtitle\">\(t)</div>" }
            if !headingsInPassage { h += "<div class=\"content\">\(drops(g))</div>" }
        case .single, .judgment:
            for t in titles { h += "<div class=\"gtitle\">\(t)</div>" }
            if let url = g.imageURL { h += "<img class=\"gimg\" src=\"\(esc(url.absoluteString))\">" }
            for q in g.questions { h += choice(q, judgment: g.kind == .judgment) }
        case .multiple:
            for t in titles { h += "<div class=\"gtitle\">\(t)</div>" }
            h += multiple(g)
        case .grid:
            for t in titles { h += "<div class=\"gtitle\">\(t)</div>" }
            if let url = g.imageURL { h += "<img class=\"gimg map\" src=\"\(esc(url.absoluteString))\">" }
            if !g.options.isEmpty, g.questions.first?.options.isEmpty ?? true {
                h += "<div class=\"optlist\">" + g.options.map { "<div><b>\(esc($0.label))</b> \($0.text)</div>" }.joined() + "</div>"
            }
            h += grid(g)
        case .unknown:
            for t in titles { h += "<div class=\"gtitle\">\(t)</div>" }
            if let c = g.contentHTML, !c.isEmpty { h += "<div class=\"content\">\(gaps(g))</div>" }
            else {
                for n in g.questionNumbers {
                    h += "<div class=\"q\" id=\"q-\(n)\" data-q=\"\(n)\"><span class=\"qn\">\(n)</span> <input class=\"gap\" data-q=\"\(n)\" placeholder=\"\(n)\" \(noAuto)></div>"
                }
            }
        }
        return h + "</div>"
    }

    private static let noAuto = "autocomplete=\"off\" autocorrect=\"off\" autocapitalize=\"off\" spellcheck=\"false\""
    private static let inputRE = try! NSRegularExpression(pattern: #"<input[^>]*placeholder="(\d+)"[^>]*/?>"#)

    /// 填空：空格里显示题号，和机考一样
    private static func gaps(_ g: QuestionGroup) -> String {
        replaceInputs(g.contentHTML ?? "") { q in
            "<span class=\"gapwrap\" id=\"q-\(q)\" data-q=\"\(q)\"><input class=\"gap\" type=\"text\" data-q=\"\(q)\" placeholder=\"\(q)\" \(noAuto)></span>"
        }
    }

    /// 配对：空位变成拖放框
    private static func drops(_ g: QuestionGroup) -> String {
        replaceInputs(g.contentHTML ?? "") { q in
            "<span class=\"drop\" id=\"q-\(q)\" data-q=\"\(q)\" data-g=\"\(g.id)\"><span class=\"ph\">\(q)</span></span>"
        }
    }

    private static func replaceInputs(_ html: String, _ make: (String) -> String) -> String {
        var out = html
        let ns = html as NSString
        for m in inputRE.matches(in: html, range: NSRange(location: 0, length: ns.length)).reversed() {
            let q = ns.substring(with: m.range(at: 1))
            out = (out as NSString).replacingCharacters(in: m.range, with: make(q))
        }
        return out
    }

    private static func matchOptions(_ g: QuestionGroup) -> [Option] {
        if !g.options.isEmpty { return g.options }
        return g.questions.first?.options ?? []
    }

    private static func optionBox(_ g: QuestionGroup, options: [Option], title: String?) -> String {
        var h = "<div class=\"optbox\" data-g=\"\(g.id)\" data-reuse=\"\(g.reuse ? 1 : 0)\">"
        if let title { h += "<div class=\"obtitle\">\(title)</div>" }
        for o in options {
            h += "<div class=\"opt\" draggable=\"true\" data-g=\"\(g.id)\" data-v=\"\(esc(o.label))\"><b>\(esc(o.label))</b><span>\(o.text)</span></div>"
        }
        return h + "</div>"
    }

    private static func choice(_ q: Question, judgment: Bool) -> String {
        var h = "<div class=\"q\" id=\"q-\(q.qNumber)\" data-q=\"\(q.qNumber)\"><div class=\"qline\"><span class=\"qn\">\(q.qNumber)</span>"
        h += "<div class=\"qtext\">\(q.text ?? "")</div><span class=\"flag\" data-q=\"\(q.qNumber)\" title=\"标记待查\">⚑</span></div><div class=\"choices\">"
        for o in q.options {
            let label = judgment ? "" : "<span class=\"lab\">\(esc(o.label))</span>"
            h += "<label class=\"choice\"><input type=\"radio\" name=\"r-\(q.qNumber)\" data-q=\"\(q.qNumber)\" value=\"\(esc(o.label))\">\(label)<span class=\"ct\">\(o.text)</span></label>"
        }
        return h + "</div></div>"
    }

    private static func multiple(_ g: QuestionGroup) -> String {
        let nums = g.questionNumbers
        guard let first = nums.first else { return "" }
        let options = g.questions.first(where: { !$0.options.isEmpty })?.options ?? g.options
        let label = nums.count > 1 ? "\(first)–\(nums.last!)" : first
        var h = "<div class=\"q multi\" id=\"q-\(first)\" data-q=\"\(first)\" data-qs=\"\(nums.joined(separator: ","))\">"
        for n in nums.dropFirst() { h += "<span class=\"anchor\" id=\"q-\(n)\" data-q=\"\(n)\"></span>" }
        h += "<div class=\"qline\"><span class=\"qn\">\(label)</span><div class=\"qtext\">\(g.questions.first?.text ?? "")</div>"
        h += "<span class=\"flag\" data-q=\"\(first)\" title=\"标记待查\">⚑</span></div><div class=\"choices\">"
        for o in options {
            h += "<label class=\"choice\"><input type=\"checkbox\" data-qs=\"\(nums.joined(separator: ","))\" value=\"\(esc(o.label))\"><span class=\"lab\">\(esc(o.label))</span><span class=\"ct\">\(o.text)</span></label>"
        }
        return h + "</div></div>"
    }

    private static func grid(_ g: QuestionGroup) -> String {
        let letters = g.gridLetters
        var h = "<table class=\"grid\"><tr><th></th><th></th>" + letters.map { "<th>\(esc($0))</th>" }.joined() + "</tr>"
        for q in g.questions {
            h += "<tr class=\"q\" id=\"q-\(q.qNumber)\" data-q=\"\(q.qNumber)\"><td class=\"qn\">\(q.qNumber)</td><td class=\"qtext\">\(q.text ?? "")</td>"
            for l in letters {
                h += "<td class=\"cell\"><input type=\"radio\" name=\"r-\(q.qNumber)\" data-q=\"\(q.qNumber)\" value=\"\(esc(l))\"></td>"
            }
            h += "</tr>"
        }
        return h + "</table>"
    }

    // MARK: 工具

    static func esc(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    }

    static func json(_ obj: Any) -> String {
        let d = (try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys])) ?? Data("{}".utf8)
        return String(data: d, encoding: .utf8) ?? "{}"
    }

    // MARK: 样式

    private static let css = """
    html, body { height: 100%; margin: 0; }
    body { font-family: Arial, Helvetica, sans-serif; color: #000; background: #fff; -webkit-font-smoothing: antialiased; overflow: hidden; }
    body.size-m { font-size: 15px; } body.size-l { font-size: 18px; } body.size-xl { font-size: 21px; }
    #parts { height: 100%; }
    .part { display: none; height: 100%; flex-direction: column; }
    .part.on { display: flex; }
    .partbar { margin: 10px 14px 8px; padding: 9px 14px; background: #f1f2f4; border: 1px solid #dfe2e6; border-radius: 3px; line-height: 1.45; }
    .partbar b { display: block; font-size: 1.07em; }
    .split { flex: 1; display: flex; min-height: 0; border-top: 1px solid #e3e3e3; }
    .pane { overflow: auto; padding: 14px 24px 60px; line-height: 1.6; }
    .left { width: 50%; flex: none; }
    .right { flex: 1; min-width: 260px; }
    .divider { width: 12px; flex: none; cursor: col-resize; background: #f4f4f4; border-left: 1px solid #ddd; border-right: 1px solid #ddd;
               display: flex; align-items: center; justify-content: center; }
    .divider span { width: 22px; height: 22px; border-radius: 50%; background: #fff; border: 1px solid #bbb; flex: none;
                    background-image: url("data:image/svg+xml;utf8,<svg xmlns='http://www.w3.org/2000/svg' width='14' height='10'><path d='M1 5h12M4 2L1 5l3 3M10 2l3 3-3 3' stroke='%23444' fill='none' stroke-width='1.3'/></svg>");
                    background-repeat: no-repeat; background-position: center; }
    .single { flex: 1; overflow: auto; border-top: 1px solid #e3e3e3; }
    .single .pane { overflow: visible; max-width: 1060px; margin: 0 auto; }
    .ptitle { font-size: 1.3em; margin: 6px 0 14px; }
    p { margin: 0 0 1em; }
    .muted { color: #777; }
    .group { margin: 4px 0 26px; }
    .group h4 { font-size: 1.05em; margin: 10px 0 4px; }
    .instr { margin: 0 0 10px; }
    .gtitle { font-weight: bold; margin: 8px 0 6px; }
    .content table { border-collapse: collapse; max-width: 100%; }
    .content td, .content th { padding: 4px 8px; vertical-align: middle; }
    img { max-width: 100%; height: auto; }
    .gimg { display: block; margin: 8px 0 12px; border: 1px solid #ddd; }
    .gimg.map { max-height: 460px; }
    input.gap { width: 150px; height: 1.75em; box-sizing: border-box; border: 1px solid #8a8a8a; border-radius: 3px; text-align: center;
                font: inherit; padding: 0 6px; margin: 0 2px; background: #fff; color: #000; vertical-align: middle; }
    input.gap::placeholder { color: #000; font-weight: bold; opacity: 1; }
    input.gap:focus { outline: 2px solid #2b6cb0; outline-offset: 0; }
    input.gap:focus::placeholder { color: transparent; }
    .gapwrap.cur input.gap { outline: 2px solid #2b6cb0; }
    .drop { display: inline-flex; align-items: center; justify-content: center; min-width: 170px; min-height: 1.75em; box-sizing: border-box;
            border: 1px dashed #8a8a8a; border-radius: 3px; padding: 1px 8px; margin: 1px 2px; vertical-align: middle; background: #fff; gap: 6px; }
    .drop .ph { font-weight: bold; }
    .drop.filled { border-style: solid; justify-content: space-between; cursor: grab; }
    .drop.over { background: #e8f0fb; border-color: #2b6cb0; }
    .drop.cur { outline: 2px solid #2b6cb0; }
    .drop .val b { margin-right: 6px; }
    .drop .x { border: none; background: none; color: #888; cursor: pointer; font-size: 14px; padding: 0 0 0 4px; }
    .hdrop { display: flex; width: 100%; margin: 6px 0 8px; min-height: 2.1em; }
    .optbox { border: 1px solid #cfcfcf; border-radius: 3px; padding: 8px 10px; margin: 6px 0 14px; background: #fafafa; }
    .obtitle { font-weight: bold; margin-bottom: 6px; }
    .opt { display: flex; gap: 10px; border: 1px solid #c4c4c4; border-radius: 3px; padding: 4px 8px; margin: 5px 0; background: #fff; cursor: grab; user-select: none; }
    .opt b { min-width: 26px; }
    .opt.picked { outline: 2px solid #2b6cb0; }
    .opt.used { display: none; }
    .opt:hover { border-color: #888; }
    .q { margin: 12px 0 16px; border-radius: 3px; }
    [id^="q-"], .q { scroll-margin: 60px 0; }
    #parts, .part { overflow: hidden; }
    .q.cur { background: #f0f5fc; box-shadow: 0 0 0 6px #f0f5fc; }
    .qline { display: flex; gap: 10px; align-items: flex-start; }
    .qn { font-weight: bold; min-width: 22px; }
    .qtext { flex: 1; }
    .flag { cursor: pointer; color: #999; opacity: .45; font-size: 15px; user-select: none; }
    .flag:hover { opacity: .9; }
    .flag.on { color: #c62828; opacity: 1; }
    .choices { margin: 6px 0 0 32px; }
    label.choice { display: flex; gap: 8px; align-items: flex-start; padding: 3px 8px; margin: 2px 0; border-radius: 3px; cursor: pointer; }
    label.choice:hover { background: #f3f6fa; }
    label.choice:has(input:checked) { background: #e6effb; }
    label.choice input { margin-top: .3em; }
    .lab { font-weight: bold; min-width: 16px; }
    table.grid { border-collapse: collapse; margin: 6px 0; }
    table.grid th, table.grid td { border: 1px solid #cfcfcf; padding: 5px 8px; }
    table.grid th { background: #f4f4f4; min-width: 26px; }
    table.grid td.cell { text-align: center; }
    table.grid tr.cur td { background: #f0f5fc; }
    .optlist { margin: 4px 0 10px; }
    mark.hl { background: #fde68a; color: inherit; border-radius: 2px; }
    mark.hl.noted { border-bottom: 2px dotted #b45309; }
    .ctx { position: fixed; display: none; z-index: 50; background: #fff; border: 1px solid #bbb; border-radius: 4px; box-shadow: 0 6px 18px rgba(0,0,0,.18);
           padding: 4px 0; min-width: 130px; font-size: 14px; }
    .ctx button { display: block; width: 100%; text-align: left; border: none; background: none; padding: 6px 14px; font: inherit; cursor: pointer; color: #000; }
    .ctx button:hover { background: #e8f0fb; }
    .ctx hr { border: none; border-top: 1px solid #ddd; margin: 4px 0; }
    .vtoast { position: fixed; left: 50%; bottom: 18px; transform: translateX(-50%); z-index: 70; display: none;
              background: rgba(30,30,30,.86); color: #fff; font-size: 13px; padding: 7px 14px; border-radius: 6px; pointer-events: none; }
    .notepop { position: fixed; display: none; z-index: 60; width: 260px; background: #fffdf5; border: 1px solid #d6c79a; border-radius: 4px;
               box-shadow: 0 8px 22px rgba(0,0,0,.2); padding: 8px; }
    .nphead { font-weight: bold; font-size: 13px; margin-bottom: 4px; }
    .notepop textarea { width: 100%; box-sizing: border-box; height: 90px; font: 14px Arial, sans-serif; border: 1px solid #ccc; border-radius: 3px; resize: vertical; }
    .npbtns { display: flex; justify-content: flex-end; gap: 6px; margin-top: 6px; }
    .npbtns button { font: 13px Arial; padding: 3px 10px; border: 1px solid #aaa; border-radius: 3px; background: #fff; cursor: pointer; }
    .npbtns #notesave { background: #2b6cb0; color: #fff; border-color: #2b6cb0; }
    /* 配色：白底黑字（默认）、黑底白字、黑底黄字 */
    body.theme-wb, body.theme-wb .opt, body.theme-wb .drop, body.theme-wb input.gap, body.theme-wb .optbox { background: #000; color: #fff; }
    body.theme-wb .partbar, body.theme-wb table.grid th { background: #222; color: #fff; }
    body.theme-wb input.gap::placeholder { color: #fff; }
    body.theme-yb, body.theme-yb .opt, body.theme-yb .drop, body.theme-yb input.gap, body.theme-yb .optbox { background: #000; color: #ffeb3b; }
    body.theme-yb .partbar, body.theme-yb table.grid th { background: #222; color: #ffeb3b; }
    body.theme-yb input.gap::placeholder { color: #ffeb3b; }
    body.theme-wb mark.hl, body.theme-yb mark.hl { background: #5b4a00; }
    body.theme-wb .q.cur, body.theme-yb .q.cur { background: #1c2a3c; box-shadow: 0 0 0 6px #1c2a3c; }
    body.theme-wb label.choice:has(input:checked), body.theme-yb label.choice:has(input:checked) { background: #1c2a3c; }
    """

    // MARK: 脚本

    private static let js = #"""
    const post = (n, b) => { try { window.webkit.messageHandlers[n].postMessage(b); } catch (e) {} };
    const $$ = (s, r) => Array.from((r || document).querySelectorAll(s));
    const answers = Object.assign({}, INITIAL.answers || {});
    let current = null, locked = false, picked = null, seq = 0;

    function send(q, v) { answers[q] = v; post('answer', { q: q, v: v }); }
    function setCurrent(q, scroll) {
      if (!q) return;
      current = q;
      $$('.cur').forEach(e => e.classList.remove('cur'));
      const el = document.getElementById('q-' + q);
      if (el) {
        const box = el.classList.contains('anchor') ? el.closest('.q') : el;
        box.classList.add('cur');
        if (scroll) box.scrollIntoView({ block: 'nearest', behavior: 'smooth' });
      }
    }
    function partOf(q) { const el = document.getElementById('q-' + q); const s = el && el.closest('.part'); return s ? +s.dataset.part : null; }

    window.showPart = (i) => { $$('.part').forEach(s => s.classList.toggle('on', +s.dataset.part === i)); hideMenus(); };
    window.focusQ = (q) => {
      const p = partOf(q); if (p !== null) window.showPart(p);
      setCurrent(q, true);
      const el = document.getElementById('q-' + q);
      const inp = el && (el.matches('input') ? el : el.querySelector('input.gap'));
      if (inp && !locked) setTimeout(() => inp.focus({ preventScroll: true }), 120);
    };
    window.setFlags = (list) => { const s = new Set(list); $$('.flag').forEach(f => f.classList.toggle('on', s.has(f.dataset.q))); };
    window.setPrefs = (p) => {
      document.body.className = document.body.className.replace(/\b(size|theme)-\w+/g, '').trim();
      document.body.classList.add('size-' + (p.size || 'm'), 'theme-' + (p.theme || 'bw'));
    };
    window.setLocked = (v) => { locked = !!v; $$('input').forEach(i => i.disabled = locked); $$('.opt,.drop').forEach(o => o.setAttribute('draggable', !locked)); };

    // 文字填空
    $$('input.gap').forEach(inp => {
      const q = inp.dataset.q;
      inp.value = answers[q] || '';
      inp.addEventListener('input', () => send(q, inp.value));
      inp.addEventListener('focus', () => { setCurrent(q, false); post('current', q); });
      inp.addEventListener('keydown', e => {
        if (e.key === 'Enter' || (e.key === 'Tab' && !e.shiftKey)) {
          const all = $$('.part.on input.gap'); const i = all.indexOf(inp);
          if (i >= 0 && i + 1 < all.length) { e.preventDefault(); all[i + 1].focus(); }
        }
      });
    });

    // 单选、判断、网格
    $$('input[type=radio]').forEach(r => {
      const q = r.dataset.q;
      if ((answers[q] || '') === r.value) r.checked = true;
      r.addEventListener('change', () => { if (r.checked) { send(q, r.value); setCurrent(q, false); post('current', q); } });
    });

    // 多选：选够题数后不能再选；选中的字母按顺序分给这几题
    $$('.q.multi').forEach(box => {
      const qs = box.dataset.qs.split(',');
      const boxes = $$('input[type=checkbox]', box);
      const chosen = new Set(qs.map(q => answers[q]).filter(Boolean));
      boxes.forEach(b => { b.checked = chosen.has(b.value); });
      const sync = () => {
        const vals = boxes.filter(b => b.checked).map(b => b.value).sort();
        qs.forEach((q, i) => send(q, vals[i] || ''));
        boxes.forEach(b => { b.disabled = locked || (!b.checked && vals.length >= qs.length); });
      };
      boxes.forEach(b => b.addEventListener('change', () => { sync(); setCurrent(qs[0], false); post('current', qs[0]); }));
      boxes.forEach(b => { b.disabled = !b.checked && chosen.size >= qs.length; });
    });

    // 点击题目区域时更新当前题
    $$('.q').forEach(b => b.addEventListener('mousedown', () => { const q = b.dataset.q; if (q) { setCurrent(q, false); post('current', q); } }));

    // 标记待查
    $$('.flag').forEach(f => f.addEventListener('click', e => { e.stopPropagation(); post('flag', f.dataset.q); }));
    window.setFlags(INITIAL.flags || []);

    // 拖放配对
    const optText = (g, v) => { const o = document.querySelector('.opt[data-g="' + g + '"][data-v="' + CSS.escape(v) + '"]'); return o ? o.querySelector('span').innerHTML : ''; };
    function renderDrop(d) {
      const q = d.dataset.q, v = answers[q] || '';
      d.classList.toggle('filled', !!v);
      d.innerHTML = v ? '<span class="val"><b>' + v + '</b>' + optText(d.dataset.g, v) + '</span><button class="x" title="移除">✕</button>'
                      : '<span class="ph">' + q + '</span>';
      d.setAttribute('draggable', v && !locked ? 'true' : 'false');
      const x = d.querySelector('.x');
      if (x) x.addEventListener('click', e => { e.stopPropagation(); if (!locked) { send(q, ''); refreshGroup(d.dataset.g); } });
    }
    function refreshGroup(g) {
      $$('.drop[data-g="' + g + '"]').forEach(renderDrop);
      const box = document.querySelector('.optbox[data-g="' + g + '"]');
      if (!box || box.dataset.reuse === '1') return;
      const used = new Set($$('.drop[data-g="' + g + '"]').map(d => answers[d.dataset.q]).filter(Boolean));
      $$('.opt', box).forEach(o => o.classList.toggle('used', used.has(o.dataset.v)));
    }
    function place(d, v, fromQ) {
      if (locked) return;
      const q = d.dataset.q;
      if (fromQ && fromQ !== q) send(fromQ, answers[q] && document.querySelector('.optbox[data-g="' + d.dataset.g + '"]').dataset.reuse === '0' ? answers[q] : '');
      send(q, v);
      refreshGroup(d.dataset.g);
      setCurrent(q, false); post('current', q);
    }
    $$('.opt').forEach(o => {
      o.addEventListener('dragstart', e => { e.dataTransfer.setData('text/plain', JSON.stringify({ g: o.dataset.g, v: o.dataset.v })); e.dataTransfer.effectAllowed = 'move'; });
      o.addEventListener('click', () => {
        if (locked) return;
        const same = picked === o; $$('.opt.picked').forEach(x => x.classList.remove('picked'));
        picked = same ? null : o; if (picked) o.classList.add('picked');
      });
    });
    $$('.drop').forEach(d => {
      d.addEventListener('dragover', e => { e.preventDefault(); d.classList.add('over'); });
      d.addEventListener('dragleave', () => d.classList.remove('over'));
      d.addEventListener('drop', e => {
        e.preventDefault(); d.classList.remove('over');
        try { const p = JSON.parse(e.dataTransfer.getData('text/plain')); if (p.g === d.dataset.g) place(d, p.v, p.from); } catch (_) {}
      });
      d.addEventListener('dragstart', e => {
        const v = answers[d.dataset.q]; if (!v) { e.preventDefault(); return; }
        e.dataTransfer.setData('text/plain', JSON.stringify({ g: d.dataset.g, v: v, from: d.dataset.q }));
      });
      d.addEventListener('click', () => {
        setCurrent(d.dataset.q, false); post('current', d.dataset.q);
        if (picked && picked.dataset.g === d.dataset.g) { place(d, picked.dataset.v); picked.classList.remove('picked'); picked = null; }
      });
    });
    $$('.optbox').forEach(b => {
      b.addEventListener('dragover', e => e.preventDefault());
      b.addEventListener('drop', e => {
        e.preventDefault();
        try { const p = JSON.parse(e.dataTransfer.getData('text/plain')); if (p.from && p.g === b.dataset.g) { send(p.from, ''); refreshGroup(p.g); } } catch (_) {}
      });
    });
    new Set($$('.drop').map(d => d.dataset.g)).forEach(refreshGroup);

    // 左右分隔条
    $$('.divider').forEach(dv => {
      dv.addEventListener('mousedown', e => {
        e.preventDefault();
        const split = dv.parentElement, left = split.querySelector('.left');
        const move = ev => { const r = split.getBoundingClientRect(); const w = Math.min(Math.max(ev.clientX - r.left, 240), r.width - 280); left.style.width = w + 'px'; };
        const up = () => { document.removeEventListener('mousemove', move); document.removeEventListener('mouseup', up); };
        document.addEventListener('mousemove', move); document.addEventListener('mouseup', up);
      });
    });

    // 右键：高亮、笔记、清除
    const ctx = document.getElementById('ctx'), pop = document.getElementById('notepop'), noteText = document.getElementById('notetext');
    let ctxRange = null, ctxMark = null, noteId = null;
    function hideMenus() { ctx.style.display = 'none'; pop.style.display = 'none'; }
    function showAt(el, x, y) {
      el.style.display = 'block';
      const w = el.offsetWidth, h = el.offsetHeight;
      el.style.left = Math.min(x, innerWidth - w - 6) + 'px'; el.style.top = Math.min(y, innerHeight - h - 6) + 'px';
    }
    function wrap(range, noted) {
      const id = 'h' + (++seq);
      const root = range.commonAncestorContainer.nodeType === 1 ? range.commonAncestorContainer : range.commonAncestorContainer.parentNode;
      const walker = document.createTreeWalker(root, NodeFilter.SHOW_TEXT, { acceptNode: n =>
        range.intersectsNode(n) && n.nodeValue.trim().length && !n.parentNode.closest('input,textarea,button,.ctx,.notepop') ? NodeFilter.FILTER_ACCEPT : NodeFilter.FILTER_REJECT });
      const nodes = []; while (walker.nextNode()) nodes.push(walker.currentNode);
      nodes.forEach(n => {
        const s = n === range.startContainer ? range.startOffset : 0;
        const e = n === range.endContainer ? range.endOffset : n.nodeValue.length;
        if (s >= e) return;
        const mid = n.splitText(s); mid.splitText(e - s);
        const m = document.createElement('mark'); m.className = 'hl' + (noted ? ' noted' : ''); m.dataset.h = id;
        mid.parentNode.insertBefore(m, mid); m.appendChild(mid);
      });
      return id;
    }
    function unwrap(id) {
      $$('mark[data-h="' + id + '"]').forEach(m => { const p = m.parentNode; while (m.firstChild) p.insertBefore(m.firstChild, m); p.removeChild(m); p.normalize(); });
    }
    function openNote(id, x, y) {
      noteId = id;
      const m = document.querySelector('mark[data-h="' + id + '"]');
      noteText.value = (m && m.dataset.note) || '';
      showAt(pop, x, y + 14); noteText.focus();
    }
    document.getElementById('notesave').addEventListener('click', () => {
      const v = noteText.value.trim();
      $$('mark[data-h="' + noteId + '"]').forEach(m => { m.dataset.note = v; m.title = v; m.classList.toggle('noted', !!v); });
      hideMenus();
    });
    document.getElementById('notedel').addEventListener('click', () => {
      $$('mark[data-h="' + noteId + '"]').forEach(m => { delete m.dataset.note; m.removeAttribute('title'); m.classList.remove('noted'); });
      hideMenus();
    });
    document.addEventListener('contextmenu', e => {
      e.preventDefault();
      if (e.target.closest('input,textarea')) { hideMenus(); return; }
      const sel = window.getSelection();
      ctxRange = sel.rangeCount && !sel.isCollapsed && e.target.closest('.pane') ? sel.getRangeAt(0).cloneRange() : null;
      ctxMark = e.target.closest('mark.hl');
      const items = [];
      if (ctxRange) { items.push(['hl', 'Highlight'], ['note', 'Notes']); }
      if (ctxRange && ctxRange.toString().trim().length <= 60) items.push(['-'], ['vocab', '加入单词本']);
      if (ctxMark) { items.push(['editnote', ctxMark.dataset.note ? 'Edit note' : 'Notes'], ['clear', 'Clear']); }
      const part = e.target.closest('.part');
      if (part && part.querySelector('mark.hl')) items.push(['clearall', 'Clear all']);
      if (!items.length) { hideMenus(); return; }
      ctx.innerHTML = items.map(i => i[0] === '-' ? '<hr>' : '<button data-a="' + i[0] + '">' + i[1] + '</button>').join('');
      ctx.dataset.x = e.clientX; ctx.dataset.y = e.clientY;
      showAt(ctx, e.clientX, e.clientY);
    });
    ctx.addEventListener('mousedown', e => e.preventDefault());
    ctx.addEventListener('click', e => {
      const a = e.target.dataset.a; if (!a) return;
      const x = +ctx.dataset.x, y = +ctx.dataset.y;
      ctx.style.display = 'none';
      if (a === 'hl' && ctxRange) { wrap(ctxRange, false); window.getSelection().removeAllRanges(); }
      if (a === 'note' && ctxRange) { const id = wrap(ctxRange, true); window.getSelection().removeAllRanges(); openNote(id, x, y); }
      if (a === 'editnote' && ctxMark) openNote(ctxMark.dataset.h, x, y);
      if (a === 'vocab' && ctxRange) { sendVocab(ctxRange); window.getSelection().removeAllRanges(); }
      if (a === 'clear' && ctxMark) unwrap(ctxMark.dataset.h);
      if (a === 'clearall') { const part = document.querySelector('.part.on'); new Set($$('mark.hl', part).map(m => m.dataset.h)).forEach(unwrap); }
    });
    // 作答时也能把生词记下来（不显示释义，交卷后在单词本里看）
    let vtTimer = null;
    function sendVocab(range) {
      const text = range.toString().trim();
      if (!text) return;
      const node = range.startContainer.nodeType === 1 ? range.startContainer : range.startContainer.parentNode;
      const p = node.closest('p[data-seg]');
      const part = node.closest('.part');
      const qEl = node.closest('[data-q]');
      const box = node.closest('.q, .group');
      let offset = -1;
      if (p) { const r = document.createRange(); r.setStart(p, 0); r.setEnd(range.startContainer, range.startOffset); offset = r.toString().length; }
      post('vocab', { text: text, part: part ? +part.dataset.part : 0, seg: p ? +p.dataset.seg : -1, offset: offset,
                      q: qEl ? qEl.dataset.q : '', context: box ? box.innerText.replace(/\s+/g, ' ').trim().slice(0, 400) : '' });
      const t = document.getElementById('vtoast');
      t.textContent = '已加入单词本：' + (text.length > 30 ? text.slice(0, 30) + '…' : text);
      t.style.display = 'block';
      clearTimeout(vtTimer); vtTimer = setTimeout(() => { t.style.display = 'none'; }, 1800);
    }
    document.addEventListener('mousedown', e => { if (!e.target.closest('.ctx,.notepop')) hideMenus(); });
    document.addEventListener('keydown', e => { if (e.key === 'Escape') hideMenus(); });

    window.showPart(0);
    post('ready', true);
    """#
}
