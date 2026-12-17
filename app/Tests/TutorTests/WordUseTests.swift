import XCTest
@testable import IELTSStudio

final class WordUseTests: XCTestCase {
    private let now = Calendar.current.date(bySettingHour: 10, minute: 0, second: 0, of: Date())!
    private func store() -> StudyStore { StudyStore(databasePath: ":memory:") }
    private func scene() throws -> WordScene { try XCTUnwrap(WordScene.bundled.first) }

    func testScenesCoverEveryTopicWordWithFreshConnectedMaterial() throws {
        let scenes = WordScene.bundled
        let keys = Set(WordBank.shared.entries.prefix(120).map(\.word))
        let missing = keys.subtracting(scenes.flatMap(\.words))
        XCTAssertTrue(missing.isEmpty, missing.sorted().joined(separator: ", "))
        XCTAssertEqual(scenes.count, 40)
        let db = store()
        let bank = WordExample.bundled.values.flatMap { $0 } + WordExample.families.values.flatMap { $0 }
        try db.cacheExamples(bank)
        let lines = scenes.flatMap(\.lines)
        XCTAssertEqual(Set(lines.map(\.fingerprint)).count, 200)
        for line in lines {
            XCTAssertEqual(try db.cacheExamples([line]), 1, line.sentence)
            XCTAssertFalse(WordExample.tokens(line.blank).contains(line.answer))
        }
    }

    func testListeningTracksExtraWordsAndOnlyMarksTheTargetWhenMissing() {
        let line = WordExample(word: "analyse", sentence: "We must analyse the new data.", answer: "analyse",
                               translation: "需要分析新数据。")
        let correct = SentenceMatch(line, input: "we must ANALYZE the new data!")
        XCTAssertEqual(correct.percent, 100)
        XCTAssertTrue(correct.targetCorrect)
        XCTAssertEqual(correct.typed[2].text, "ANALYZE")
        let extra = SentenceMatch(line, input: "we really must analyse the new data")
        XCTAssertLessThan(extra.percent, 100)
        XCTAssertTrue(extra.targetCorrect)
        XCTAssertFalse(extra.typed[1].ok)
        let missed = SentenceMatch(line, input: "we must check the new data")
        XCTAssertFalse(missed.targetCorrect)
        XCTAssertFalse(missed.reference[2].ok)
        XCTAssertEqual(SentenceMatch(line, input: "").percent, 0)
    }

    func testGeneratedSceneRejectsWrongWordsDuplicatesAndIncompleteAnswers() throws {
        let original = try scene()
        let json = String(decoding: try JSONEncoder().encode(original), as: UTF8.self)
        let parsed = try XCTUnwrap(WordScene.parse(json, targets: original.words, provider: .agy))
        XCTAssertEqual(parsed.words, original.words)
        XCTAssertEqual(parsed.source, "agy CLI")
        XCTAssertNil(WordScene.parse(json, targets: ["evidence"], provider: .claude))
        XCTAssertNil(WordScene.parse("no response", targets: original.words, provider: .agy))
        let repeated = WordScene(title: original.title, reading: original.reading,
                                 listening: Array(original.reading.prefix(2)), source: "bad")
        XCTAssertFalse(repeated.valid)
        let db = store()
        try db.cacheExamples([original.reading[0]])
        let other = try db.wordUsePlan(db.roundDashboard(on: now))
        XCTAssertNotEqual(other.local?.title, original.title)
        XCTAssertThrowsError(try db.openWordUse(original, preferred: []))
        XCTAssertNil(try db.wordUsePlan(db.roundDashboard(on: now)).current)
    }

    func testFeedbackRequiresTargetAndChineseAdvice() throws {
        let item = try XCTUnwrap(WordBank.shared.byWord["evidence"])
        let valid = #"{"natural":false,"revision":"We need stronger evidence.","feedback":"这里用不可数名词。","collocation":"strong evidence"}"#
        XCTAssertNotNil(SentenceFeedback.parse(valid, item: item))
        XCTAssertNil(SentenceFeedback.parse(valid.replacingOccurrences(of: "evidence.", with: "proof."), item: item))
        XCTAssertNil(SentenceFeedback.parse(valid.replacingOccurrences(of: "这里用不可数名词。", with: "ok"), item: item))
        XCTAssertNil(SentenceFeedback.parse("Please sign in", item: item))
        var round = WordUseRound(scene: try scene(), target: "evidence")
        round.writing = "We need stronger evidencebased claims."
        XCTAssertNotNil(round.writingIssue)
        round.writing = "That is clear evidence."
        XCTAssertNil(round.writingIssue)
    }

    @MainActor
    func testBothCliAdaptersForGenerationAndWritingWithLocalFixtures() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let original = try scene()
        let targets = original.words.compactMap { WordBank.shared.byWord[$0] }
        let json = String(decoding: try JSONEncoder().encode(original), as: UTF8.self)
        let feedback = #"{"natural":true,"revision":"We booked accommodation on campus.","feedback":"搭配自然。","collocation":"book accommodation"}"#
        let sentence = "We booked accommodation on campus."
        let path = directory.appendingPathComponent("fixture")
        let capture = directory.appendingPathComponent("material")
        let output = directory.appendingPathComponent("reply")
        let script = """
        #!/bin/sh
        cat > '\(capture.path)'
        cat '\(output.path)'
        """
        try script.write(to: path, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: path.path)
        for provider in TutorProvider.allCases {
            let key = provider.id + "Command"
            let before = UserDefaults.standard.object(forKey: key)
            defer { UserDefaults.standard.set(before, forKey: key) }
            UserDefaults.standard.set(path.path, forKey: key)
            let ai = WordPracticeAI()
            for generate in [true, false] {
                let text = generate ? json : feedback
                let message: [String: Any] = provider == .claude
                    ? ["type":"result", "result":text, "is_error":false]
                    : ["event":"result", "result":["status":"SUCCESS","response":text]]
                try JSONSerialization.data(withJSONObject: message).write(to: output)
                let done = expectation(description: "Returns structured result")
                if generate {
                    ai.generate(targets, provider: provider) { returned in
                        XCTAssertEqual(returned.words, original.words)
                        done.fulfill()
                    }
                } else {
                    ai.review(targets[0], sentence: sentence, provider: provider) { reply in
                        XCTAssertEqual(reply.revision, sentence)
                        done.fulfill()
                    }
                }
                await fulfillment(of: [done], timeout: 4)
                XCTAssertFalse(ai.running)
                XCTAssertNil(ai.issue)
                let material = try String(contentsOf: capture, encoding: .utf8)
                XCTAssertEqual(material.contains(sentence), !generate)
                XCTAssertFalse(material.contains(original.reading[0].sentence))
                XCTAssertEqual(material.contains(targets[0].meaning), generate)
            }
        }
    }

    func testPracticeResumesWithoutCountingTimeOrAnswersTwice() throws {
        let db = store()
        let source = try scene()
        let key = source.words[0]
        let old = try db.gradeWord(key, previous: nil, grade: .good, mode: .spell, seconds: 4, at: now.addingTimeInterval(-86400))
        let before = try db.roundDashboard(on: now)
        var r = try db.openWordUse(source, preferred: [key], on: now)
        XCTAssertEqual(r.target, key)
        XCTAssertThrowsError(try db.openWordUse(source, preferred: [], on: now))
        XCTAssertEqual(try db.cachedExamples(key, available: true).count, 0)
        r.spent = 4
        r.gaps[0] = "partial"
        let stale = r
        r = try db.saveWordUse(r)
        XCTAssertThrowsError(try db.saveWordUse(stale, submit: true, at: now))
        let plan = try db.wordUsePlan(before)
        XCTAssertEqual(plan.current?.gaps[0], "partial")
        XCTAssertEqual(plan.current?.spent, 4)
        XCTAssertNotEqual(plan.local?.title, source.title)
        r.gaps = source.reading.map(\.answer)
        r.gaps[1] = "unknown"
        r = try db.saveWordUse(r, submit: true, at: now)
        XCTAssertThrowsError(try db.saveWordUse(r, submit: true, at: now))
        XCTAssertEqual(r.missed, [source.words[1]])
        XCTAssertFalse(try db.roundDashboard(on: now).complete)
        for step in 1...2 {
            r.step = step
            r.checked = false
            r.spent = 10
            r.dictations[step - 1] = source.listening[step - 1].sentence
            r = try db.saveWordUse(r, submit: true, at: now)
        }
        r.step = 3
        r.checked = false
        r.spent = 15
        r.writing = "I need a new place to live."
        XCTAssertThrowsError(try db.saveWordUse(r, submit: true, at: now))
        r.writing = "The university provides \(key) for international students."
        XCTAssertNil(r.writingIssue)
        r = try db.saveWordUse(r, submit: true, at: now)
        XCTAssertNotNil(r.finished)
        XCTAssertThrowsError(try db.saveWordUse(r, submit: true, at: now))
        let after = try db.roundDashboard(on: now)
        XCTAssertEqual(after.count, 1)
        XCTAssertEqual(after.activeTime, 39)
        XCTAssertEqual(after.appliedWords, 3)
        XCTAssertEqual(after.day.memory[key], old)
        XCTAssertEqual(after.mastery[key]?.records[.spelling]?.recent, [2])
        XCTAssertEqual(after.reviewed, 1)
        XCTAssertGreaterThanOrEqual(db.learningStreak(on: now), 1)
        let next = try db.wordUsePlan(after)
        XCTAssertNil(next.current)
        XCTAssertEqual(next.recent.first?.writing, r.writing)
        XCTAssertEqual(next.targets.first?.word, source.words[1])
        XCTAssertEqual(next.targets.count, 3)
        XCTAssertFalse(next.targets.contains(where: { $0.word == key }))
        XCTAssertEqual(after.round.queue.first { $0.stage == .look }?.word, source.words[1])
        XCTAssertTrue(try db.recentUseMisses(on: now.addingTimeInterval(8 * 86400)).isEmpty)
        XCTAssertEqual(try db.roundDashboard(on: now.addingTimeInterval(86400)).count, 0)
    }
}
