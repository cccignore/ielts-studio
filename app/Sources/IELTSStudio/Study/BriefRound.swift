import Foundation

struct BriefPrompt: Codable {
    let subject: BriefSubject
    let title, passage, question, key, note: String
    var focus: BriefFocus?
    var level: BriefLevel?
    var source: String?
    var strategy: String?

    var trainingFocus: BriefFocus? {
        focus ?? Self.bank[subject]?.first { $0.passage == passage }?.focus
    }
    var fingerprint: String {
        passage.lowercased().split { !$0.isLetter && !$0.isNumber }.joined(separator: " ")
    }

    static let choices = ["TRUE", "FALSE", "NOT GIVEN"]
    static let bank: [BriefSubject: [BriefPrompt]] = {
        let prompts = WordBank.resource("Briefs").split(separator: "\n").compactMap { line -> BriefPrompt? in
            let fields = line.split(separator: "\t").map(String.init)
            guard fields.count == 7, let subject = BriefSubject(rawValue: fields[0]),
                  let focus = BriefFocus(rawValue: fields[6]), focus.subject == subject,
                  subject != .reading || choices.contains(fields[4]) else { return nil }
            return BriefPrompt(subject: subject, title: fields[1], passage: fields[2],
                               question: fields[3], key: fields[4], note: fields[5], focus: focus)
        }
        return Dictionary(grouping: prompts, by: \.subject)
    }()
}

struct BriefRound: Codable, Identifiable {
    let id: String
    let subject: BriefSubject
    let minutes: Int
    let prompts: [BriefPrompt]
    var version = 0
    var completed = false
    private(set) var index = 0
    private(set) var revealed = false
    private(set) var answers: [String]
    var played = false
    var spokenSeconds = 0
    var rating: BriefRating?
    var excluded: Set<Int>?
    var seconds: [Int: Int]?

    mutating func tick() {
        guard !revealed, !completed, subject == .reading || (subject == .listening && played) else { return }
        if seconds == nil { seconds = [:] }
        seconds?[index, default: 0] += 1
    }

    static func size(_ subject: BriefSubject, minutes: Int) -> Int {
        (subject == .reading || subject == .listening) && minutes == 6 ? 2 : 1
    }

    static func assemble(_ subject: BriefSubject, minutes: Int, prompts: [BriefPrompt]) -> Self? {
        guard [3,6].contains(minutes), prompts.count == size(subject, minutes: minutes),
              prompts.allSatisfy({ $0.subject == subject }) else { return nil }
        return Self(id: UUID().uuidString, subject: subject, minutes: minutes, prompts: prompts,
                    answers: Array(repeating: "", count: prompts.count))
    }

    static func make(_ subject: BriefSubject, minutes: Int, offset: Int) -> Self? {
        guard [3, 6].contains(minutes), offset >= 0,
              let bank = BriefPrompt.bank[subject], !bank.isEmpty else { return nil }
        let count = size(subject, minutes: minutes)
        let prompts = (0..<count).map { bank[(offset + $0) % bank.count] }
        return assemble(subject, minutes: minutes, prompts: prompts)
    }

    var current: BriefPrompt { prompts[index] }
    var answer: String {
        get { answers[index] }
        set { if !revealed { answers[index] = newValue } }
    }
    var requiredWords: Int { minutes == 3 ? 8 : 20 }
    var requiredSeconds: Int { minutes == 3 ? 15 : 30 }
    var wordCount: Int {
        answer.split { !($0.isASCII && $0.isLetter) && $0 != "'" && $0 != "-" }
            .filter { $0.contains(where: \.isLetter) }.count
    }
    var canCheck: Bool {
        guard !revealed, !completed else { return false }
        switch subject {
        case .listening: return played && Grader.normalize(answer).contains { $0.isLetter || $0.isNumber }
        case .reading: return BriefPrompt.choices.contains(answer)
        case .writing: return wordCount >= requiredWords
        case .speaking: return spokenSeconds >= requiredSeconds
        }
    }
    var canFinish: Bool { revealed && index == prompts.count - 1 }
    var correct: Bool? {
        guard revealed && (subject == .listening || subject == .reading) else { return nil }
        return Grader.textMatches(user: answer, key: current.key)
    }
    mutating func check() {
        if canCheck { revealed = true }
    }
    mutating func advance() {
        guard revealed, !canFinish else { return }
        index += 1
        revealed = false
        played = false
    }
}
