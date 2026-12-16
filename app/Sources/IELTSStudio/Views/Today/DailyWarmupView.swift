import SwiftUI

struct DailyWarmupView: View {
    let date: Date
    let onFinish: () -> Void
    @Environment(AppModel.self) private var app
    @State private var picks: [Int: DailyWarmup.Answer] = [:]
    @State private var score: Int?
    @State private var error: String?

    private var exercise: DailyWarmup { .forDay(date) }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Label("阅读热身", systemImage: "book.pages").font(.title3.bold())
                Pill(text: "原创 · 判断题", color: .indigo)
                Spacer()
                if let score {
                    Text("首答 \(score) / \(exercise.questions.count)").font(.headline).monospacedDigit()
                }
                Button("返回", action: onFinish).keyboardShortcut(.cancelAction)
            }.padding(.horizontal, 24).padding(.vertical, 16)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    GlassCard(tint: .indigo, padding: 14) {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(exercise.title).font(.system(size: 22, weight: .bold, design: .serif))
                            Text(exercise.passage).font(.system(size: 17, design: .serif)).lineSpacing(4)
                                .fixedSize(horizontal: false, vertical: true)
                        }.textSelection(.enabled)
                    }
                    Text("与原文相符选 TRUE，矛盾选 FALSE，信息不足选 NOT GIVEN。")
                        .font(.callout).foregroundStyle(.secondary)
                    ForEach(exercise.questions.indices, id: \.self) { index in
                        question(index, exercise.questions[index])
                        if index + 1 < exercise.questions.count { Divider() }
                    }
                }.padding(.horizontal, 24).padding(.vertical, 18)
            }
            Divider()
            HStack {
                if let error {
                    Text(error).foregroundStyle(.orange)
                } else {
                    Text(score == nil ? "已答 \(picks.count) / \(exercise.questions.count) · 热身单独计分" : "今日首答已保存，明天再练新一组。")
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if score == nil {
                    Button("检查答案", action: submit)
                        .buttonStyle(.glassProminent).tint(.indigo)
                        .disabled(picks.count != exercise.questions.count)
                } else {
                    Button("完成", action: onFinish).buttonStyle(.glassProminent).tint(.indigo)
                }
            }.padding(.horizontal, 24).padding(.vertical, 14)
        }
        .frame(width: 740, height: 605)
        .background(AmbientBackground(tint: .indigo))
        .onAppear {
            do {
                if let stored = try app.study.warmupAnswers(on: date) { review(stored) }
            } catch { self.error = "无法读取今天的作答，请重新打开。" }
        }
    }

    private func question(_ index: Int, _ q: DailyWarmup.Question) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            Text("\(index + 1).  \(q.statement)").font(.body.weight(.medium)).fixedSize(horizontal: false, vertical: true)
            if score != nil, let pick = picks[index] {
                HStack(spacing: 12) {
                    Text("你的答案 \(pick.rawValue)").font(.callout.weight(.medium))
                    if pick == q.answer {
                        Label("正确", systemImage: "checkmark.circle.fill").foregroundStyle(Color.correct)
                    } else {
                        Label("正确答案 \(q.answer.rawValue)", systemImage: "xmark.circle.fill").foregroundStyle(Color.wrong)
                    }
                }
                Text(q.explanation).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else {
                HStack(spacing: 8) {
                    ForEach(DailyWarmup.Answer.allCases, id: \.self) { answer in
                        let selected = picks[index] == answer
                        Button { picks[index] = answer } label: {
                            Text(answer.rawValue).font(.callout.weight(.semibold))
                                .padding(.vertical, 5).frame(width: 104)
                                .foregroundStyle(selected ? Color.white : .primary)
                                .background(selected ? Color.indigo : Color.primary.opacity(0.08), in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("第 \(index + 1) 题 \(answer.rawValue)")
                        .accessibilityAddTraits(selected ? .isSelected : [])
                    }
                }
            }
        }
    }

    private func submit() {
        do {
            let answers = exercise.questions.indices.compactMap { picks[$0] }
            review(try app.study.submitWarmup(answers, on: date))
            app.refresh()
        } catch { self.error = "未能保存作答，请重试。" }
    }

    private func review(_ answers: [DailyWarmup.Answer]) {
        error = nil
        picks = Dictionary(uniqueKeysWithValues: answers.enumerated().map { ($0.offset, $0.element) })
        score = exercise.score(answers)
    }
}
