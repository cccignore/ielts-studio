import Foundation

/// 听力 Section 1 常考的字母和数字：姓名拼读、邮编、电话、编号、日期、价格、时间。
/// 题目在本机随机生成，读法按英国口语习惯（double、oh、quarter past）。
enum LetterKind: String, CaseIterable, Identifiable, Hashable {
    case name, postcode, phone, reference, date, price, time
    var id: String { rawValue }

    var title: String {
        switch self {
        case .name: "姓名拼读"
        case .postcode: "邮编"
        case .phone: "电话"
        case .reference: "编号"
        case .date: "日期"
        case .price: "价格"
        case .time: "时间"
        }
    }

    var placeholder: String {
        switch self {
        case .name: "写出拼读的姓氏"
        case .postcode: "写出邮编"
        case .phone: "写出号码"
        case .reference: "写出字母和数字"
        case .date: "写出日期，如 3 June"
        case .price: "写出价格，如 £8.40"
        case .time: "写出时间，如 6.15 pm"
        }
    }

    var symbol: String {
        switch self {
        case .name: "person.text.rectangle"
        case .postcode: "mappin.and.ellipse"
        case .phone: "phone"
        case .reference: "number"
        case .date: "calendar"
        case .price: "sterlingsign"
        case .time: "clock"
        }
    }

    /// 字母或号码逐个读出的题，答错时记录听混的字符
    var spelled: Bool { self == .name || self == .postcode || self == .reference || self == .phone }

    static let letters: [LetterKind] = [.name, .postcode, .reference]
    static let numbers: [LetterKind] = [.phone, .date, .price, .time]
}

struct LetterItem: Identifiable, Hashable {
    let id = UUID()
    var kind: LetterKind
    /// 标准写法
    var answer: String
    /// SSML 片段（不含 speak 标签）
    var speech: String
    /// SSML 不可用时朗读的纯文本
    var plain: String
}

enum SSML {
    static func escape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
    }
    static func pause(_ ms: Int = 250) -> String { "<break time=\"\(ms)ms\"/>" }
    static func character(_ c: Character) -> String { "<say-as interpret-as=\"characters\">\(escape(String(c)))</say-as>" }
    /// rate 用 AVSpeechUtterance 的刻度（默认 0.5）
    static func document(_ body: String, rate: Double) -> String {
        let percent = Int((rate / 0.5 * 100).rounded())
        return "<speak><prosody rate=\"\(percent)%\">\(body)</prosody></speak>"
    }
}

enum NumberWords {
    private static let ones = ["zero", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten", "eleven",
                               "twelve", "thirteen", "fourteen", "fifteen", "sixteen", "seventeen", "eighteen", "nineteen"]
    private static let tens = ["", "", "twenty", "thirty", "forty", "fifty", "sixty", "seventy", "eighty", "ninety"]

    static func cardinal(_ n: Int) -> String {
        if n < 20 { return ones[max(0, n)] }
        if n < 100 { return tens[n / 10] + (n % 10 == 0 ? "" : "-" + ones[n % 10]) }
        let rest = n % 100
        return ones[n / 100] + " hundred" + (rest == 0 ? "" : " and " + cardinal(rest))
    }

    static func ordinal(_ n: Int) -> String {
        let special = [1: "first", 2: "second", 3: "third", 5: "fifth", 8: "eighth", 9: "ninth", 12: "twelfth"]
        if let s = special[n] { return s }
        if n < 20 { return cardinal(n) + "th" }
        if n % 10 == 0 { return String(tens[n / 10].dropLast()) + "ieth" }
        return tens[n / 10] + "-" + ordinal(n % 10)
    }

    /// 电话、编号里的单个数字：0 读作 oh
    static func digit(_ c: Character) -> String {
        guard let v = c.wholeNumberValue else { return String(c) }
        return v == 0 ? "oh" : ones[v]
    }
}

// MARK: - 生成

enum LetterGen {
    static let months = ["January", "February", "March", "April", "May", "June", "July", "August", "September",
                         "October", "November", "December"]
    private static let monthDays = [31, 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31]

    static let surnames = [
        "Smith", "Jones", "Taylor", "Brown", "Williams", "Wilson", "Johnson", "Davies", "Robinson", "Wright", "Thompson",
        "Evans", "Walker", "Roberts", "Green", "Hall", "Wood", "Jackson", "Clarke", "Harrison", "Hughes", "Edwards",
        "Turner", "Collins", "Morris", "Bennett", "Cooper", "Phillips", "Kelly", "Matthews", "Fletcher", "Gibson",
        "Lawrence", "Marshall", "Reynolds", "Simpson", "Spencer", "Stevens", "Warren", "Hamilton", "Fitzgerald",
        "Kowalski", "Yamamoto", "Nguyen", "Peterson", "Jacobs", "Quinn", "Vaughan", "Pearce", "Baxter", "Dixon", "Knight",
        "Ashworth", "Beckett", "Caldwell", "Dempsey", "Elliott", "Forsyth", "Garrity", "Ingram", "Jeffries", "Keogh",
        "Lyons", "McAllister", "Norris", "Pryce", "Quigley", "Rowntree", "Sutcliffe", "Thwaite", "Upton", "Vickers",
        "Whitlock", "Yates", "Zimmerman", "Bradbury", "Cartwright", "Hargreaves", "Pemberton", "Mabey", "Gilbert",
    ]
    private static let areas = ["CB", "OX", "SW", "NW", "EC", "WC", "LS", "M", "B", "G", "EH", "BS", "CF", "NE", "SE", "N",
                                "E", "W", "L", "YO", "BN", "PO", "RG", "GU", "CT", "TN", "ME", "DA", "KT", "SM", "TW", "HA", "EN"]
    /// 邮编后半段末两位不用的字母
    private static let inwardLetters = Array("ABDEFGHJLNPQRSTUWXYZ")
    private static let codeLetters = Array("ABCDEFGHJKLMNPRSTUVWXYZ")

    static func make<G: RandomNumberGenerator>(_ kind: LetterKind, focus: [Character] = [], rng: inout G) -> LetterItem {
        switch kind {
        case .name: return name(focus: focus, rng: &rng)
        case .postcode: return postcode(focus: focus, rng: &rng)
        case .phone: return phone(rng: &rng)
        case .reference: return reference(focus: focus, rng: &rng)
        case .date: return date(rng: &rng)
        case .price: return price(rng: &rng)
        case .time: return time(rng: &rng)
        }
    }

    /// 逐个读出字母和数字，相邻重复读作 double / triple
    static func spellOut(_ s: String) -> (ssml: String, plain: String) {
        let chars = Array(s.uppercased())
        var ssml: [String] = [], plain: [String] = []
        var i = 0
        while i < chars.count {
            let c = chars[i]
            if c == " " { ssml.append(SSML.pause(450)); i += 1; continue }
            var run = 1
            while i + run < chars.count, chars[i + run] == c, run < 3 { run += 1 }
            let prefix = run == 3 ? "triple " : run == 2 ? "double " : ""
            if c.isNumber {
                ssml.append(prefix + NumberWords.digit(c))
                plain.append(prefix + NumberWords.digit(c))
            } else {
                ssml.append(prefix + SSML.character(c))
                plain.append(prefix + String(c))
            }
            i += run
        }
        return (ssml.joined(separator: SSML.pause()), plain.joined(separator: ", "))
    }

    private static func pick<T, G: RandomNumberGenerator>(_ list: [T], _ rng: inout G) -> T {
        list[Int.random(in: 0..<list.count, using: &rng)]
    }

    private static func letter<G: RandomNumberGenerator>(from pool: [Character], focus: [Character], rng: inout G) -> Character {
        let preferred = focus.filter(pool.contains)
        if !preferred.isEmpty, Double.random(in: 0..<1, using: &rng) < 0.45 { return pick(preferred, &rng) }
        return pick(pool, &rng)
    }

    private static func name<G: RandomNumberGenerator>(focus: [Character], rng: inout G) -> LetterItem {
        let word: String
        let hits = surnames.filter { s in focus.contains { s.uppercased().contains($0) } }
        if !hits.isEmpty, Double.random(in: 0..<1, using: &rng) < 0.5 {
            word = pick(hits, &rng)
        } else if Double.random(in: 0..<1, using: &rng) < 0.3 {
            word = invented(focus: focus, rng: &rng)
        } else {
            word = pick(surnames, &rng)
        }
        let intro = pick(["My surname is", "The family name is", "It's booked under", "The name is"], &rng)
        let spelled = spellOut(word)
        return LetterItem(kind: .name, answer: word,
                          speech: "\(intro) \(SSML.escape(word)).\(SSML.pause(500)) That's \(spelled.ssml).",
                          plain: "\(intro) \(word). That's \(spelled.plain).")
    }

    /// 编一个读得出来的姓氏，逼着逐个字母听
    private static func invented<G: RandomNumberGenerator>(focus: [Character], rng: inout G) -> String {
        let consonants = Array("BCDFGHJKLMNPRSTVWZ"), vowels = Array("AEIOU")
        var s = ""
        for _ in 0..<Int.random(in: 2...3, using: &rng) {
            s.append(letter(from: consonants, focus: focus, rng: &rng))
            s.append(letter(from: vowels, focus: focus, rng: &rng))
        }
        if Bool.random(using: &rng) { s.append(letter(from: consonants, focus: focus, rng: &rng)) }
        return s.prefix(1) + s.dropFirst().lowercased()
    }

    private static func postcode<G: RandomNumberGenerator>(focus: [Character], rng: inout G) -> LetterItem {
        let outward = pick(areas, &rng) + String(Int.random(in: 1...19, using: &rng))
        let inward = String(Int.random(in: 1...9, using: &rng))
            + String(letter(from: inwardLetters, focus: focus, rng: &rng))
            + String(letter(from: inwardLetters, focus: focus, rng: &rng))
        let code = outward + " " + inward
        let a = spellOut(outward), b = spellOut(inward)
        return LetterItem(kind: .postcode, answer: code,
                          speech: "The postcode is \(a.ssml)\(SSML.pause(500))\(b.ssml).",
                          plain: "The postcode is \(a.plain). \(b.plain).")
    }

    private static func reference<G: RandomNumberGenerator>(focus: [Character], rng: inout G) -> LetterItem {
        let letterCount = Int.random(in: 2...3, using: &rng)
        var code = ""
        for _ in 0..<letterCount { code.append(letter(from: codeLetters, focus: focus, rng: &rng)) }
        for _ in 0..<(6 - letterCount) { code.append(Character(String(Int.random(in: 0...9, using: &rng)))) }
        let intro = pick(["Your booking reference is", "The reference number is", "Your membership number is"], &rng)
        let s = spellOut(code)
        return LetterItem(kind: .reference, answer: code, speech: "\(intro) \(s.ssml).", plain: "\(intro) \(s.plain).")
    }

    private static func phone<G: RandomNumberGenerator>(rng: inout G) -> LetterItem {
        var digits = "07" + (0..<9).map { _ in String(Int.random(in: 0...9, using: &rng)) }.joined()
        // 多数号码里有相邻重复的数字，练 double 的读法（不跨两段）
        if Double.random(in: 0..<1, using: &rng) < 0.6 {
            var chars = Array(digits)
            let i = pick([2, 3, 5, 6, 7, 8, 9], &rng)
            chars[i + 1] = chars[i]
            digits = String(chars)
        }
        let first = String(digits.prefix(5)), second = String(digits.dropFirst(5))
        let a = spellOut(first), b = spellOut(second)
        let intro = pick(["My mobile number is", "You can reach me on", "The contact number is"], &rng)
        return LetterItem(kind: .phone, answer: first + " " + second,
                          speech: "\(intro) \(a.ssml)\(SSML.pause(500))\(b.ssml).",
                          plain: "\(intro) \(a.plain). \(b.plain).")
    }

    private static func date<G: RandomNumberGenerator>(rng: inout G) -> LetterItem {
        let m = Int.random(in: 0..<12, using: &rng)
        let d = Int.random(in: 1...monthDays[m], using: &rng)
        let spoken = Bool.random(using: &rng)
            ? "the \(NumberWords.ordinal(d)) of \(months[m])"
            : "\(months[m]) the \(NumberWords.ordinal(d))"
        let intro = pick(["The course starts on", "Could we book it for", "The deadline is", "I'll be arriving on"], &rng)
        let text = "\(intro) \(spoken)."
        return LetterItem(kind: .date, answer: "\(d) \(months[m])", speech: text, plain: text)
    }

    private static func price<G: RandomNumberGenerator>(rng: inout G) -> LetterItem {
        let pounds = Double.random(in: 0..<1, using: &rng) < 0.8 ? Int.random(in: 2...60, using: &rng) : Int.random(in: 100...450, using: &rng)
        let pence = pick([0, 0, 50, 25, 75, 99, 95, 20, 45, 80, 30], &rng)
        let spoken = NumberWords.cardinal(pounds) + (pounds == 1 ? " pound" : " pounds") + (pence > 0 ? " " + NumberWords.cardinal(pence) : "")
        let intro = pick(["It costs", "That comes to", "The fee is", "Tickets are"], &rng)
        let text = "\(intro) \(spoken)."
        let answer = pence > 0 ? String(format: "£%d.%02d", pounds, pence) : "£\(pounds)"
        return LetterItem(kind: .price, answer: answer, speech: text, plain: text)
    }

    private static func time<G: RandomNumberGenerator>(rng: inout G) -> LetterItem {
        let h = Int.random(in: 1...11, using: &rng)
        let m = pick([0, 0, 15, 30, 45, 5, 10, 20, 25, 35, 40, 50, 55], &rng)
        let pm = Bool.random(using: &rng)
        let next = h == 12 ? 1 : h + 1
        let card = NumberWords.cardinal
        let clock = m == 0 ? card(h) + " o'clock" : m < 10 ? card(h) + " oh " + card(m) : card(h) + " " + card(m)
        let spoken: String
        switch m {
        case 0: spoken = card(h) + " o'clock"
        case 15: spoken = "quarter past " + card(h)
        case 30: spoken = Bool.random(using: &rng) ? "half past " + card(h) : clock
        case 45: spoken = "quarter to " + card(next)
        case ..<30: spoken = Bool.random(using: &rng) ? card(m) + " past " + card(h) : clock
        default: spoken = Bool.random(using: &rng) ? card(60 - m) + " to " + card(next) : clock
        }
        let part = !pm ? "in the morning" : h < 6 ? "in the afternoon" : "in the evening"
        let intro = pick(["The session starts at", "Can you come at", "The last bus leaves at", "The office closes at"], &rng)
        let text = "\(intro) \(spoken) \(part)."
        return LetterItem(kind: .time, answer: String(format: "%d.%02d %@", h, m, pm ? "pm" : "am"), speech: text, plain: text)
    }
}

// MARK: - 判对

enum LetterCheck {
    struct DayMonth: Equatable { var day: Int; var month: Int }
    struct Clock: Equatable { var hour: Int; var minute: Int; var pm: Bool? }

    static func matches(_ item: LetterItem, typed: String) -> Bool {
        switch item.kind {
        case .name: return !letters(typed).isEmpty && letters(typed) == letters(item.answer)
        case .postcode, .reference: return !alnum(typed).isEmpty && alnum(typed) == alnum(item.answer)
        case .phone: return !digits(typed).isEmpty && digits(typed) == digits(item.answer)
        case .date:
            guard let a = date(item.answer), let b = date(typed) else { return false }
            return a == b
        case .price:
            guard let a = money(item.answer), let b = money(typed) else { return false }
            return abs(a - b) < 0.001
        case .time:
            guard let a = clock(item.answer), let b = clock(typed) else { return false }
            return sameTime(answer: a, typed: b)
        }
    }

    /// 听混的字符：(应为, 写成)。没写完或差得太多时不算听混
    static func confusions(typed: String, answer: String) -> [(Character, Character)] {
        let a = alnum(typed), b = alnum(answer)
        guard !a.isEmpty, abs(a.count - b.count) <= 1 else { return [] }
        let pairs: [(Character, Character)] = SpellCheck.align(a, b).compactMap { m in
            guard m.kind == .wrong, let e = m.expected, let t = m.typed else { return nil }
            return (e, t)
        }
        return pairs.count <= 2 ? pairs : []
    }

    static func letters(_ s: String) -> String { s.uppercased().filter(\.isLetter) }
    static func alnum(_ s: String) -> String { s.uppercased().filter { $0.isLetter || $0.isNumber } }
    static func digits(_ s: String) -> String { s.filter(\.isNumber) }

    static func date(_ s: String) -> DayMonth? {
        let t = s.lowercased()
        let words = t.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
        if let month = words.lazy.compactMap(monthNumber).first {
            guard let day = words.lazy.compactMap(dayNumber).first else { return nil }
            return DayMonth(day: day, month: month)
        }
        // 23/5、23.05：按英国习惯日在前
        let nums = words.compactMap { Int($0) }
        guard nums.count == 2, (1...31).contains(nums[0]), (1...12).contains(nums[1]) else { return nil }
        return DayMonth(day: nums[0], month: nums[1])
    }

    private static func monthNumber(_ w: String) -> Int? {
        guard w.count >= 3, w.first?.isLetter == true else { return nil }
        return LetterGen.months.firstIndex { $0.lowercased().hasPrefix(w) || (w.hasPrefix($0.lowercased()) && w.count <= $0.count) }
            .map { $0 + 1 }
    }

    private static func dayNumber(_ w: String) -> Int? {
        let digits = w.replacingOccurrences(of: #"(st|nd|rd|th)$"#, with: "", options: .regularExpression)
        guard let n = Int(digits), (1...31).contains(n) else { return nil }
        return n
    }

    static func money(_ s: String) -> Double? {
        let t = s.replacingOccurrences(of: ",", with: "")
        guard let r = t.range(of: #"\d+(\.\d{1,2})?"#, options: .regularExpression) else { return nil }
        return Double(t[r])
    }

    static func clock(_ s: String) -> Clock? {
        let t = s.lowercased().replacingOccurrences(of: " ", with: "")
        guard let re = try? NSRegularExpression(pattern: #"^(\d{1,2})(?:[:.](\d{2}))?([ap])?\.?(?:m\.?)?$"#),
              let m = re.firstMatch(in: t, range: NSRange(t.startIndex..., in: t)),
              let hr = Range(m.range(at: 1), in: t), let hour = Int(t[hr]) else { return nil }
        let minute = Range(m.range(at: 2), in: t).flatMap { Int(t[$0]) } ?? 0
        let pm = Range(m.range(at: 3), in: t).map { t[$0] == "p" }
        guard hour <= 23, minute < 60 else { return nil }
        return Clock(hour: hour, minute: minute, pm: pm)
    }

    /// 24 小时制要和上下午一致；写了 am/pm 要写对；都没写只比钟点
    static func sameTime(answer a: Clock, typed b: Clock) -> Bool {
        guard a.minute == b.minute else { return false }
        if b.hour >= 13 || b.hour == 0 {
            let pm = b.hour >= 12
            return b.hour % 12 == a.hour % 12 && (a.pm == nil || a.pm == pm)
        }
        if let p = b.pm, let q = a.pm, p != q { return false }
        return b.hour % 12 == a.hour % 12
    }
}

/// 固定种子的随机数，测试用
struct SeededRandom: RandomNumberGenerator {
    private var state: UInt64
    init(seed: UInt64) { state = seed &+ 0x9E37_79B9_7F4A_7C15 }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
