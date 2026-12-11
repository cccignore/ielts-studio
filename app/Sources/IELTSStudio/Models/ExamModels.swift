import Foundation

// MARK: - 宽松解码工具（接口字段类型不总是一致）

extension KeyedDecodingContainer {
    func str(_ key: Key) -> String? {
        if let v = try? decodeIfPresent(String.self, forKey: key) { return v }
        if let v = try? decodeIfPresent(Int.self, forKey: key) { return String(v) }
        if let v = try? decodeIfPresent(Double.self, forKey: key) { return String(v) }
        return nil
    }
    func int(_ key: Key) -> Int? {
        if let v = try? decodeIfPresent(Int.self, forKey: key) { return v }
        if let v = try? decodeIfPresent(Double.self, forKey: key) { return Int(v) }
        if let v = try? decodeIfPresent(String.self, forKey: key) { return Int(v) }
        return nil
    }
    func double(_ key: Key) -> Double? {
        if let v = try? decodeIfPresent(Double.self, forKey: key) { return v }
        if let v = try? decodeIfPresent(Int.self, forKey: key) { return Double(v) }
        return nil
    }
    func flag(_ key: Key) -> Bool {
        if let v = try? decodeIfPresent(Bool.self, forKey: key) { return v }
        if let v = try? decodeIfPresent(Int.self, forKey: key) { return v != 0 }
        return false
    }
    func list<T: Decodable>(_ key: Key) -> [T] {
        (try? decodeIfPresent([T].self, forKey: key)) ?? []
    }
}

private struct AnyKey: CodingKey {
    var stringValue: String
    var intValue: Int? { nil }
    init(_ s: String) { stringValue = s }
    init?(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) { return nil }
}

// MARK: - 听力 / 阅读单元

struct ExamUnit: Decodable, Identifiable {
    var id: String
    var title: String
    var channel: String
    var parts: [ExamPart]

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        id = c.str(AnyKey("id")) ?? UUID().uuidString
        title = c.str(AnyKey("title")) ?? ""
        channel = c.str(AnyKey("channel")) ?? ""
        parts = c.list(AnyKey("parts"))
    }

    var isListening: Bool { channel == "listening" }
    var groups: [QuestionGroup] { parts.flatMap(\.groups) }
    var questionNumbers: [String] { groups.flatMap(\.questionNumbers) }
}

struct ExamPart: Decodable, Identifiable {
    var id: String
    var partNum: String
    var description: String?
    var audioURL: URL?
    var articleHTML: String?
    var articleJSON: String?
    var groups: [QuestionGroup]
    var assets: [Asset]

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        id = c.str(AnyKey("id")) ?? UUID().uuidString
        partNum = c.str(AnyKey("partNum")) ?? c.str(AnyKey("label")) ?? ""
        description = c.str(AnyKey("partDescription")) ?? c.str(AnyKey("description"))
        audioURL = c.str(AnyKey("audioUrl")).flatMap(URL.init(string:))
        articleHTML = c.str(AnyKey("article"))
        articleJSON = c.str(AnyKey("articleJson"))
        groups = c.list(AnyKey("groups"))
        assets = c.list(AnyKey("assets"))
        if audioURL == nil, let a = assets.first(where: { $0.assetType == "audio" }) {
            audioURL = a.url
        }
    }

    var document: ArticleDoc? {
        guard let s = articleJSON, let d = s.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(ArticleDoc.self, from: d)
    }
}

enum GroupKind: String {
    case fillBlank, matching, single, judgment, multiple, grid, unknown
}

struct QuestionGroup: Decodable, Identifiable {
    var id: String
    var type: String
    var subtype: String?
    var title: String?
    var title1: String?
    var title2: String?
    var subtitle: String?
    var typeDescription: String?
    var contentHTML: String?
    var qRange: String?
    var imageURL: URL?
    var options: [Option]
    var questions: [Question]
    /// 配对题的选项能否重复使用
    var reuse: Bool

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        id = c.str(AnyKey("id")) ?? UUID().uuidString
        reuse = c.flag(AnyKey("reuse"))
        type = c.str(AnyKey("type")) ?? ""
        subtype = c.str(AnyKey("questionSubtype"))
        title = c.str(AnyKey("title"))
        title1 = c.str(AnyKey("title1"))
        title2 = c.str(AnyKey("title2"))
        subtitle = c.str(AnyKey("subtitle"))
        typeDescription = c.str(AnyKey("typeDescription")) ?? c.str(AnyKey("description"))
        contentHTML = c.str(AnyKey("contentHtml"))
        qRange = c.str(AnyKey("qRange"))
        imageURL = (c.str(AnyKey("imageUrl")) ?? c.str(AnyKey("image"))).flatMap { $0.isEmpty ? nil : URL(string: $0) }
        options = c.list(AnyKey("options"))
        questions = c.list(AnyKey("questions"))
    }

    /// contentHtml 里 `<input placeholder="N">` 的题号
    var inputNumbers: [String] {
        guard let html = contentHTML else { return [] }
        let re = try! NSRegularExpression(pattern: #"<input[^>]*placeholder="(\d+)""#)
        let ns = html as NSString
        return re.matches(in: html, range: NSRange(location: 0, length: ns.length)).map { ns.substring(with: $0.range(at: 1)) }
    }

    var questionNumbers: [String] {
        let fromQuestions = questions.map(\.qNumber).filter { !$0.isEmpty }
        return fromQuestions.isEmpty ? inputNumbers : fromQuestions
    }

    var hasInputs: Bool { !(inputNumbers.isEmpty) }

    var kind: GroupKind {
        switch type {
        case "fill-in-the-blank": return hasInputs ? .fillBlank : .unknown
        case "matching": return hasInputs ? .matching : .grid
        case "single-choice":
            if let s = subtype, s.hasPrefix("judgment") { return .judgment }
            if isJudgmentByOptions { return .judgment }
            return .single
        case "multiple-choice": return .multiple
        case "map": return .grid
        default:
            if hasInputs { return .fillBlank }
            if questions.contains(where: { !$0.options.isEmpty }) { return .single }
            return .unknown
        }
    }

    private var isJudgmentByOptions: Bool {
        let texts = Set((questions.first?.options ?? []).map { $0.text.uppercased() })
        return texts == ["TRUE", "FALSE", "NOT GIVEN"] || texts == ["YES", "NO", "NOT GIVEN"]
    }

    /// 网格题（地图、段落信息匹配）的列：优先取题目自带选项
    var gridLetters: [String] {
        let fromQ = questions.first?.options.map(\.label) ?? []
        if !fromQ.isEmpty { return fromQ }
        return options.map(\.label)
    }

    var displayTypeName: String {
        switch (type, subtype) {
        case (_, "judgment_true_false_not_given"?): return "判断题 TFNG"
        case (_, "judgment_yes_no_not_given"?): return "判断题 YNNG"
        case (_, "reading_heading"?): return "段落标题配对"
        case (_, "reading_person_match"?): return "人名观点配对"
        case (_, "flowchart_fill"?): return "流程图填空"
        case (_, "diagram_fill"?): return "图表填空"
        case (_, "regular_single_choice"?): return "单选题"
        case ("fill-in-the-blank", _): return "填空题"
        case ("matching", _): return "配对题"
        case ("single-choice", _): return "单选题"
        case ("multiple-choice", _): return "多选题"
        case ("map", _): return hasImage ? "地图题" : "信息匹配"
        default: return type
        }
    }

    var hasImage: Bool { imageURL != nil }

    /// 统计用的题型键
    var statKey: String { subtype.map { "\(type)/\($0)" } ?? type }
}

struct Question: Decodable, Identifiable, Hashable {
    var id: String
    var qNumber: String
    var text: String?
    var type: String?
    var sentenceIndex: String?
    var headingParagraphIndex: Int?
    var options: [Option]
    var analyses: [Analysis]

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        id = c.str(AnyKey("id")) ?? UUID().uuidString
        qNumber = c.str(AnyKey("qNumber")) ?? c.str(AnyKey("questionNumber")) ?? ""
        text = c.str(AnyKey("question"))
        type = c.str(AnyKey("type"))
        sentenceIndex = c.str(AnyKey("sentenceIndex"))
        headingParagraphIndex = c.int(AnyKey("headingParagraphIndex"))
        options = c.list(AnyKey("options"))
        analyses = c.list(AnyKey("analyses"))
    }

    /// 定位句范围，"12" 或 "12-14"
    var evidence: ClosedRange<Int>? {
        guard let s = sentenceIndex, !s.isEmpty else { return nil }
        let nums = s.split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }
        guard let a = nums.first else { return nil }
        let b = nums.count > 1 ? nums[1] : a
        return min(a, b)...max(a, b)
    }
}

struct Option: Decodable, Identifiable, Hashable {
    var id: String
    var label: String
    var text: String

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        id = c.str(AnyKey("id")) ?? UUID().uuidString
        label = c.str(AnyKey("optionNum")) ?? ""
        text = c.str(AnyKey("option")) ?? c.str(AnyKey("optionContent")) ?? ""
    }
}

struct Analysis: Decodable, Identifiable, Hashable {
    var id: String
    var content: String
    var labelOne: String?
    var labelTwo: String?

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        id = c.str(AnyKey("id")) ?? UUID().uuidString
        content = c.str(AnyKey("content")) ?? ""
        labelOne = c.str(AnyKey("labelsOne"))
        labelTwo = c.str(AnyKey("labelsTwo"))
    }

    var label: String { [labelOne, labelTwo].compactMap { $0 }.first(where: { !$0.isEmpty }) ?? "解析" }
}

struct Asset: Decodable, Hashable {
    var assetType: String
    var mimeType: String?
    var url: URL?

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        assetType = c.str(AnyKey("assetType")) ?? ""
        mimeType = c.str(AnyKey("mimeType"))
        url = c.str(AnyKey("url")).flatMap(URL.init(string:))
    }
}

// MARK: - 原文（阅读段落 / 听力逐句时间轴）

struct ArticleDoc: Decodable {
    var title: String?
    var segments: [Segment]

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        title = c.str(AnyKey("title"))
        segments = c.list(AnyKey("segments"))
        // 句子编号按全局编号处理；若数据是段内编号，则重新编号
        let flat = segments.flatMap { $0.sentences.map(\.index) }
        if flat != Array(0..<flat.count) {
            var n = 0
            for si in segments.indices {
                for ti in segments[si].sentences.indices {
                    segments[si].sentences[ti].index = n
                    n += 1
                }
            }
        }
    }

    var sentences: [Sentence] { segments.flatMap(\.sentences) }

    func segmentIndex(containing sentence: Int) -> Int? {
        segments.firstIndex { seg in seg.sentences.contains { $0.index == sentence } }
    }
}

struct Segment: Decodable, Identifiable {
    var id = UUID()
    var speaker: String?
    var start: Double?
    var end: Double?
    var sentences: [Sentence]

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        start = c.double(AnyKey("start_time"))
        end = c.double(AnyKey("end_time"))
        sentences = c.list(AnyKey("sentences"))
        if let sp = try? c.nestedContainer(keyedBy: AnyKey.self, forKey: AnyKey("speaker")) {
            speaker = sp.str(AnyKey("name"))
        }
        if sentences.isEmpty, let t = c.str(AnyKey("text")) {
            sentences = [Sentence(index: 0, text: t, start: start, end: end)]
        }
    }
}

struct Sentence: Decodable, Identifiable, Hashable {
    var index: Int
    var text: String
    var start: Double?
    var end: Double?
    var id: Int { index }

    init(index: Int, text: String, start: Double?, end: Double?) {
        self.index = index; self.text = text; self.start = start; self.end = end
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        index = c.int(AnyKey("sentence_index")) ?? 0
        text = c.str(AnyKey("text")) ?? ""
        start = c.double(AnyKey("start_time"))
        end = c.double(AnyKey("end_time"))
    }
}

// MARK: - 写作

struct WritingDoc: Decodable, Identifiable {
    var id: String
    var title: String
    var titleZh: String?
    var parts: [WritingPart]

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        var unitId: String?
        var t: String?
        var tz: String?
        if let u = try? c.nestedContainer(keyedBy: AnyKey.self, forKey: AnyKey("unit")) {
            unitId = u.str(AnyKey("unitId")) ?? u.str(AnyKey("id"))
            t = u.str(AnyKey("title"))
            tz = u.str(AnyKey("titleZh"))
        }
        parts = c.list(AnyKey("parts"))
        id = unitId ?? parts.first?.id ?? UUID().uuidString
        title = t ?? ""
        titleZh = tz
    }
}

struct WritingPart: Decodable, Identifiable {
    var id: String
    var description: String?
    var taskType: String?
    var topicType: String?
    var articleJSON: String?
    var imageURLs: [URL]
    var supplements: [String]

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        id = c.str(AnyKey("id")) ?? UUID().uuidString
        description = c.str(AnyKey("description"))
        taskType = c.str(AnyKey("writingTaskType"))
        topicType = c.str(AnyKey("writingTopicType"))
        articleJSON = c.str(AnyKey("articleJson"))
        let assets: [Asset] = c.list(AnyKey("assets"))
        imageURLs = assets.filter { $0.assetType == "image" || ($0.mimeType ?? "").hasPrefix("image") }.compactMap(\.url)
        var sup: [String] = []
        if var groups = try? c.nestedUnkeyedContainer(forKey: AnyKey("groups")) {
            while !groups.isAtEnd {
                if let g = try? groups.nestedContainer(keyedBy: AnyKey.self) {
                    for k in ["supplementPrompt1", "supplementPrompt2"] {
                        if let s = g.str(AnyKey(k)), !s.isEmpty { sup.append(s) }
                    }
                } else { break }
            }
        }
        supplements = sup
    }

    var promptSentences: [String] {
        guard let s = articleJSON, let d = s.data(using: .utf8),
              let doc = try? JSONDecoder().decode(ArticleDoc.self, from: d) else { return [] }
        return doc.segments.map { $0.sentences.map(\.text).joined(separator: " ") }
    }

    var isTask1: Bool { (taskType ?? "").hasPrefix("task1") }
}
