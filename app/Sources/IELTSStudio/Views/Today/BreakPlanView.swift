import SwiftUI

struct BreakPlanView: View {
    @Environment(AppModel.self) private var app
    let plan: FlexiblePlan
    let generator: BriefGenerator
    let start: (BreakStep) -> Void
    @AppStorage("briefProvider") private var provider = TutorProvider.claude
    @State private var desired: BriefSubject?
    @State private var budget = BreakLength.six
    // Once started, keep the other suggested tasks stable as results arrive.
    @State private var chosen: [BreakStep]?

    private var steps: [BreakStep] { chosen ?? plan.steps(for: budget) }
    private var remaining: [BreakStep] { steps.filter { !$0.done(in: plan.activity) } }
    private var ready: Bool { plan.activity.completed }

    var body: some View {
        GlassCard(tint: .indigo) {
            VStack(alignment: .leading, spacing: 16) {
                HStack(spacing: 14) {
                    Text("这次有多久？").font(.headline)
                    Picker("这次有多久", selection: $budget) {
                        ForEach(BreakLength.allCases) { span in
                            Text("\(span.rawValue) 分钟").tag(span)
                        }
                    }
                    .labelsHidden().pickerStyle(.segmented).frame(maxWidth: 320)
                    .onChange(of: budget) { _, _ in chosen = nil }
                    Spacer()
                    if remaining.isEmpty {
                        Button("再排一轮") { chosen = nil }.buttonStyle(.glassProminent).tint(.indigo)
                    } else {
                        Menu {
                            ForEach(plan.alternatives(minutes: budget.slots[0], avoiding: [])) { option in
                                Button { choose(option) } label: {
                                    Label("\(option.task.title) · \(option.minutes) 分钟", systemImage: option.task.symbol)
                                }
                            }
                        } label: { Label("换个任务", systemImage: "arrow.triangle.2.circlepath") }
                        .fixedSize()
                    }
                }
                ForEach(steps) { step in row(step) }
                if remaining.isEmpty, let next = plan.steps(for: budget).first {
                    Label("下一轮建议 · \(next.task.title)　\(next.reason)", systemImage: "arrow.forward.circle")
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Divider()
                generation
                HStack(spacing: 14) {
                    Text("近 7 天").foregroundStyle(.secondary)
                    ForEach(BriefSubject.allCases) { subject in
                        let days = plan.activity.days[subject, default: 0]
                        Button { practice(subject) } label: {
                            Label("\(subject.title) \(days) 天", systemImage: subject.symbol)
                                .foregroundStyle(plan.activity.practiced.contains(subject) ? Color.green : .primary)
                        }
                        .buttonStyle(.glass)
                        .help("直接练\(subject.title) · \(budget == .three ? 3 : 6) 分钟")
                    }
                    Spacer(minLength: 0)
                }.font(.callout)
            }
        }
        .onChange(of: generator.revision) { _, _ in
            guard let subject = generator.subject else { return }
            choose(customStep(subject))
        }
    }

    private var generation: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 10) {
                Label("AI 短练", systemImage: "sparkles").font(.headline)
                Picker("出题范围", selection: $desired) {
                    Text("按表现推荐").tag(BriefSubject?.none)
                    ForEach(BriefSubject.allCases) { subject in
                        Text(subject.title).tag(Optional(subject))
                    }
                }.labelsHidden().frame(width: 125).disabled(generator.running)
                Picker("短练服务", selection: $provider) {
                    ForEach(TutorProvider.allCases) { Text($0.title).tag($0) }
                }.labelsHidden().frame(width: 115).disabled(generator.running)
                Spacer()
                if generator.running {
                    ProgressView().controlSize(.small)
                    Button("取消生成") { generator.cancel() }.buttonStyle(.glass)
                } else {
                    Button("生成新题") {
                        generator.generate(BriefRequest(plan: plan, subject: desired), provider: provider, store: app.study)
                    }.buttonStyle(.glass).tint(.indigo)
                }
            }
            if let issue = generator.issue {
                Text(issue).font(.callout).foregroundStyle(.orange)
            } else if generator.running {
                Text(generator.status ?? "正在出题…").font(.callout).foregroundStyle(.indigo)
            } else if let subject = generator.subject, let info = plan.profile.advice[subject] {
                Text("\(subject.title)备题 \(info.count) 道 · \(info.focus.title) · \(info.strategy)")
                    .font(.callout).foregroundStyle(.indigo).fixedSize(horizontal: false, vertical: true)
            }
            Text("仅点生成时发送训练点和表现汇总，不发送原始作答。听读含一次独立复核，使用所选 CLI 的额度。")
                .foregroundStyle(.secondary).font(.caption).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func row(_ step: BreakStep) -> some View {
        let done = step.done(in: plan.activity)
        let active = remaining.first == step
        let resume = resuming(step)
        return HStack(spacing: 14) {
            Image(systemName: done ? "checkmark.circle.fill" : step.task.symbol)
                .font(.system(size: 20, weight: .semibold)).foregroundStyle(done ? Color.green : .indigo)
                .frame(width: 42, height: 42)
                .background((done ? Color.green : .indigo).opacity(0.10), in: .circle)
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(step.task.title).font(.headline)
                    Pill(text: "约 \(step.minutes) 分钟", color: .indigo)
                }
                Text(done ? "已完成" : resume ? "已保存进度，续练后再用新题。" : step.reason)
                    .font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            if !done {
                if active {
                    Button(resume ? "继续练习" : ready ? "开始加练" : "开始练习") { launch(step) }
                        .buttonStyle(.glassProminent).tint(.indigo).controlSize(.large)
                } else {
                    Button("选做") { launch(step) }.buttonStyle(.glass)
                }
            }
        }
    }

    private func resuming(_ step: BreakStep) -> Bool {
        switch step.task {
        case .words: return plan.resumeWords
        case .applied: return plan.resumeApplied
        case .skill(let subject): return plan.activity.drafts[subject] == step.minutes
        default: return false
        }
    }

    private func launch(_ step: BreakStep) {
        chosen = steps
        start(step)
    }

    private func choose(_ first: BreakStep) {
        chosen = plan.steps(for: budget, first: first)
    }

    private func practice(_ subject: BriefSubject) {
        if let step = remaining.first(where: { $0.task == .skill(subject) }) {
            launch(step)
            return
        }
        let step = customStep(subject)
        choose(step)
        start(step)
    }

    private func customStep(_ subject: BriefSubject) -> BreakStep {
        let slot = budget == .three ? 3 : 6
        let minutes = min(slot, plan.activity.drafts[subject] ?? slot)
        let task = BreakTask.skill(subject)
        let target = plan.profile.focus(subject)
        let reason = target.flatMap { $0.priority >= 60 ? $0.summary : nil }
        return BreakStep(task: task, minutes: minutes, reason: reason ?? "按当前时长安排\(subject.title)短练。",
                         previous: plan.activity.today[task, default: 0])
    }
}
