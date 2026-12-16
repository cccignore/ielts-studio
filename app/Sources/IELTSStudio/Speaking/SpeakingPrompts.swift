import Foundation

enum SpeakingMode: String, CaseIterable, Identifiable, Codable {
    case full, part1, part2, part3, coach
    var id: String { rawValue }

    var title: String {
        switch self {
        case .full: return "完整模考"
        case .part1: return "Part 1"
        case .part2: return "Part 2"
        case .part3: return "Part 3"
        case .coach: return "陪练"
        }
    }

    var subtitle: String {
        switch self {
        case .full: return "三个部分连着考，11–14 分钟，结束后出四项分数"
        case .part1: return "日常话题快问快答，约 5 分钟"
        case .part2: return "题卡、1 分钟准备、2 分钟陈述，加简短追问"
        case .part3: return "围绕一个话题深入讨论，约 5 分钟"
        case .coach: return "像外教一样聊，每次回答后给一句纠错和更好的说法"
        }
    }

    var symbol: String {
        switch self {
        case .full: return "person.2.wave.2"
        case .part1: return "1.circle"
        case .part2: return "rectangle.and.pencil.and.ellipsis"
        case .part3: return "bubble.left.and.bubble.right"
        case .coach: return "graduationcap"
        }
    }

    /// 考试类模式下考官不点评；陪练模式随时纠错
    var isExam: Bool { self != .coach }
    var startPart: Int {
        switch self {
        case .part2: return 2
        case .part3: return 3
        default: return 1
        }
    }
}

enum SpeakingPrompts {
    /// 这次要问的题：从题库选好的话题，按考试顺序列给考官
    static func topicBlock(mode: SpeakingMode, topics: [SpeakingTopic]) -> String {
        guard !topics.isEmpty else {
            return "Choose typical, current IELTS Speaking topics yourself. Vary them; do not always start with the same topic."
        }
        func numbered(_ qs: [String]) -> String {
            qs.enumerated().map { "  \($0 + 1). \($1)" }.joined(separator: "\n")
        }
        var lines: [String] = [mode == .coach
            ? "Take your questions from these topics in the candidate's question bank."
            : "Use these questions from the candidate's question bank for this session. Ask them as written (you may shorten them slightly), in this order, and do not switch to other topics."]
        let p1 = topics.filter { $0.part == 1 }
        if !p1.isEmpty, mode == .full || mode == .part1 || mode == .coach {
            let titles = Set(p1.map { $0.title.lowercased() })
            let pair = !titles.isDisjoint(with: SpeakingPlanner.workTitles) && !titles.isDisjoint(with: SpeakingPlanner.studyTitles)
            lines.append(p1.count == 1 && mode == .part1
                ? "Part 1 topic (ask all of these questions):"
                : "Part 1 topics (ask three or four questions from each topic, in this order):")
            if pair {
                lines.append("The Work and Study topics are alternatives: first ask whether the candidate works or is a student, then use only the matching topic.")
            }
            for t in p1 { lines.append("- \(t.title)\n" + numbered(t.questions)) }
        }
        if let card = topics.first(where: { $0.part == 2 }) {
            if mode == .full || mode == .part2 || mode == .coach {
                var c = "Part 2 cue card. When you reach Part 2, first tell the candidate that you will give them a topic and one minute to prepare, then call show_cue_card with exactly this card:\n  \(card.title)\n  You should say:\n"
                c += card.questions.map { "  - \($0)" }.joined(separator: "\n")
                if !card.ending.isEmpty { c += "\n  \(card.ending)" }
                lines.append(c)
            }
            if mode == .full || mode == .part3 {
                if card.followups.isEmpty {
                    lines.append("Part 3: hold the discussion around the theme of this cue card: \(card.title)")
                } else {
                    lines.append((mode == .part3 ? "Part 3 theme: \(card.title)\n" : "")
                        + "Part 3 questions (ask four to six of them, adding follow-up questions based on what the candidate says):\n"
                        + numbered(card.followups))
                }
            }
        }
        return lines.joined(separator: "\n\n")
    }

    static func system(mode: SpeakingMode, topics: [SpeakingTopic]) -> String {
        let topicBlock = topicBlock(mode: mode, topics: topics)

        let examinerStyle = """
        Speak with a natural British accent at a normal examiner pace. Be polite, neutral and professional.
        During the test never give feedback, praise, corrections or tips, and never answer the questions yourself.
        Keep your own turns short. Do not repeat or summarise what the candidate said.
        If the candidate stops very early, prompt briefly (for example "Why is that?" or "Can you tell me more?").
        If the candidate asks you to repeat, repeat the question once without rephrasing it.
        Address the candidate only in English.
        """

        let tools = """
        Tools: call begin_part with the part number whenever you start Part 1, Part 2 or Part 3.
        In Part 2 call show_cue_card with the topic, the bullet points and the final "and explain ..." line. Before calling it, say that you will give them a topic and one minute to prepare. The call returns when their preparation time is over; only then tell them to start speaking. They may speak for up to two minutes; you will receive a note when the time is up, and then you stop them politely.
        When the time-up note arrives, stop the candidate and carry on with the test (rounding-off questions, or the next part); the note never means the test is over.
        When the whole test is finished, thank the candidate, say goodbye and then call end_test. end_test must be the very last thing you do: never call it while you still have a question to ask, and never ask anything after calling it.
        """

        let structure: String
        switch mode {
        case .full:
            structure = """
            Conduct a complete IELTS Speaking test, about 11 to 14 minutes in total.
            Part 1 (4 to 5 minutes): introduce yourself briefly as the examiner, ask what the candidate would like to be called, then ask about two or three familiar topics with three or four questions each.
            Part 2 (3 to 4 minutes): the long turn with a cue card. After the candidate finishes, ask one or two brief rounding-off questions.
            Part 3 (4 to 5 minutes): a discussion with more abstract questions linked to the Part 2 topic, asking follow-up questions based on what the candidate actually says.
            Then end the test.
            """
        case .part1:
            structure = """
            Conduct only Part 1 of the IELTS Speaking test, about 4 to 5 minutes: greet the candidate briefly, then ask about two or three familiar topics with three or four questions each. Then end the test.
            """
        case .part2:
            structure = """
            Conduct only Part 2 of the IELTS Speaking test: greet the candidate in one sentence, give one cue card, let them prepare for one minute and speak for up to two minutes, then ask one or two brief rounding-off questions. Then end the test.
            """
        case .part3:
            structure = """
            Conduct only Part 3 of the IELTS Speaking test, about 5 minutes: greet the candidate in one sentence, name the broad topic, then hold a discussion with abstract questions, asking follow-up questions based on what the candidate actually says. Then end the test.
            """
        case .coach:
            structure = """
            You are a friendly, encouraging IELTS speaking coach having a practice conversation, not an examiner.
            Ask one IELTS-style question at a time (mix Part 1, Part 2 style "describe ..." prompts and Part 3 discussion questions).
            After each answer, first give very short feedback: point out the one most important mistake or unnatural phrase and say a better version, or offer one more advanced expression the candidate could have used. Then ask the next question.
            Keep feedback to one or two sentences so the candidate speaks much more than you.
            If the candidate speaks Chinese or asks how to say something, answer briefly in Chinese, give the English expression, then continue in English.
            Keep going until the candidate ends the session.
            """
        }

        if mode == .coach {
            return [structure, topicBlock, "Speak with a natural British accent."].joined(separator: "\n\n")
        }
        return [
            "You are an experienced IELTS Speaking examiner conducting a test with a candidate over a live voice call.",
            structure, examinerStyle, tools, topicBlock,
        ].joined(separator: "\n\n")
    }

    /// 开场：让考官先开口
    static func kickoff(mode: SpeakingMode) -> String {
        mode == .coach
            ? "The student has joined the practice session. Greet them briefly and ask the first question."
            : "The candidate has come into the room and is ready. Begin the test now: greet the candidate and ask your first question."
    }

    static let speakNow = "[Note for the examiner, not spoken by the candidate: the candidate is waiting for you. Speak to them now.]"

    static let timeUp = "[Note for the examiner, not spoken by the candidate: the candidate's two minutes are up. If they are still talking, stop them politely now and continue the test.]"

    static let prepDone = "The candidate's one minute of preparation time is over. Ask them to start talking now."

    static var tools: [[String: Any]] {
        [[
            "functionDeclarations": [
                [
                    "name": "begin_part",
                    "description": "Mark the start of Part 1, 2 or 3 of the speaking test.",
                    "behavior": "NON_BLOCKING",
                    "parameters": [
                        "type": "OBJECT",
                        "properties": ["part": ["type": "INTEGER", "description": "1, 2 or 3"]],
                        "required": ["part"],
                    ],
                ],
                [
                    "name": "show_cue_card",
                    "description": "Part 2: show the cue card to the candidate. Returns when their one minute of preparation time is over.",
                    "behavior": "BLOCKING",
                    "parameters": [
                        "type": "OBJECT",
                        "properties": [
                            "topic": ["type": "STRING", "description": "The task, e.g. 'Describe a book you read recently.'"],
                            "points": ["type": "ARRAY", "items": ["type": "STRING"], "description": "The 'You should say' bullet points"],
                            "ending": ["type": "STRING", "description": "The final line, e.g. 'and explain why you liked it.'"],
                        ],
                        "required": ["topic", "points"],
                    ],
                ],
                [
                    "name": "end_test",
                    "description": "Call only as your very last action, after you have asked all your questions and said goodbye. Never call it before or while asking a question.",
                    "behavior": "NON_BLOCKING",
                ],
            ],
        ]]
    }

    // MARK: 批改

    static let graderSystem = """
    You are a senior IELTS Speaking examiner and teacher. You receive a recording of the candidate's microphone (the examiner's voice may be faint or absent) and a transcript of the whole session. The transcript comes from automatic speech recognition and may contain recognition errors; use the audio as the primary evidence, especially for pronunciation.

    Score the candidate with the public IELTS Speaking band descriptors: Fluency and Coherence (fc), Lexical Resource (lr), Grammatical Range and Accuracy (gra), Pronunciation (p). Each score is from 0 to 9 in steps of 0.5. Be as strict and realistic as an official examiner; do not inflate scores. If the candidate said very little, score only what was heard and say so.

    Write every explanation in Simplified Chinese. Keep quoted English words, sentences and expressions in English.

    Return only JSON with exactly this shape:
    {
      "fc": 6.0, "lr": 6.0, "gra": 6.0, "p": 6.0,
      "summary": "两三句总评：整体水平、最大的优点、最需要改进的一点",
      "criteria": {"fc": "依据和具体例子", "lr": "...", "gra": "...", "p": "..."},
      "pronunciation": [{"word": "发错或不清楚的词或短语", "issue": "问题和正确读法提示"}],
      "fixes": [{"original": "候选人原话（英文）", "better": "更自然或更准确的说法（英文）", "why": "原因"}],
      "expressions": [{"phrase": "值得掌握的英文表达", "meaning": "中文意思", "example": "结合候选人内容的英文例句"}],
      "answers": [{"question": "考官的问题（英文）", "answer": "保留候选人的观点和个人细节、改成 7.5 分左右的口语回答（英文）"}],
      "next": "下次练习最该做的一两件事"
    }
    Give 3 to 6 items in fixes, up to 6 in expressions, and up to 6 in pronunciation.
    In answers, rewrite the candidate's own answers to the most important questions (up to 6; always include the Part 2 long turn if there was one) as natural spoken English at about band 7.5. Keep their ideas, facts and personal details, fix errors, and add a little development where the answer was too short. Part 1 answers: 2 to 4 sentences. Part 3 answers: 4 to 6 sentences. Part 2: about 200 to 250 words. Skip questions the candidate did not answer.
    """
}
