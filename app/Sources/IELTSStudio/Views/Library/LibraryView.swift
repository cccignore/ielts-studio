import SwiftUI
import AppKit

struct LibraryView: View {
    let channel: Channel
    @Environment(AppModel.self) private var app
    @Environment(\.openWindow) private var openWindow

    @State private var albums: [AlbumInfo] = []
    @State private var albumId: String = "all"
    @State private var units: [UnitSummary] = []
    @State private var part: String = "全部"
    @State private var filter: Filter = .all
    @State private var sort: Sort = .album
    @State private var query = ""

    enum Filter: String, CaseIterable, Identifiable {
        case all = "全部", todo = "未做", done = "做过", weak = "正确率低于 70%", ready = "已有答案"
        var id: String { rawValue }
        var short: String {
            switch self {
            case .all: return "全部状态"
            case .weak: return "低于 70%"
            default: return rawValue
            }
        }
    }
    enum Sort: String, CaseIterable, Identifiable { case album = "专辑顺序", heat = "近 7 天热度", newest = "最新入库"; var id: String { rawValue } }

    private var tint: Color { .channel(channel.rawValue) }

    private var parts: [String] {
        let ps = Set(units.compactMap(\.partNo))
        return ["全部"] + ps.sorted()
    }

    private var visible: [UnitSummary] {
        var list = units
        if part != "全部" { list = list.filter { $0.partNo == part } }
        let p = app.progress
        switch filter {
        case .all: break
        case .todo: list = list.filter { p[$0.id] == nil }
        case .done: list = list.filter { p[$0.id] != nil }
        case .weak: list = list.filter { (p[$0.id]?.last ?? 1) < 0.7 }
        case .ready: list = list.filter(\.hasAnswers)
        }
        if !query.isEmpty {
            let q = query.lowercased()
            list = list.filter { $0.title.lowercased().contains(q) || ($0.titleZh ?? "").contains(q) }
        }
        switch sort {
        case .album: break
        case .heat: list.sort { ($0.heat ?? 0) > ($1.heat ?? 0) }
        case .newest: list.sort { $0.id > $1.id }
        }
        // 回忆梗概只能外链查看，排在可做的题后面（稳定排序，保持原有先后）
        if albumId == "all" {
            list = list.filter { !$0.isMemoryLink } + list.filter(\.isMemoryLink)
        }
        return list
    }

    @AppStorage("libraryLayout") private var layout = "list"

    var body: some View {
        // 筛选结果每次刷新只算一次，筛选栏和列表共用
        let list = visible
        return ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                header
                filters(count: list.count)
                content(list)
            }
            .pageContent()
        }
        .scrollEdgeEffectStyle(.soft, for: .top)
        .pageChrome(channel.title, tint: tint)
        .searchable(text: $query, placement: .toolbar, prompt: "搜索题目（中英文）")
        .onChange(of: app.bankRevision, initial: true) { load() }
        .onChange(of: albumId) { _, _ in loadUnits() }
    }

    // MARK: 头部

    private var header: some View {
        let done = units.filter { app.progress[$0.id] != nil }
        let avg = done.isEmpty ? 0 : done.map { app.progress[$0.id]?.last ?? 0 }.reduce(0, +) / Double(done.count)
        let sub = "\(units.count) 篇 · 已做 \(done.count) 篇" + (done.isEmpty ? "" : " · 平均正确率 \(Int(avg * 100))%")
        return PageHeader(title: channel.title, subtitle: sub, symbol: channel.symbol, tint: tint) {
            HStack(spacing: 10) {
                Picker("视图", selection: $layout) {
                    Image(systemName: "list.bullet").tag("list")
                    Image(systemName: "square.grid.2x2").tag("grid")
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 84)
                .help("列表 / 卡片")
                Button { startRandom() } label: { Label("随机一篇", systemImage: "shuffle") }
                    .buttonStyle(.glass)
                    .help("从当前列表里随机挑一篇没做过的")
            }
            .controlSize(.large)
        }
    }

    // MARK: 筛选：专辑一行，Part / 状态 / 排序一行，左边缘对齐

    private func filters(count: Int) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            ScrollView(.horizontal, showsIndicators: false) {
                ChipPicker(options: [.init(value: "all", title: "全部专辑")] +
                           albums.map { .init(value: $0.id, title: $0.title, count: $0.unitCount) },
                           selection: $albumId, tint: tint)
                    .padding(.vertical, 2)
            }
            .scrollClipDisabled()
            HStack(spacing: 16) {
                ChipPicker(options: parts.map { .init(value: $0, title: $0 == "全部" ? "全部 Part" : $0) }, selection: $part, tint: tint)
                Divider().frame(height: 22)
                ChipPicker(options: Filter.allCases.map { .init(value: $0, title: $0.short) }, selection: $filter, tint: tint)
                Spacer(minLength: 8)
                Menu {
                    Picker("排序", selection: $sort) { ForEach(Sort.allCases) { Text($0.rawValue).tag($0) } }
                        .pickerStyle(.inline)
                } label: {
                    Label(sort.rawValue, systemImage: "arrow.up.arrow.down").font(.callout)
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                Text("\(count) 篇").font(.callout).foregroundStyle(.secondary).monospacedDigit()
                    .contentTransition(.numericText())
                    .animation(.snappy(duration: 0.25), value: count)
            }
        }
    }

    // MARK: 列表 / 卡片

    @ViewBuilder private func content(_ visible: [UnitSummary]) -> some View {
        if units.isEmpty {
            EmptyState(symbol: "tray", title: "题库还是空的", message: "后台正在同步，几分钟后这里就会出现题目。也可以到「题库同步」里手动同步。")
                .frame(height: 320)
        } else if visible.isEmpty {
            EmptyState(symbol: "line.3.horizontal.decrease.circle", title: "没有符合条件的题", message: "换一个筛选条件试试。")
                .frame(height: 260)
        } else if layout == "grid" {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 260, maximum: 360), spacing: Metrics.gap)], spacing: Metrics.gap) {
                ForEach(visible) { u in
                    UnitCard(unit: u, progress: app.progress[u.id], tint: tint) { open(u) }
                }
            }
        } else {
            LazyVStack(spacing: 0) {
                ForEach(Array(visible.enumerated()), id: \.element.id) { i, u in
                    if i > 0 { RowDivider() }
                    UnitRow(unit: u, progress: app.progress[u.id], tint: tint) { open(u) }
                }
            }
            .padding(.vertical, 6)
            .glassEffect(.regular, in: .rect(cornerRadius: Metrics.corner))
        }
    }

    private func open(_ u: UnitSummary) {
        if u.isMemoryLink {
            if let url = u.safeEntryURL { NSWorkspace.shared.open(url) }
        } else {
            openWindow(id: "exam", value: u.id)
        }
    }

    // MARK: 数据

    private func load() {
        albums = app.bank.albums().filter { $0.kind == "album" && $0.channel == channel.rawValue }
        loadUnits()
    }

    private func loadUnits() {
        units = albumId == "all" ? app.bank.units(channel: channel.rawValue) : app.bank.units(inAlbum: albumId)
        if !parts.contains(part) { part = "全部" }
    }

    private func startRandom() {
        let doable = visible.filter(\.hasContent)
        let pool = doable.filter { app.progress[$0.id] == nil }
        if let u = (pool.isEmpty ? doable : pool).randomElement() { openWindow(id: "exam", value: u.id) }
    }
}

struct UnitCard: View {
    let unit: UnitSummary
    let progress: UnitProgress?
    let tint: Color
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 6) {
                    if let p = unit.partNo { Pill(text: p, color: tint) }
                    if unit.isMemoryLink { Pill(text: "回忆梗概", symbol: "link", color: .teal) }
                    if unit.isNew { Pill(text: "新题", symbol: "sparkles", color: .orange) }
                    Spacer()
                    if let h = unit.heat, h > 0 {
                        Label("\(h)", systemImage: "flame.fill")
                            .font(.caption)
                            .foregroundStyle(.orange.gradient)
                            .help("近 7 天做过这篇的人数")
                    }
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text(unit.title)
                        .font(.headline)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                    if let zh = unit.titleZh, !zh.isEmpty {
                        Text(zh).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
                if unit.isMemoryLink {
                    HStack {
                        Text(unit.entryLabel ?? "只有答案句 / 答案词")
                            .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        Spacer()
                        Image(systemName: "arrow.up.right.square")
                            .font(.caption).foregroundStyle(.secondary)
                            .help(unit.safeEntryURL == nil ? "链接缺失" : "在浏览器中打开")
                    }
                } else {
                HStack {
                    if let p = progress {
                        ZStack {
                            ProgressRing(value: p.last, color: p.last >= 0.7 ? .correct : .wrong, lineWidth: 3.5)
                            Text("\(Int(p.last * 100))").font(.system(size: 10, weight: .bold, design: .rounded))
                        }
                        .frame(width: 28, height: 28)
                        Text("做过 \(p.attempts) 次").font(.caption).foregroundStyle(.secondary)
                    } else {
                        Image(systemName: "circle.dashed").foregroundStyle(.tertiary)
                        Text("未做").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Image(systemName: unit.hasAnswers ? "key.fill" : (unit.hasContent ? "key" : "icloud.and.arrow.down"))
                        .font(.caption)
                        .foregroundStyle(unit.hasAnswers ? Color.correct : Color.secondary)
                        .help(unit.hasAnswers ? "答案已同步" : (unit.hasContent ? "答案尚未同步，交卷时可以立即获取" : "题目内容尚未同步"))
                }
                }
            }
            .padding(16)
            .frame(height: 124)
            .contentShape(.rect(cornerRadius: 20))
        }
        .buttonStyle(.plain)
        .glassEffect(hovering ? .regular.tint(tint.opacity(0.12)).interactive() : .regular.interactive(), in: .rect(cornerRadius: 20))
        .scaleEffect(hovering ? 1.015 : 1)
        .animation(.spring(duration: 0.25), value: hovering)
        .onHover { hovering = $0 }
        .disabled(unit.isMemoryLink ? unit.safeEntryURL == nil : !unit.hasContent)
        .opacity(unit.hasContent || unit.isMemoryLink ? 1 : 0.55)
    }
}
