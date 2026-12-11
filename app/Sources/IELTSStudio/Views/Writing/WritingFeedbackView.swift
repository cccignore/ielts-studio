import SwiftUI

/// 交卷后每篇作文下面的批改卡片：四项估分 + 讲评 + 逐句修改 + 改写
struct WritingFeedbackCard: View {
    let grader: WritingGrader
    let essay: WritingTest.Essay
    let tint: Color
    let onGrade: () -> Void

    private var current: Bool { grader.isCurrent(for: essay.text) }
    private var empty: Bool { essay.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        GlassCard(tint: tint) {
            VStack(alignment: .leading, spacing: 14) {
                header
                if case .failed(let msg) = grader.state {
                    Label(msg, systemImage: "exclamationmark.triangle.fill")
                        .font(.callout).foregroundStyle(.orange)
                }
                if grader.review != nil && !current && !grader.busy {
                    Label("这是修改前那一版作文的批改", systemImage: "clock.arrow.circlepath")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if grader.imageMissing {
                    Label("图表图片没能加载，这次只按文字题目批改", systemImage: "photo.badge.exclamationmark")
                        .font(.caption).foregroundStyle(.orange)
                }
                if let s = grader.scores {
                    WritingScoreRow(scores: s, isTask1: essay.isTask1, tint: tint)
                }
                if !grader.report.isEmpty {
                    // 生成过程中不开文字选择，否则窗口会跟着正在增长的文字滚动
                    if grader.busy {
                        MarkdownBlocks(text: grader.report).lineSpacing(3)
                    } else {
                        MarkdownBlocks(text: grader.report).textSelection(.enabled).lineSpacing(3)
                    }
                } else if grader.busy {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text(grader.state == .loadingImage ? "正在准备图表…" : "考官正在读你的作文…")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                } else if grader.review == nil {
                    Text("按雅思写作四项评分标准估分，逐句指出最影响分数的问题，再给一版 7.5 分左右的改写，方便对照。走你本机 Claude CLI 的额度。")
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
        }
    }

    private var header: some View {
        HStack(spacing: 8) {
            Image(systemName: "sparkles").foregroundStyle(tint)
            Text("Claude 批改").font(.headline)
            if let r = grader.review, !grader.busy {
                Text("\(r.model) · \(r.at.formatted(.dateTime.month().day().hour().minute()))")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if grader.busy {
                Button { grader.stop() } label: { Label("停止", systemImage: "stop.fill") }
                    .buttonStyle(.glass)
            } else if grader.review == nil {
                Button(action: onGrade) { Label("请 Claude 批改", systemImage: "checkmark.seal") }
                    .buttonStyle(.glassProminent)
                    .tint(tint)
                    .disabled(empty)
            } else {
                Button(action: onGrade) {
                    Label(current ? "重新批改" : "按现在这版重新批改", systemImage: "arrow.clockwise")
                }
                .buttonStyle(.glass)
                .disabled(empty)
            }
        }
    }
}

/// 四项分数和总分
struct WritingScoreRow: View {
    let scores: WritingScores
    let isTask1: Bool
    let tint: Color

    var body: some View {
        HStack(spacing: 10) {
            tile(isTask1 ? "TA" : "TR", isTask1 ? "任务完成" : "任务回应", scores.task)
            tile("CC", "连贯与衔接", scores.cc)
            tile("LR", "词汇", scores.lr)
            tile("GRA", "语法", scores.gra)
            VStack(spacing: 2) {
                Text(Band.text(scores.overall))
                    .font(.system(size: 30, weight: .bold, design: .rounded))
                    .foregroundStyle(tint)
                Text("估分").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            }
            .frame(minWidth: 86)
            .padding(.vertical, 10)
            .background(tint.opacity(0.14), in: .rect(cornerRadius: 14))
        }
        .monospacedDigit()
    }

    private func tile(_ abbr: String, _ name: String, _ v: Double) -> some View {
        VStack(spacing: 2) {
            Text(Band.text(v)).font(.system(size: 22, weight: .bold, design: .rounded))
            Text(abbr).font(.caption.weight(.semibold)).foregroundStyle(tint)
            Text(name).font(.caption2).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
        .background(Color.primary.opacity(0.04), in: .rect(cornerRadius: 12))
    }
}
