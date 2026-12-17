import Foundation

struct QuestionOutcome: Hashable {
    var qNumber: String
    var user: String
    var right: String
    var isCorrect: Bool
    var typeKey: String
    var typeName: String
    var hasKey: Bool { !right.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
}

/// 本地判分。标准答案里用 "|" 分隔多种可接受写法。
enum Grader {
    static func normalize(_ s: String) -> String {
        var t = s.lowercased()
        let map: [String: String] = ["’": "'", "‘": "'", "“": "\"", "”": "\"", "–": "-", "—": "-", "\u{00a0}": " "]
        for (k, v) in map { t = t.replacingOccurrences(of: k, with: v) }
        t = t.trimmingCharacters(in: .whitespacesAndNewlines)
        // Preserve leading decimal points (.5), interior punctuation and word boundaries.
        while let last = t.last, ".,;:!?".contains(last) { t.removeLast() }
        return t.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }

    /// 字母之间的句点去掉（U.K. → uk，a.m. → am），数字和 am/pm 之间的空格去掉（9 am → 9am）。
    /// 数字里的小数点、正负号、撇号和单词之间的空格都保留。
    private static func base(_ s: String) -> String {
        normalize(s)
            .replacingOccurrences(of: #"(?<=\p{L})\.(?=\p{L})"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"(?<=\d) (?=[ap]m\b)"#, with: "", options: .regularExpression)
    }

    /// 字母之间的连字符可以写成空格，也可以省略：check-in / check in / checkin，e-mail / email。
    /// 英式和美式拼写都算对（colour / color，organise / organize）。
    private static func forms(_ s: String, variants: Bool = true) -> Set<String> {
        let b = base(s)
        let hyphen = #"(?<=\p{L})-(?=\p{L})"#
        let out: Set<String> = [b.replacingOccurrences(of: hyphen, with: " ", options: .regularExpression),
                                b.replacingOccurrences(of: hyphen, with: "", options: .regularExpression)]
        return variants ? out.union(out.map(SpellVariants.canonical)) : out
    }

    static func completeKeys(_ keys: [String: String], for numbers: [String]) -> Bool {
        !numbers.isEmpty && numbers.allSatisfy { !(keys[$0] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    /// 处理可选部分：答案里的 "(the) river" 同时接受 "the river" 和 "river"
    static func variants(_ key: String) -> [String] {
        var out: [String] = []
        for alt in key.split(separator: "|").map({ String($0) }) {
            out.append(alt)
            if alt.contains("(") {
                let withoutParens = alt.replacingOccurrences(of: "(", with: "").replacingOccurrences(of: ")", with: "")
                let withoutOptional = alt.replacingOccurrences(of: #"\([^)]*\)"#, with: "", options: .regularExpression)
                out.append(withoutParens)
                out.append(withoutOptional)
            }
        }
        return out.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
    }

    static func textMatches(user: String, key: String) -> Bool {
        textMatches(user: user, key: key, spellingVariants: true)
    }

    /// 不把英美拼写差异算作相同，拼写练习据此提示“保持一种拼法”
    static func textMatches(user: String, key: String, spellingVariants: Bool) -> Bool {
        guard !base(user).isEmpty else { return false }
        let u = forms(user, variants: spellingVariants)
        return variants(key).contains { !forms($0, variants: spellingVariants).isDisjoint(with: u) }
    }

    /// 选项题：答案可能是字母，也可能是选项文字（TRUE/FALSE/NOT GIVEN）
    static func optionMatches(user: String, key: String, options: [Option]) -> Bool {
        let u = user.trimmingCharacters(in: .whitespaces)
        guard !u.isEmpty else { return false }
        let byLabel = Dictionary(options.map { ($0.label.uppercased(), $0.text.uppercased()) }, uniquingKeysWith: { a, _ in a })
        for alt in key.split(separator: "|").map({ $0.trimmingCharacters(in: .whitespaces) }) {
            if alt.uppercased() == u.uppercased() { return true }
            if let t = byLabel[u.uppercased()], t == alt.uppercased() { return true }
        }
        return false
    }

    static func displayKey(_ key: String, options: [Option] = []) -> String {
        let alts = key.split(separator: "|").map { $0.trimmingCharacters(in: .whitespaces) }
        if let first = alts.first, let o = options.first(where: { $0.label == first }), !o.text.isEmpty,
           ["TRUE", "FALSE", "NOT GIVEN", "YES", "NO"].contains(o.text.uppercased()) {
            return o.text
        }
        return alts.joined(separator: " / ")
    }

    /// 给整套题判分
    static func grade(unit: ExamUnit, answers: [String: String], keys: [String: String]) -> [QuestionOutcome] {
        var out: [QuestionOutcome] = []
        for g in unit.groups {
            let nums = g.questionNumbers
            switch g.kind {
            case .multiple:
                // 多选：几个题号共享一组正确选项，选中的字母只要在正确集合里就算对
                var remaining = Set(nums.compactMap { keys[$0]?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() })
                for n in nums {
                    let u = (answers[n] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
                    out.append(QuestionOutcome(qNumber: n, user: u, right: keys[n] ?? "",
                                               isCorrect: !u.isEmpty && remaining.remove(u) != nil,
                                               typeKey: g.statKey, typeName: g.displayTypeName))
                }
            case .fillBlank:
                for n in nums {
                    let k = keys[n] ?? ""
                    let u = answers[n] ?? ""
                    out.append(QuestionOutcome(qNumber: n, user: u, right: k, isCorrect: !k.isEmpty && textMatches(user: u, key: k),
                                               typeKey: g.statKey, typeName: g.displayTypeName))
                }
            default:
                for n in nums {
                    let k = keys[n] ?? ""
                    let u = answers[n] ?? ""
                    let opts = g.questions.first(where: { $0.qNumber == n })?.options ?? g.options
                    let ok = !k.isEmpty && (optionMatches(user: u, key: k, options: opts) || textMatches(user: u, key: k))
                    out.append(QuestionOutcome(qNumber: n, user: u, right: k, isCorrect: ok,
                                               typeKey: g.statKey, typeName: g.displayTypeName))
                }
            }
        }
        return out
    }
}

/// 间隔复习：做对后间隔按难度系数拉长，做错回到第二天；连续答对 5 次视为掌握。
enum Scheduler {
    static var startOfTomorrow: Date {
        let cal = Calendar.current
        return cal.date(byAdding: .day, value: 1, to: cal.startOfDay(for: Date()))!.addingTimeInterval(4 * 3600)
    }

    static func next(_ c: ReviewCard, correct: Bool) -> ReviewCard {
        var n = c
        if correct {
            n.reps += 1
            n.interval = c.reps == 0 ? 2 : max(2, (c.interval * c.ease).rounded())
            n.ease = min(3.0, c.ease + 0.1)
            n.mastered = n.reps >= 5
        } else {
            n.reps = 0
            n.lapses += 1
            n.interval = 1
            n.ease = max(1.4, c.ease - 0.2)
        }
        let cal = Calendar.current
        n.due = cal.date(byAdding: .day, value: Int(n.interval), to: cal.startOfDay(for: Date()))!.addingTimeInterval(4 * 3600)
        return n
    }
}
