import SwiftUI

// MARK: - 统一的页面骨架
//
// 所有主窗口页面共用：同一套边距、最大宽度、头部和筛选条，左边缘对齐到同一条线。

enum Metrics {
    static let margin: CGFloat = 28
    static let gap: CGFloat = 16
    static let sectionGap: CGFloat = 26
    static let maxWidth: CGFloat = 1240
    static let corner: CGFloat = 20
}

extension View {
    /// 页面外壳：背景、窗口标题（工具栏里不再重复显示标题，标题只出现在页头）
    func pageChrome(_ title: String, tint: Color) -> some View {
        self
            .background(AmbientBackground(tint: tint))
            .navigationTitle(title)
            .toolbar(removing: .title)
    }

    /// 滚动页面内容的统一边距和最大宽度
    func pageContent() -> some View {
        self
            .padding(.horizontal, Metrics.margin)
            .padding(.top, 18)
            .padding(.bottom, Metrics.margin)
            .frame(maxWidth: Metrics.maxWidth, alignment: .leading)
            .frame(maxWidth: .infinity)
    }
}

/// 页头：小图标 + 标题 + 一行说明，右侧放操作
struct PageHeader<Trailing: View>: View {
    var title: String
    var subtitle: String? = nil
    var symbol: String
    var tint: Color
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(alignment: .center, spacing: 14) {
            Image(systemName: symbol)
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 44, height: 44)
                .background(tint.gradient, in: .rect(cornerRadius: 12))
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.system(size: 28, weight: .bold, design: .rounded))
                if let subtitle {
                    Text(subtitle)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .contentTransition(.numericText())
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 12)
            trailing
        }
    }
}

extension PageHeader where Trailing == EmptyView {
    init(title: String, subtitle: String? = nil, symbol: String, tint: Color) {
        self.init(title: title, subtitle: subtitle, symbol: symbol, tint: tint) { EmptyView() }
    }
}

/// 筛选胶囊：所有页面的筛选都用它，选中时染当前科目的颜色
struct FilterChip: View {
    var title: String
    var count: Int? = nil
    var selected: Bool
    var tint: Color
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Text(title).fontWeight(selected ? .semibold : .regular)
                if let count {
                    Text("\(count)").font(.caption).monospacedDigit()
                        .foregroundStyle(selected ? AnyShapeStyle(tint) : AnyShapeStyle(.secondary))
                }
            }
            .font(.callout)
            .foregroundStyle(selected ? AnyShapeStyle(tint) : AnyShapeStyle(.primary))
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .glassEffect(selected ? .regular.tint(tint.opacity(0.22)).interactive() : .regular.interactive(), in: .capsule)
        .animation(.snappy(duration: 0.2), value: selected)
    }
}

/// 一组单选胶囊
struct ChipPicker<Value: Hashable>: View {
    struct Option: Identifiable {
        var value: Value
        var title: String
        var count: Int? = nil
        var id: Value { value }
    }
    var label: String? = nil
    var options: [Option]
    @Binding var selection: Value
    var tint: Color

    var body: some View {
        HStack(spacing: 8) {
            if let label {
                Text(label).font(.callout.weight(.medium)).foregroundStyle(.secondary).padding(.trailing, 2)
            }
            GlassEffectContainer(spacing: 8) {
                HStack(spacing: 8) {
                    ForEach(options) { o in
                        FilterChip(title: o.title, count: o.count, selected: selection == o.value, tint: tint) {
                            // 只让胶囊自己做动画（FilterChip 内部），列表直接换成新结果，
                            // 不让几百行一起做插入/删除动画
                            selection = o.value
                        }
                    }
                }
            }
        }
    }
}

/// 数字卡片：统计、拼写、同步等页面顶部的一排指标
struct StatTile: View {
    var title: String
    var value: String
    var symbol: String
    var color: Color
    var detail: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(title, systemImage: symbol).font(.callout).foregroundStyle(color)
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(value)
                    .font(.system(size: 26, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .contentTransition(.numericText())
                if let detail { Text(detail).font(.callout).foregroundStyle(.secondary) }
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 14)
        .frame(maxWidth: .infinity, minHeight: 78, alignment: .leading)
        .glassEffect(.regular.tint(color.opacity(0.1)), in: .rect(cornerRadius: Metrics.corner))
    }
}

/// 一块玻璃面板里放多行，行之间有细分隔线
struct ListPanel<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        VStack(spacing: 0) { content }
            .padding(.vertical, 6)
            .glassEffect(.regular, in: .rect(cornerRadius: Metrics.corner))
    }
}

/// 区块标题：标题、说明、右侧操作
struct SectionHeader<Trailing: View>: View {
    var title: String
    var subtitle: String? = nil
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(title).font(.title3.weight(.semibold))
            if let subtitle { Text(subtitle).font(.callout).foregroundStyle(.secondary) }
            Spacer()
            trailing
        }
    }
}

extension SectionHeader where Trailing == EmptyView {
    init(title: String, subtitle: String? = nil) {
        self.init(title: title, subtitle: subtitle) { EmptyView() }
    }
}

// MARK: - 题目行（题库、今日、热榜共用）

struct UnitRow: View {
    let unit: UnitSummary
    let progress: UnitProgress?
    let tint: Color
    var rank: Int? = nil
    var trailingNote: String? = nil
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                if let rank {
                    Text("\(rank)")
                        .font(.system(.callout, design: .rounded).weight(.heavy))
                        .foregroundStyle(rank <= 3 ? AnyShapeStyle(tint.gradient) : AnyShapeStyle(.tertiary))
                        .frame(width: 22)
                }
                PartBadge(part: unit.partNo ?? unit.taskType.map { $0.hasPrefix("task1") ? "Task 1" : "Task 2" }, tint: tint)
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 6) {
                        Text(unit.title).lineLimit(1)
                        if unit.isNew { Image(systemName: "sparkles").font(.caption2).foregroundStyle(.orange).help("最近 30 天入库") }
                        if unit.isMemoryLink { Image(systemName: "link").font(.caption2).foregroundStyle(.teal).help("回忆梗概，只能在浏览器查看") }
                    }
                    if let zh = unit.titleZh, !zh.isEmpty {
                        Text(zh).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                Spacer(minLength: 8)
                if let trailingNote { Text(trailingNote).font(.caption).foregroundStyle(.secondary) }
                if let h = unit.heat, h > 0 {
                    Label("\(h)", systemImage: "flame.fill")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.orange)
                        .frame(width: 56, alignment: .trailing)
                        .help("近 7 天做过这篇的人数")
                }
                score.frame(width: 64, alignment: .trailing)
                Image(systemName: unit.hasAnswers ? "key.fill" : "key")
                    .font(.caption)
                    .foregroundStyle(unit.hasAnswers ? Color.correct : Color.secondary.opacity(0.5))
                    .frame(width: 16)
                    .help(unit.hasAnswers ? "答案已同步" : "答案尚未同步，交卷时自动获取")
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .background(hovering ? tint.opacity(0.08) : .clear, in: .rect(cornerRadius: 12))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .disabled(unit.isMemoryLink ? unit.safeEntryURL == nil : !unit.hasContent)
        .opacity(unit.hasContent || unit.isMemoryLink ? 1 : 0.5)
    }

    @ViewBuilder private var score: some View {
        if let p = progress {
            HStack(spacing: 4) {
                Text("\(Int(p.last * 100))%")
                    .font(.callout.weight(.semibold).monospacedDigit())
                    .foregroundStyle(p.last >= 0.7 ? Color.correct : Color.wrong)
                if p.attempts > 1 { Text("×\(p.attempts)").font(.caption2).foregroundStyle(.secondary) }
            }
            .help("最近一次正确率，做过 \(p.attempts) 次")
        } else {
            Text("未做").font(.caption).foregroundStyle(.tertiary)
        }
    }
}

struct PartBadge: View {
    var part: String?
    var tint: Color

    var body: some View {
        Text(short)
            .font(.caption.weight(.bold).monospacedDigit())
            .foregroundStyle(tint)
            .frame(width: 30, height: 22)
            .background(tint.opacity(0.13), in: .rect(cornerRadius: 6))
    }

    private var short: String {
        guard let p = part, !p.isEmpty else { return "–" }
        if p.hasPrefix("Part ") { return "P" + p.dropFirst(5) }
        if p.hasPrefix("Task ") { return "T" + p.dropFirst(5) }
        return String(p.prefix(3))
    }
}

/// 行与行之间的分隔线（左侧缩进对齐文字）
struct RowDivider: View {
    var inset: CGFloat = 56
    var body: some View { Divider().padding(.leading, inset).padding(.trailing, 14).opacity(0.6) }
}
