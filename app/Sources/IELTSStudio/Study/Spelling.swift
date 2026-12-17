import Foundation

// MARK: - 英美拼写

/// 把英式和美式拼写归到同一个形式，判分时两种都算对。
/// 规则只覆盖常见的系统差异（-our/-or、-ise/-ize、-tre/-ter、-ogue/-og），其余用词表。
enum SpellVariants {
    /// 英式 → 美式（含常见变形）
    private static let pairs: [String: String] = {
        var m: [String: String] = [:]
        let list = """
        travelled traveled|travelling traveling|traveller traveler|travellers travelers|cancelled canceled|cancelling canceling|\
        modelled modeled|modelling modeling|labelled labeled|labelling labeling|levelled leveled|levelling leveling|\
        fuelled fueled|fuelling fueling|signalled signaled|signalling signaling|totalled totaled|dialled dialed|dialling dialing|\
        counselled counseled|counselling counseling|counsellor counselor|counsellors counselors|jeweller jeweler|jewellers jewelers|\
        jewellery jewelry|marvellous marvelous|woollen woolen|equalled equaled|quarrelled quarreled|channelled channeled|\
        tunnelled tunneled|enrol enroll|enrols enrolls|enrolment enrollment|enrolments enrollments|fulfil fulfill|fulfils fulfills|\
        fulfilment fulfillment|skilful skillful|wilful willful|instalment installment|instalments installments|distil distill|instil instill|\
        programme program|programmes programs|grey gray|tyre tire|tyres tires|cheque check|cheques checks|mould mold|mouldy moldy|\
        plough plow|pyjamas pajamas|aluminium aluminum|kerb curb|draught draft|storey story|storeys stories|ageing aging|\
        judgement judgment|acknowledgement acknowledgment|defence defense|offence offense|licence license|licences licenses|\
        pretence pretense|practise practice|practised practiced|practising practicing|paediatric pediatric|paediatrician pediatrician|\
        encyclopaedia encyclopedia|manoeuvre maneuver|foetus fetus|oestrogen estrogen|anaemia anemia|anaemic anemic|\
        anaesthetic anesthetic|archaeology archeology|archaeologist archeologist|archaeological archeological|mediaeval medieval|\
        sceptical skeptical|sceptic skeptic|moustache mustache|doughnut donut|doughnuts donuts|cosy cozy|axe ax|yoghurt yogurt|\
        odour odor|odours odors|aeroplane airplane|aeroplanes airplanes|omelette omelet|sulphur sulfur|speciality specialty|\
        maths math|learnt learned|spelt spelled|dreamt dreamed|burnt burned|leant leaned|spoilt spoiled|pedlar peddler
        """
        for pair in list.split(separator: "|") {
            let w = pair.split(separator: " ").map(String.init)
            if w.count == 2 { m[w[0]] = w[1] }
        }
        return m
    }()

    /// 只有 -ise 一种拼法的词，不能当成 -ize 的英式写法
    private static let iseOnly: Set<String> = [
        "advertise", "advise", "apprise", "arise", "chastise", "comprise", "compromise", "demise", "despise", "devise",
        "disguise", "enterprise", "excise", "exercise", "expertise", "franchise", "improvise", "incise", "merchandise",
        "premise", "revise", "rise", "supervise", "surmise", "surprise", "televise", "treatise", "wise", "noise", "raise",
        "praise", "cruise", "bruise", "poise", "guise", "otherwise", "likewise", "clockwise", "precise", "concise", "paradise",
        "promise", "anise", "tortoise", "porpoise", "turquoise", "reprise", "sunrise", "prise", "seise",
    ]
    private static let ourExceptions = ["detour", "contour", "devour", "velour", "troubadour", "paramour"]

    private static func re(_ p: String) -> NSRegularExpression { try! NSRegularExpression(pattern: p) }
    private static let our = re(#"^([a-z]{3,})our(s|ed|ing|ful|ite|ites|able|ably|less|y|ist|ists|er|ers|hood|hoods)?$"#)
    private static let ize = re(#"^([a-z]{2,})iz(e|es|ed|er|ers|ing|ation|ations|able)$"#)
    private static let yze = re(#"^([a-z]{2,})yz(e|es|ed|er|ers|ing)$"#)
    private static let tre = re(#"^([a-z]{2,}[bt])re(s)?$"#)
    private static let tred = re(#"^([a-z]{2,}[bt])red$"#)
    private static let ogue = re(#"^([a-z]{3,})ogue(s)?$"#)

    static func canonical(_ s: String) -> String {
        s.split(separator: " ", omittingEmptySubsequences: false).map { canon(String($0)) }.joined(separator: " ")
    }

    private static func canon(_ w: String) -> String {
        if let v = pairs[w] { return v }
        var t = w
        if !ourExceptions.contains(where: t.hasPrefix) { t = replace(our, t, "$1or$2") }
        if let m = ize.firstMatch(in: t, range: NSRange(t.startIndex..., in: t)),
           let stem = Range(m.range(at: 1), in: t), !iseOnly.contains(String(t[stem]) + "ise") {
            t = replace(ize, t, "$1is$2")
        }
        t = replace(yze, t, "$1ys$2")
        if t != "timbre" { t = replace(tre, t, "$1er$2") }
        t = replace(tred, t, "$1ered")
        return replace(ogue, t, "$1og$2")
    }

    private static func replace(_ re: NSRegularExpression, _ s: String, _ template: String) -> String {
        re.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: template)
    }
}

// MARK: - 错误类型

/// 拼写错误的类型。按固定顺序判定，一次只归一类。
enum SpellError: String, CaseIterable, Identifiable, Hashable {
    case blank, confusable, plural, spacing, swap, doubled, silent, suffix, vowel, consonant, missing, extra, other, unrelated
    var id: String { rawValue }

    var title: String {
        switch self {
        case .blank: "没写"
        case .confusable: "易混词"
        case .plural: "单复数"
        case .spacing: "分写连写"
        case .swap: "字母顺序"
        case .doubled: "双写字母"
        case .silent: "不发音字母"
        case .suffix: "词尾混淆"
        case .vowel: "元音字母"
        case .consonant: "辅音听混"
        case .missing: "漏写字母"
        case .extra: "多写字母"
        case .other: "多处拼错"
        case .unrelated: "差别较大"
        }
    }

    /// 第一次拼错时的提示：只说哪一类错，不给出字母
    var hint: String {
        switch self {
        case .blank: "先凭印象写出来"
        case .confusable: "写成了另一个词，意思不一样"
        case .plural: "单复数不对，看看词尾"
        case .spacing: "分开写还是连着写不对"
        case .swap: "有两个相邻字母顺序反了"
        case .doubled: "有一处双写字母不对"
        case .silent: "漏了不发音的字母"
        case .suffix: "词尾写法混了"
        case .vowel: "元音字母写错或漏写了"
        case .consonant: "有辅音听混了"
        case .missing: "少写了字母"
        case .extra: "多写了字母"
        case .other: "有几处拼错"
        case .unrelated: "和答案差别较大，再听一遍"
        }
    }

    var symbol: String {
        switch self {
        case .plural: "square.on.square"
        case .doubled: "textformat.abc.dottedunderline"
        case .silent: "speaker.slash"
        case .suffix: "text.append"
        case .vowel: "a.circle"
        case .swap: "arrow.left.arrow.right"
        case .consonant: "ear"
        case .spacing: "space"
        case .confusable: "arrow.triangle.branch"
        default: "character.cursor.ibeam"
        }
    }

    var lesson: SpellLesson? { SpellLesson.all[self] }
}

struct SpellMark: Hashable {
    enum Kind: Hashable { case same, wrong, missing, extra, swapped }
    var typed: Character?
    var expected: Character?
    var kind: Kind
}

struct SpellResult: Hashable {
    enum Verdict: Hashable { case exact, variant, wrong }
    var verdict: Verdict
    /// 和写的内容最接近的那种标准写法
    var target: String
    var error: SpellError?
    /// 词尾混淆时是哪一组（-ance / -ence）
    var detail: String?
    var marks: [SpellMark]
    var isCorrect: Bool { verdict != .wrong }
}

// MARK: - 比对

enum SpellCheck {
    /// 值得练拼写的答案：有字母、没有数字、不是选项字母或判断题答案、不超过 3 个词
    static func isSpellable(_ key: String) -> Bool {
        let first = key.split(separator: "|").first.map(String.init) ?? key
        let t = first.trimmingCharacters(in: .whitespaces)
        guard t.count >= 3, t.rangeOfCharacter(from: .letters) != nil, t.rangeOfCharacter(from: .decimalDigits) == nil else { return false }
        if ["TRUE", "FALSE", "NOT GIVEN", "YES", "NO"].contains(t.uppercased()) { return false }
        if t.range(of: #"^[A-Z](\s*[,/]\s*[A-Z])*$"#, options: .regularExpression) != nil { return false }
        return t.split(separator: " ").count <= 3
    }

    static func analyze(typed: String, key: String) -> SpellResult {
        let t = Grader.normalize(typed)
        let alts = Grader.variants(key).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.contains("(") }
        let target = alts.min { distance(t, Grader.normalize($0)) < distance(t, Grader.normalize($1)) }
            ?? key.trimmingCharacters(in: .whitespaces)
        let e = Grader.normalize(target)
        let marks = align(t, e)
        if Grader.textMatches(user: typed, key: key, spellingVariants: false) {
            return SpellResult(verdict: .exact, target: target, marks: marks)
        }
        if Grader.textMatches(user: typed, key: key) {
            return SpellResult(verdict: .variant, target: target, marks: marks)
        }
        let (error, detail) = classify(typed: t, target: e, marks: marks)
        return SpellResult(verdict: .wrong, target: target, error: error, detail: detail, marks: marks)
    }

    /// 做题时的拼写失误（不含没写和完全写错）
    static func slip(user: String, key: String) -> SpellError? {
        guard isSpellable(key) else { return nil }
        let r = analyze(typed: user, key: key)
        guard !r.isCorrect, let e = r.error, e != .blank, e != .unrelated else { return nil }
        return e
    }

    // MARK: 对齐（带相邻换位的编辑距离）

    private static func table(_ a: [Character], _ b: [Character]) -> [[Int]] {
        let n = a.count, m = b.count
        var d = Array(repeating: Array(repeating: 0, count: m + 1), count: n + 1)
        for i in 0...n { d[i][0] = i }
        for j in 0...m { d[0][j] = j }
        guard n > 0, m > 0 else { return d }
        for i in 1...n {
            for j in 1...m {
                let cost = a[i - 1] == b[j - 1] ? 0 : 1
                var v = min(d[i - 1][j] + 1, d[i][j - 1] + 1, d[i - 1][j - 1] + cost)
                if i > 1, j > 1, a[i - 1] == b[j - 2], a[i - 2] == b[j - 1], a[i - 1] != a[i - 2] {
                    v = min(v, d[i - 2][j - 2] + 1)
                }
                d[i][j] = v
            }
        }
        return d
    }

    static func distance(_ a: String, _ b: String) -> Int {
        let x = Array(a), y = Array(b)
        return table(x, y)[x.count][y.count]
    }

    static func align(_ typed: String, _ expected: String) -> [SpellMark] {
        let a = Array(typed), b = Array(expected)
        let d = table(a, b)
        var i = a.count, j = b.count
        var out: [SpellMark] = []
        while i > 0 || j > 0 {
            if i > 0, j > 0, a[i - 1] == b[j - 1], d[i][j] == d[i - 1][j - 1] {
                out.append(.init(typed: a[i - 1], expected: b[j - 1], kind: .same)); i -= 1; j -= 1
            } else if i > 1, j > 1, a[i - 1] == b[j - 2], a[i - 2] == b[j - 1], a[i - 1] != a[i - 2], d[i][j] == d[i - 2][j - 2] + 1 {
                out.append(.init(typed: a[i - 1], expected: b[j - 1], kind: .swapped))
                out.append(.init(typed: a[i - 2], expected: b[j - 2], kind: .swapped))
                i -= 2; j -= 2
            } else if i > 0, j > 0, d[i][j] == d[i - 1][j - 1] + 1 {
                out.append(.init(typed: a[i - 1], expected: b[j - 1], kind: .wrong)); i -= 1; j -= 1
            } else if i > 0, d[i][j] == d[i - 1][j] + 1 {
                out.append(.init(typed: a[i - 1], expected: nil, kind: .extra)); i -= 1
            } else {
                out.append(.init(typed: nil, expected: b[j - 1], kind: .missing)); j -= 1
            }
        }
        return out.reversed()
    }

    // MARK: 归类

    static func classify(typed t: String, target e: String, marks: [SpellMark]) -> (SpellError, String?) {
        if t.isEmpty { return (.blank, nil) }
        if Confusables.match(t, e) { return (.confusable, nil) }
        if isPlural(t, e) { return (.plural, nil) }
        if squash(t) == squash(e) { return (.spacing, nil) }
        let ops = marks.filter { $0.kind != .same }
        let swaps = ops.filter { $0.kind == .swapped }.count
        let edits = ops.count - swaps / 2
        if ops.count == 2, swaps == 2 { return (.swap, nil) }
        if collapse(t) == collapse(e) { return (.doubled, nil) }
        if isSilentSlip(e, marks: marks) { return (.silent, nil) }
        if let group = suffixSlip(t, e) { return (.suffix, group) }
        if ops.allSatisfy(isVowelEdit) { return (.vowel, nil) }
        if ops.allSatisfy(isConsonantEdit) { return (.consonant, nil) }
        if ops.count <= 2, ops.allSatisfy({ $0.kind == .missing }) { return (.missing, nil) }
        if ops.count <= 2, ops.allSatisfy({ $0.kind == .extra }) { return (.extra, nil) }
        if edits <= max(2, e.count / 3) { return (.other, nil) }
        return (.unrelated, nil)
    }

    private static let vowels: Set<Character> = ["a", "e", "i", "o", "u", "y"]

    private static func isVowelEdit(_ m: SpellMark) -> Bool {
        switch m.kind {
        case .wrong, .swapped: return m.typed.map(vowels.contains) == true && m.expected.map(vowels.contains) == true
        case .missing: return m.expected.map(vowels.contains) == true
        case .extra: return m.typed.map(vowels.contains) == true
        case .same: return true
        }
    }

    private static let consonantPairs: Set<String> = ["bp", "dt", "mn", "ck", "cs", "sz", "fv", "gj", "gk", "lr", "vw", "sx", "dg"]

    private static func isConsonantEdit(_ m: SpellMark) -> Bool {
        guard m.kind == .wrong, let a = m.typed, let b = m.expected else { return false }
        return consonantPairs.contains(String([a, b].sorted()))
    }

    private static func squash(_ s: String) -> String { s.filter { $0 != " " && $0 != "-" } }

    /// 连续重复的字母合成一个：accommodation → acomodation
    private static func collapse(_ s: String) -> String {
        var out = ""
        for c in s where c != out.last { out.append(c) }
        return out
    }

    // 单复数

    private static let irregular: [String: String] = [
        "child": "children", "person": "people", "man": "men", "woman": "women", "foot": "feet", "tooth": "teeth",
        "mouse": "mice", "goose": "geese", "analysis": "analyses", "criterion": "criteria", "phenomenon": "phenomena",
        "crisis": "crises", "thesis": "theses", "datum": "data", "medium": "media", "cactus": "cacti", "fungus": "fungi",
    ]

    private static func pluralForms(_ w: String) -> Set<String> {
        var s: Set<String> = [w + "s", w + "es", w + "'s", w + "s'"]
        if w.hasSuffix("y"), w.count > 2 { s.insert(String(w.dropLast()) + "ies") }
        if w.hasSuffix("fe") { s.insert(String(w.dropLast(2)) + "ves") }
        else if w.hasSuffix("f") { s.insert(String(w.dropLast()) + "ves") }
        if let p = irregular[w] { s.insert(p) }
        return s
    }

    private static func isPlural(_ t: String, _ e: String) -> Bool {
        var a = t.split(separator: " ").map(String.init), b = e.split(separator: " ").map(String.init)
        guard a.count == b.count, let x = a.popLast(), let y = b.popLast(), a == b, x != y else { return false }
        return pluralForms(x).contains(y) || pluralForms(y).contains(x)
    }

    // 不发音字母：只漏写了 1～2 个字母，其中有一个按规则不发音

    private static func isSilentSlip(_ e: String, marks: [SpellMark]) -> Bool {
        let ops = marks.filter { $0.kind != .same }
        guard !ops.isEmpty, ops.count <= 2, ops.allSatisfy({ $0.kind == .missing }) else { return false }
        let chars = Array(e)
        var j = 0
        for m in marks {
            if m.kind == .missing, isSilent(chars, at: j) { return true }
            if m.expected != nil { j += 1 }
        }
        return false
    }

    static func isSilent(_ w: [Character], at i: Int) -> Bool {
        guard w.indices.contains(i) else { return false }
        let c = w[i]
        let prev: Character? = i > 0 ? w[i - 1] : nil
        let next: Character? = i + 1 < w.count ? w[i + 1] : nil
        let start = prev == nil || prev == " "
        switch c {
        case "b": return prev == "m" || next == "t"
        case "k": return next == "n" && start
        case "w": return (next == "r" && start) || (next == "h" && start) || (prev == "s" && next == "o") || (prev == "t" && next == "o")
        case "h": return ["w", "g", "r", "c", "x"].contains(prev) || (start && next == "o")
        case "n": return prev == "m" || next == "m"
        case "t": return (prev == "s" && (next == "l" || next == "e" || next == "m")) || (prev == "f" && next == "e") || (prev == "r" && next == "g")
        case "g": return next == "n" || next == "h"
        case "d": return (prev == "n" && ["s", "w", "k"].contains(next)) || (prev == "e" && next == "n") || next == "g"
        case "p": return (start && (next == "s" || next == "n")) || next == "b" || (prev == "e" && next == "t")
        case "u": return prev == "g" || (prev == "b" && next == "i")
        case "c": return (prev == "s" && ["i", "e", "l"].contains(next)) || next == "k"
        case "l": return ((prev == "a" || prev == "o") && ["f", "m", "k", "v"].contains(next)) || (prev == "u" && next == "d")
        case "s": return prev == "i" && next == "l"
        case "e": return (next == nil || next == " ") && w.count > 3
        case "i": return prev == "s" && next == "n"
        case "r": return prev == "b" && next == "u"   // February
        default: return false
        }
    }

    // 词尾

    static let suffixGroups: [[String]] = [
        ["ance", "ence"], ["ancy", "ency"], ["ant", "ent"], ["able", "ible"], ["er", "or", "ar"],
        ["tion", "sion", "ssion", "cian"], ["ary", "ery", "ory"], ["ous", "ious", "eous"], ["ful", "full"],
        ["ally", "ly"], ["ise", "ice"], ["ence", "ense"], ["ate", "ite"], ["ture", "cher"],
    ]

    private static func suffixSlip(_ t: String, _ e: String) -> String? {
        for tail in ["", "s", "es", "ly"] where e.hasSuffix(tail) && t.hasSuffix(tail) {
            let e0 = String(e.dropLast(tail.count)), t0 = String(t.dropLast(tail.count))
            for group in suffixGroups {
                for b in group where e0.hasSuffix(b) {
                    let stem = e0.dropLast(b.count)
                    if group.contains(where: { $0 != b && t0 == stem + $0 }) {
                        return group.map { "-" + $0 }.joined(separator: " / ")
                    }
                }
            }
        }
        return nil
    }
}

// MARK: - 易混词

enum Confusables {
    private static let pairs: Set<String> = {
        let list = """
        lose loose|affect effect|accept except|advice advise|principal principle|stationary stationery|quiet quite|\
        desert dessert|weather whether|their there|then than|breath breathe|cloth clothes|site sight|course coarse|\
        complement compliment|personal personnel|through though|through thorough|though thought|were where|lead led|\
        passed past|bored board|fair fare|hole whole|peace piece|plain plane|steal steel|wait weight|week weak|write right|\
        allowed aloud|brake break|flour flower|meat meet|sail sale|tail tale|waste waist|hire higher|mail male|pair pear|\
        root route|sole soul|sweet suite|threw through|vain vein|cereal serial|council counsel|dairy diary|later latter|\
        loan lone|role roll|scene seen|berth birth|bare bear|chord cord|dew due|fourth forth|grate great|heal heel|\
        hall haul|idle idol|knight night|mussel muscle|pause paws|peak peek|pray prey|rain reign|rode road|stair stare|\
        stake steak|wear where|wood would|warn worn|farther further|emigrate immigrate|ensure insure|adapt adopt|\
        conscious conscience|envelop envelope|formally formerly|moral morale|precede proceed|cite site|lightening lightning|\
        dying dyeing|bean been|cell sell|aisle isle|altar alter|whose who's|its it's|your you're
        """
        var s = Set<String>()
        for p in list.split(separator: "|") {
            let w = p.split(separator: " ").map(String.init)
            if w.count == 2 { s.insert(key(w[0], w[1])) }
        }
        return s
    }()

    private static func key(_ a: String, _ b: String) -> String { a < b ? a + "|" + b : b + "|" + a }

    static func match(_ a: String, _ b: String) -> Bool { a != b && pairs.contains(key(a, b)) }
}

// MARK: - 规律讲解

/// 某类错误一个月内出现 3 次后推荐的小讲解：一段规律、几个示例，再用 5 个词练一遍
struct SpellLesson: Hashable {
    var title: String
    var rule: String
    /// 讲解里直接展示的例词
    var examples: [String]
    /// 练习用的词（不和例词重复）
    var drill: [String]

    static let all: [SpellError: SpellLesson] = [
        .doubled: SpellLesson(
            title: "双写字母",
            rule: "重读的短元音后面只有一个辅音时，加 -ing、-ed、-er 要双写这个辅音：begin → beginning，plan → planned。另有一批词要整体记住双写的位置，比如 accommodation 的 cc 和 mm、necessary 的一个 c 两个 s。英式拼写里，l 结尾的动词加词尾时通常双写：travelling、cancelled。",
            examples: ["beginning", "planned", "accommodation", "necessary"],
            drill: ["committee", "address", "occasionally", "recommend", "embarrass", "questionnaire", "possession",
                    "success", "tomorrow", "occurred", "parallel", "cancelled", "travelling", "millennium"]),
        .silent: SpellLesson(
            title: "不发音字母",
            rule: "听不到的字母最容易漏：kn 开头的 k（knowledge），mb 结尾的 b（climb、plumber），mn 结尾的 n（autumn、column），gn 里的 g（design、foreign）。Wednesday 的第一个 d、government 和 environment 中间的 n 也常被漏掉。写完对照读音找一找有没有“看得见、听不到”的字母。",
            examples: ["knowledge", "plumber", "autumn", "design"],
            drill: ["Wednesday", "government", "environment", "column", "foreign", "island", "castle", "listen",
                    "receipt", "psychology", "guarantee", "building", "scissors", "February", "business", "knee"]),
        .suffix: SpellLesson(
            title: "词尾混淆",
            rule: "-ance / -ence、-ant / -ent、-able / -ible 读起来几乎一样，主要靠按词记。同一个词根的词一般保持一致：independent → independence，important → importance。词根本身能独立成词时多用 -able（acceptable），不能独立时多用 -ible（visible）。表示人的词多用 -er，也有不少 -or（visitor、instructor）。",
            examples: ["independence", "importance", "acceptable", "visible"],
            drill: ["appearance", "maintenance", "existence", "convenience", "assistant", "permanent", "available",
                    "responsible", "accessible", "comfortable", "visitor", "instructor", "calendar", "attendance",
                    "reference", "residence", "insurance", "suitable"]),
        .plural: SpellLesson(
            title: "单复数",
            rule: "填空要和原文一致，原文是复数就要写 s，少一个 s 也算错。看空格前后的提示：前面有 a / an / one 用单数；有 many、several 或数字用复数；后面的动词是 are / were 也说明是复数。辅音加 y 结尾变 -ies（facility → facilities），还要记住 children、people、criteria 这类不规则复数。",
            examples: ["facilities", "children", "people", "criteria"],
            drill: ["activities", "women", "analyses", "phenomena", "businesses", "boxes", "knives", "shelves",
                    "potatoes", "countries", "libraries", "leaves", "teeth", "universities"]),
        .vowel: SpellLesson(
            title: "元音字母",
            rule: "弱读的元音听起来都像轻轻的“呃”，只能看词形记。把词按音节慢慢读一遍，每个音节的元音就清楚了：sep-a-rate，def-i-nite-ly，gram-mar，cal-en-dar。",
            examples: ["separate", "definitely", "grammar", "calendar"],
            drill: ["cemetery", "category", "desperate", "privilege", "original", "opportunity", "temperature",
                    "vegetable", "restaurant", "chocolate", "library", "different", "average", "laboratory", "secretary"]),
        .swap: SpellLesson(
            title: "字母顺序",
            rule: "最常见的是 ie 和 ei：一般 i 在 e 前面（believe、achieve、field），紧跟在 c 后面时 e 在前（receive、ceiling、receipt）。neighbour、weight、height、foreign、science 是例外，要单独记。写完按音节检查一遍字母顺序。",
            examples: ["believe", "field", "receive", "ceiling"],
            drill: ["achieve", "receipt", "piece", "neighbour", "weight", "height", "science", "friend", "foreign",
                    "their", "weird", "deceive", "relief", "brief"]),
        .consonant: SpellLesson(
            title: "辅音听混",
            rule: "b / p、d / t、m / n、f / v 在快语速和词尾特别容易听混。词尾的 d 和 t 结合语法判断，过去式多写 -ed。在 b、p 前面通常写 m（number、important）。拿不准时回想这个词的词形，不要只凭声音。",
            examples: ["number", "important", "describe", "advertisement"],
            drill: ["symptom", "comfortable", "envelope", "vegetable", "bicycle", "temperature", "campus", "pump",
                    "bandage", "tent", "deposit", "competition", "brochure", "membership"]),
        .spacing: SpellLesson(
            title: "分写连写",
            rule: "复合词有的分开写、有的连着写、有的用连字符：car park、post office、part-time、website、bookshop、weekend。原文怎么写就怎么写，把两个词连成一个或把一个词拆成两个都算错。",
            examples: ["car park", "post office", "part-time", "website"],
            drill: ["bookshop", "weekend", "notebook", "swimming pool", "timetable", "workshop", "sunglasses",
                    "homework", "playground", "rainforest", "staff room", "town hall", "full-time", "landscape"]),
        .confusable: SpellLesson(
            title: "易混词",
            rule: "lose / loose、affect / effect、quiet / quite、advice / advise、stationary / stationery 读音相近、意思不同。下笔前先根据句子判断要的是名词还是动词、是什么意思，再决定写哪一个。",
            examples: ["lose", "loose", "advice", "advise"],
            drill: ["quiet", "quite", "effect", "affect", "desert", "dessert", "stationery", "principle", "weather",
                    "whether", "breathe", "accept", "except", "personnel"]),
    ]
}
