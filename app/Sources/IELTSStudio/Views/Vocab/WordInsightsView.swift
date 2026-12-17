import SwiftUI

struct WordInsightsView: View {
    let info: RoundDashboard
    let practice: () -> Void
    @State private var details = false

    var body: some View {
        GlassCard {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 10) {
                    Label("掌握情况", systemImage: "chart.bar.xaxis").font(.title3.bold())
                    if !info.weak.isEmpty {
                        Pill(text: "待巩固 \(info.weak.count) 词", color: .orange)
                    }
                    Spacer()
                    if !info.mastery.isEmpty {
                        Button("逐词查看") { details = true }.buttonStyle(.glass)
                    }
                    if info.focusCount > 0 {
                        Button { practice() } label: {
                            Label("弱项加练 · \(info.focusCount) 词", systemImage: "scope")
                        }.buttonStyle(.glassProminent).tint(.orange)
                    }
                }
                HStack(spacing: 18) {
                    ForEach(WordSkill.allCases, id: \.self) { skill in
                        let scores = info.mastery.values.compactMap { $0.records[skill] }
                        let score = RoundScore(correct: scores.reduce(0) { $0 + $1.correct },
                                               total: scores.reduce(0) { $0 + $1.recent.count })
                        VStack(alignment: .leading, spacing: 5) {
                            Text(skill.title).font(.callout).foregroundStyle(.secondary)
                            Text(score.total < 3 ? "待评估" : score.rate)
                                .font(.title3.bold().monospacedDigit())
                            ProgressView(value: Double(score.correct), total: Double(max(1, score.total)))
                                .tint(.orange)
                            Text("独立答对 \(score.correct)/\(score.total)").font(.caption).foregroundStyle(.secondary)
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                if let profile = info.weak.first, let item = WordBank.shared.byWord[profile.word] {
                    Divider()
                    HStack(spacing: 10) {
                        Pill(text: profile.stubborn ? "顽固词" : "建议巩固", color: .orange)
                        Text(item.word).font(.headline)
                        Text(profile.reason).foregroundStyle(.secondary)
                        Spacer()
                        Text("建议练习  \(profile.next(for: item).name)").font(.callout)
                    }
                    if info.focusCount == 0 {
                        Text(info.resuming || !info.round.partial.isEmpty ? "请先完成未结束的一组练习。" :
                             "刚练过的弱项会间隔 10 分钟再测。").font(.caption).foregroundStyle(.secondary)
                    }
                }
                Text("每个词每项取最近 8 次首答，少于 3 题待评估。初见自评、抄写和轮内重测不计入。")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .sheet(isPresented: $details) { WordProfileList(info: info) }
    }
}

private struct WordProfileList: View {
    @Environment(\.dismiss) private var dismiss
    let info: RoundDashboard
    @State private var query = ""
    @State private var weakOnly = false

    private var results: [WordMastery] {
        let profiles = weakOnly ? info.weak : info.mastery.values.sorted { ($0.last, $0.word) > ($1.last, $1.word) }
        guard !query.isEmpty else { return profiles }
        return profiles.filter {
            $0.word.localizedCaseInsensitiveContains(query) || WordBank.shared.byWord[$0.word]?.meaning.contains(query) == true
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 15) {
                Text("逐词掌握情况").font(.title2.bold())
                TextField("搜索单词或释义", text: $query).textFieldStyle(.roundedBorder).frame(width: 200)
                Toggle("仅看待巩固", isOn: $weakOnly).toggleStyle(.switch).controlSize(.small)
                Spacer()
                Button("完成") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            Text("每项显示独立答对次数和总题数。拼写连续错 3 次、词形错 2 次或未巩固的错误累计 4 次，会进入顽固词强化。")
                .font(.callout).foregroundStyle(.secondary)
            Divider()
            let matches = results
            if matches.isEmpty {
                ContentUnavailableView("没有匹配的词", systemImage: "magnifyingglass")
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 14) {
                        ForEach(matches) { profile in
                            if let item = WordBank.shared.byWord[profile.word] { row(item, profile) }
                        }
                    }
                }
            }
        }.padding(24).frame(width: 750, height: 530)
    }

    private func row(_ item: StudyWord, _ profile: WordMastery) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Button { Speaker.shared.say(item.word) } label: {
                    Image(systemName: "speaker.wave.2.fill").foregroundStyle(.orange)
                }.buttonStyle(.plain).accessibilityLabel("朗读 \(item.word)")
                Text(item.word).font(.title3.bold()).textSelection(.enabled)
                Text(item.meaning).lineLimit(1)
                Spacer()
                if profile.stubborn { Pill(text: "顽固词", color: .orange) }
                ForEach(item.uses, id: \.self) { role in Pill(text: role.rawValue) }
            }
            HStack(spacing: 10) {
                ForEach(WordSkill.allCases, id: \.self) { skill in
                    let record = profile.records[skill] ?? SkillRecord()
                    let value = record.recent.isEmpty ? "—" : "\(record.correct)/\(record.recent.count)"
                    Text("\(skill.title)  \(value)").font(.callout.monospacedDigit())
                        .foregroundStyle(profile.focus == skill ? Color.orange : Color.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            if let skill = profile.focus {
                let tip = WordFocus.tip(item, skill: skill)
                Text(profile.reason + (tip.isEmpty ? "" : "   ·   " + tip)).font(.callout)
            }
            Divider()
        }
    }
}
