// SideGroupCards.swift — the open-field side view by experimental group, on the Results tab of a
// side-view task (Mac, 1.5): time course of the time bins, behavior composition, every measure
// with effect sizes against a reference group, transition matrices, floor maps per group (with the
// heatmap styles and a shared colour range) and the ethogram of every animal.
//
// The animal is the experimental unit (trials averaged first); included videos only. While the
// study is blinded every animal is one group ("All animals"). The numbers come from
// Core/SideGroupAnalysis.swift; the same tables are written by the study export.

import SwiftUI
import Charts

/// What the side-view results were loaded for.
private struct SideGroupLoadKey: Hashable {
    var ids: [UUID]
    var stamp: Date
}

struct SideGroupSection: View {
    let experiment: Experiment

    @Environment(AppModel.self) private var app
    @State private var results: [UUID: AnalysisResult] = [:]
    @State private var loading = false
    @State private var grouping: Grouping = .cells
    @State private var timepoint: String?
    @State private var reference: String?

    var body: some View {
        let e = experiment
        let list = app.store.analyses(in: e, assay: .openFieldSide)
        let key = SideGroupLoadKey(ids: list.map(\.id), stamp: list.map(\.updatedAt).max() ?? .distantPast)
        let all = makeInputs(e, list)
        let tp = effectiveTimepoint(e)
        let inputs = tp.map { t in all.filter { $0.timepoint == t } } ?? all
        let groups = SideGroupAnalysis.groups(inputs, order: order(e))
        let ref = groups.contains(reference ?? "") ? reference! : groups.first
        let timepoints = StudyText.unique(e.timepoints).filter { t in all.contains { $0.timepoint == t } }
        let factors = factorOptions(e, all)
        VStack(alignment: .leading, spacing: 16) {
            Card {
                CardHeader(title: L("Side view by group", "侧视旷场分组分析"), symbol: "",
                           subtitle: L("Time bins, behavior composition, effect sizes, transitions, floor maps and ethograms per group. The animal is the experimental unit (its trials are averaged first); included videos only.",
                                       "按组查看时间分段、行为构成、效应量、转换、空间分布和行为谱。以动物为实验单位（同一动物的多次试验先取平均）；仅含已纳入的视频。")) {
                    EmptyView()
                }
                controls(e, groups: groups, reference: ref)
                if e.blinded {
                    Banner(text: L("Blinded: all animals are shown as one group until the study is unblinded.",
                                   "盲法中：揭盲前所有动物显示为一组。"), level: .info)
                }
                if loading && results.isEmpty {
                    ProgressView(L("Loading results…", "正在加载结果…")).controlSize(.small).frame(maxWidth: .infinity, minHeight: 60)
                } else if inputs.isEmpty {
                    Text(L("No included side-view analyses yet.", "尚无已纳入的侧视分析。"))
                        .font(.callout).foregroundStyle(.secondary)
                } else {
                    Text(String(format: L("%d animals in %d group(s), %d analyses.", "%d 只动物，%d 组，%d 个分析。"),
                                Set(inputs.map(\.unit)).count, groups.count, inputs.count))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            if !inputs.isEmpty {
                SideGroupStatsCard(inputs: inputs, groups: groups, reference: ref)
                if timepoints.count > 1 {
                    SideGroupChangeCard(inputs: all, groups: SideGroupAnalysis.groups(all, order: order(e)), timepoints: timepoints, reference: ref)
                }
                if !e.blinded && factors.count >= 2 {
                    SideGroupTwoWayCard(inputs: inputs, factors: factors)
                }
                SideGroupTimeCourseCard(inputs: inputs, groups: groups)
                SideGroupCompositionCard(inputs: inputs, groups: groups)
                SideGroupTransitionsCard(inputs: inputs, groups: groups, reference: ref)
                SideGroupMapsCard(inputs: inputs, groups: groups, reference: ref)
                SideGroupEthogramCard(inputs: inputs, groups: groups)
            }
        }
        .task(id: key) { await load(key) }
    }

    // MARK: Inputs

    private func effectiveGrouping(_ e: Experiment) -> Grouping {
        if e.blinded { return .cells }
        switch grouping {
        case .factor(let id): return e.activeFactors.contains { $0.id == id } ? grouping : .cells
        case .cellsBySex: return e.cells.isEmpty ? .sex : grouping
        case .cells, .sex: return grouping
        }
    }

    private func effectiveTimepoint(_ e: Experiment) -> String? {
        let tps = StudyText.unique(e.timepoints)
        guard tps.count > 1 else { return nil }
        if let t = timepoint, tps.contains(t) { return t }
        return tps.first
    }

    /// Every included side-view analysis (all timepoints), with its group and the animal's levels.
    private func makeInputs(_ e: Experiment, _ list: [Session]) -> [SideGroupInput] {
        let store = app.store
        let g = effectiveGrouping(e)
        var out: [SideGroupInput] = []
        for s in list {
            guard let r = store.recording(for: s), r.decision == .included, let res = results[s.id], let d = res.side else { continue }
            let a = e.animal(r.animalID)
            let group = e.blinded ? L("All animals", "全部动物") : store.groupName(s, in: e, by: g)
            var input = SideGroupInput(unit: r.animalID?.uuidString ?? r.id.uuidString, animal: a.map { e.displayCode($0) } ?? r.subject,
                                       group: group, timepoint: r.timepoint, detail: d, metrics: res.metrics)
            if let a, !e.blinded {
                for f in e.activeFactors { input.levels["factor:" + f.id.uuidString] = a.level(f) ?? "" }
                input.levels["sex"] = a.sex == .unknown ? "" : a.sex.label
            }
            if let b = res.behavior {
                let w0 = b.window.start, w1 = b.window.end
                for tr in b.tracks {
                    guard let l = SideLabel(key: tr.key) else { continue }
                    for iv in tr.intervals where iv.end > w0 && iv.start < w1 {
                        input.runs.append((max(iv.start, w0) - w0, min(iv.end, w1) - w0, l.rawValue))
                    }
                }
            }
            out.append(input)
        }
        return out
    }

    /// Factors for the two-factor ANOVA: design factors and sex with at least two levels among the animals.
    private func factorOptions(_ e: Experiment, _ inputs: [SideGroupInput]) -> [(key: String, name: String)] {
        var out: [(key: String, name: String)] = []
        func levels(_ k: String) -> Int { Set(inputs.compactMap { $0.levels[k] }.filter { !$0.isEmpty }).count }
        for f in e.activeFactors where levels("factor:" + f.id.uuidString) >= 2 { out.append(("factor:" + f.id.uuidString, f.name)) }
        if levels("sex") >= 2 { out.append(("sex", L("Sex", "性别"))) }
        return out
    }

    /// Design order of the groups (cells, then factor levels and sexes as they appear).
    private func order(_ e: Experiment) -> [String] {
        switch effectiveGrouping(e) {
        case .cells: return e.cells.map { $0.joined(separator: " · ") }
        case .factor(let id): return e.factors.first { $0.id == id }?.levels ?? []
        case .sex, .cellsBySex: return []
        }
    }

    private func load(_ key: SideGroupLoadKey) async {
        guard !key.ids.isEmpty else { results = [:]; loading = false; return }
        loading = true
        let loaded = await app.store.loadResults(key.ids)
        guard !Task.isCancelled else { return }
        results = loaded
        loading = false
    }

    // MARK: Controls

    private func controls(_ e: Experiment, groups: [String], reference ref: String?) -> some View {
        let tps = StudyText.unique(e.timepoints)
        return FlowLayout(spacing: 16, lineSpacing: 8) {
            if !e.blinded {
                Picker(L("Group by", "分组方式"), selection: Binding(get: { effectiveGrouping(e) }, set: { grouping = $0 })) {
                    Text(L("Groups", "组别")).tag(Grouping.cells)
                    ForEach(e.activeFactors) { f in Text(f.name).tag(Grouping.factor(f.id)) }
                    Text(L("Sex", "性别")).tag(Grouping.sex)
                    if !e.cells.isEmpty { Text(L("Groups × sex", "组别 × 性别")).tag(Grouping.cellsBySex) }
                }
                .fixedSize()
            }
            if tps.count > 1 {
                Picker(L("Timepoint", "时间点"), selection: Binding(get: { effectiveTimepoint(e) ?? "" }, set: { timepoint = $0 })) {
                    ForEach(tps, id: \.self) { Text($0).tag($0) }
                }
                .fixedSize()
                .help(L("Group statistics use one timepoint (between-group design); “Change between timepoints” pairs the animals across two timepoints.",
                        "组间统计针对单一时间点（组间设计）；“时间点之间的变化”在两个时间点之间对同一动物做配对分析。"))
            }
            if groups.count > 1 {
                Picker(L("Reference", "参照组"), selection: Binding(get: { ref ?? "" }, set: { reference = $0 })) {
                    ForEach(groups, id: \.self) { Text($0).tag($0) }
                }
                .fixedSize()
                .help(L("Comparisons with the reference, effect sizes and difference maps are against this group.", "与参照组的比较、效应量和差异图均相对于该组。"))
            }
        }
        .controlSize(.small)
    }
}

// MARK: - Shared helpers

private func groupColor(_ groups: [String], _ g: String) -> Color { GroupPalette.color(groups.firstIndex(of: g) ?? 0) }

private func fmt(_ v: Double?, _ d: Int = 2) -> String { Fmt.num(v, d) }

private func pText(_ p: Double?) -> String {
    guard let p, p.isFinite else { return "—" }
    return p < 0.001 ? "< 0.001" : String(format: "%.3f", p)
}

// MARK: - Time course of the bins

private struct SideGroupTimeCourseCard: View {
    let inputs: [SideGroupInput]
    let groups: [String]
    @Environment(AppModel.self) private var app
    @State private var measure = SideGroupAnalysis.BinMeasure.rear_s
    @State private var showAnimals = false

    var body: some View {
        let tc = SideGroupAnalysis.timeCourse(inputs, groups: groups, measure: measure)
        Card {
            CardHeader(title: L("Time course", "时间进程"), symbol: "",
                       subtitle: L("Mean ± SEM per time bin of the analysis window (habituation within the session).",
                                   "分析窗口内每个时间段的均值 ± 标准误（会话内的适应过程）。")) {
                Button(L("Copy Table", "拷贝表格")) { copy(tc.series) }.controlSize(.small)
            }
            FlowLayout(spacing: 14, lineSpacing: 8) {
                Picker(L("Measure", "指标"), selection: $measure) {
                    ForEach(SideGroupAnalysis.BinMeasure.allCases) { m in Text(m.label.text + " (\(m.unit))").tag(m) }
                }
                .fixedSize()
                Toggle(L("Individual animals", "单只动物"), isOn: $showAnimals).toggleStyle(.checkbox)
            }
            .controlSize(.small)
            if tc.mixedBins {
                Banner(text: L("The analyses use different bin widths; bins are aligned by their order. Use the same parameters for every video of the task.",
                               "各分析的时间段宽度不同，按顺序对齐。请对本任务的所有视频使用相同参数。"), level: .warning)
            }
            SideGroupLineChart(series: tc.series, groups: groups, showAnimals: showAnimals, unit: measure.unit)
                .frame(height: 260)
            habituation(tc.series)
        }
    }

    private func habituation(_ series: [SideGroupAnalysis.BinSeries]) -> some View {
        Grid(alignment: .trailing, horizontalSpacing: 16, verticalSpacing: 4) {
            GridRow {
                Text(L("Group", "组别")).gridColumnAlignment(.leading)
                Text(L("Bins", "分段"))
                Text(L("Last ÷ (first + last)", "末段 ÷（首段 + 末段）"))
                Text("n")
            }
            .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            ForEach(series, id: \.group) { s in
                let h = SideGroupAnalysis.summary(s.habituation)
                GridRow {
                    Text(s.group).lineLimit(1)
                    Text("\(s.bins.count)")
                    Text(h.map { fmt($0.mean, 3) + " ± " + fmt($0.sem, 3) } ?? "—")
                    Text("\(h?.n ?? 0)")
                }
                .font(.callout.monospacedDigit())
            }
        }
        .help(L("Habituation ratio of each animal: value in the last bin ÷ (first + last); 0.5 = no change, < 0.5 = decrease (Bolivar 2009).",
                "每只动物的适应比：末段值 ÷（首段 + 末段）；0.5 = 无变化，< 0.5 = 下降（Bolivar 2009）。"))
    }

    private func copy(_ series: [SideGroupAnalysis.BinSeries]) {
        var t = "group\tbin\tstart_s\tn\tmean\tsd\tsem\n"
        for s in series {
            for (k, b) in s.bins.enumerated() {
                t += [s.group, "\(k + 1)", fmt(b.start, 3), "\(b.summary?.n ?? 0)", fmt(b.summary?.mean, 4), fmt(b.summary?.sd, 4), fmt(b.summary?.sem, 4)].joined(separator: "\t") + "\n"
            }
        }
        StudyClipboard.copy(t)
        app.toast = L("Table copied", "已拷贝表格")
    }
}

private struct SideGroupLinePoint: Identifiable {
    let id: String
    let group: String
    let x: Double
    let mean: Double
    let lo: Double
    let hi: Double
}

private struct SideGroupAnimalPoint: Identifiable {
    let id: String
    let group: String
    let animal: String
    let x: Double
    let y: Double
}

private struct SideGroupLineChart: View {
    let series: [SideGroupAnalysis.BinSeries]
    let groups: [String]
    let showAnimals: Bool
    let unit: String

    var body: some View {
        var points: [SideGroupLinePoint] = []
        var animals: [SideGroupAnimalPoint] = []
        for s in series {
            for (k, b) in s.bins.enumerated() {
                guard let m = b.summary else { continue }
                let x = b.start / 60
                let se = m.sem ?? 0
                points.append(SideGroupLinePoint(id: s.group + "|\(k)", group: s.group, x: x, mean: m.mean, lo: m.mean - se, hi: m.mean + se))
                if showAnimals {
                    for (ai, a) in s.animals.enumerated() where k < a.values.count {
                        if let v = a.values[k] { animals.append(SideGroupAnimalPoint(id: s.group + "|\(ai)|\(k)", group: s.group, animal: s.group + "|" + a.animal, x: x, y: v)) }
                    }
                }
            }
        }
        return Chart {
            ForEach(animals) { p in
                LineMark(x: .value("min", p.x), y: .value(unit, p.y), series: .value("animal", p.animal))
                    .foregroundStyle(groupColor(groups, p.group).opacity(0.25))
                    .lineStyle(StrokeStyle(lineWidth: 0.8))
            }
            ForEach(points) { p in
                AreaMark(x: .value("min", p.x), yStart: .value("lo", p.lo), yEnd: .value("hi", p.hi), series: .value("band", p.group))
                    .foregroundStyle(groupColor(groups, p.group).opacity(0.18))
            }
            ForEach(points) { p in
                LineMark(x: .value("min", p.x), y: .value(unit, p.mean), series: .value("group", p.group))
                    .foregroundStyle(groupColor(groups, p.group))
                    .lineStyle(StrokeStyle(lineWidth: 2))
                PointMark(x: .value("min", p.x), y: .value(unit, p.mean))
                    .foregroundStyle(groupColor(groups, p.group))
                    .symbolSize(22)
            }
        }
        .chartXAxisLabel(L("Time in the window (min, bin start)", "窗口内时间（分钟，分段起点）"))
        .chartYAxisLabel(unit)
        .chartLegend(.hidden)
        .overlay(alignment: .topTrailing) { SideGroupLegend(groups: groups) }
    }
}

private struct SideGroupLegend: View {
    let groups: [String]
    var body: some View {
        FlowLayout(spacing: 10, lineSpacing: 4) {
            ForEach(groups, id: \.self) { g in
                HStack(spacing: 4) {
                    Circle().fill(groupColor(groups, g)).frame(width: 8, height: 8)
                    Text(g).font(.caption).lineLimit(1)
                }
            }
        }
        .padding(6)
        .background(Palette.card.opacity(0.85), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
    }
}

// MARK: - Composition

private struct SideGroupCompositionPoint: Identifiable {
    let id: String
    let group: String
    let behavior: String
    let order: Int
    let value: Double
}

private struct SideGroupCompositionCard: View {
    let inputs: [SideGroupInput]
    let groups: [String]

    var body: some View {
        let comp = SideGroupAnalysis.composition(inputs, groups: groups)
        let labels = SideGroupAnalysis.compositionLabels
        var points: [SideGroupCompositionPoint] = []
        for g in comp {
            for (i, (l, s)) in g.shares.enumerated() {
                if let m = s?.mean { points.append(SideGroupCompositionPoint(id: g.group + "|\(i)", group: g.group, behavior: l.label.text, order: i, value: m)) }
            }
        }
        return Card {
            CardHeader(L("Behavior composition", "行为构成"),
                       subtitle: L("Mean % of the scored time per behavior (sniffing is the rules' remaining class; immobility is exploratory).",
                                   "各行为占评分时间的平均百分比（嗅探为规则的剩余类；不动为探索性）。"))
            Chart(points) { p in
                BarMark(x: .value("%", p.value), y: .value(L("Group", "组别"), p.group))
                    .foregroundStyle(by: .value(L("Behavior", "行为"), p.behavior))
            }
            .chartForegroundStyleScale(domain: labels.map { $0.label.text }, range: labels.map { Palette.event($0.color) })
            .chartXAxisLabel(L("% of scored time", "占评分时间 %"))
            .frame(height: CGFloat(max(1, groups.count)) * 34 + 70)
            Grid(alignment: .trailing, horizontalSpacing: 14, verticalSpacing: 4) {
                GridRow {
                    Text(L("Group", "组别")).gridColumnAlignment(.leading)
                    ForEach(labels, id: \.self) { l in Text(l.label.text).lineLimit(1) }
                }
                .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                ForEach(comp, id: \.group) { g in
                    GridRow {
                        Text(g.group).lineLimit(1)
                        ForEach(Array(g.shares.enumerated()), id: \.offset) { item in
                            Text(item.element.1.map { fmt($0.mean, 1) + " ± " + fmt($0.sem, 1) } ?? "—")
                        }
                    }
                    .font(.caption.monospacedDigit())
                }
            }
            .textSelection(.enabled)
        }
    }
}

// MARK: - Transitions

private struct SideGroupTransitionsCard: View {
    let inputs: [SideGroupInput]
    let groups: [String]
    let reference: String?
    @State private var selection: String?
    @State private var difference = false

    var body: some View {
        let mats = SideGroupAnalysis.transitions(inputs, groups: groups)
        let g = selection.flatMap { s in groups.contains(s) ? s : nil } ?? groups.first ?? ""
        let m = mats.first { $0.group == g }
        let r = mats.first { $0.group == reference }
        let states = SideLabel.scored.map(\.rawValue).filter { i in mats.contains { $0.n[i] > 0 } }
        Card {
            CardHeader(L("Transitions by group", "各组行为转换"),
                       subtitle: L("Mean over animals of the probability that each behavior (row) is followed by another (column); unscored frames left out. Difference = group − reference.",
                                   "各动物中每种行为（行）之后转为另一行为（列）的概率的平均值；未评分帧不计入。差异 = 本组 − 参照组。"))
            FlowLayout(spacing: 14, lineSpacing: 8) {
                Picker(L("Group", "组别"), selection: Binding(get: { g }, set: { selection = $0 })) {
                    ForEach(groups, id: \.self) { Text($0).tag($0) }
                }
                .fixedSize()
                if groups.count > 1 && g != reference {
                    Toggle(L("Difference from reference", "与参照组的差异"), isOn: $difference).toggleStyle(.checkbox)
                }
            }
            .controlSize(.small)
            if states.count < 2 || m == nil {
                Text(L("Fewer than two behaviors occurred.", "出现的行为少于两种。")).font(.callout).foregroundStyle(.secondary)
            } else {
                Grid(alignment: .center, horizontalSpacing: 3, verticalSpacing: 3) {
                    GridRow {
                        Text(L("from \\ to", "从 \\ 到")).font(.caption2).foregroundStyle(.secondary)
                        ForEach(states, id: \.self) { j in
                            Text(SideLabel(rawValue: j)?.label.text ?? "").font(.caption2).lineLimit(2).multilineTextAlignment(.center).frame(width: 66)
                        }
                        Text("n").font(.caption2).foregroundStyle(.secondary)
                    }
                    ForEach(states, id: \.self) { i in
                        GridRow {
                            Text(SideLabel(rawValue: i)?.label.text ?? "").font(.caption2).lineLimit(1).frame(width: 100, alignment: .trailing)
                            ForEach(states, id: \.self) { j in cell(m!, r, i, j) }
                            Text("\(m!.n[i])").font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func cell(_ m: SideGroupAnalysis.TransitionMatrix, _ r: SideGroupAnalysis.TransitionMatrix?, _ i: Int, _ j: Int) -> some View {
        if i == j {
            Rectangle().fill(Color.secondary.opacity(0.08)).frame(width: 66, height: 28)
        } else {
            let p = m.p[i][j]
            let showDiff = difference && r != nil && m.group != r?.group
            let d: Double? = showDiff ? (p ?? 0) - (r?.p[i][j] ?? 0) : nil
            ZStack {
                if let d {
                    let c = HeatColors.diverging(.puor, max(-1, min(1, d / 0.3)))
                    Rectangle().fill(Color(red: c.r, green: c.g, blue: c.b))
                    Text(String(format: "%+.0f", d * 100)).font(.caption.monospacedDigit())
                } else {
                    Rectangle().fill(Palette.assay(.openFieldSide).opacity(0.08 + 0.8 * (p ?? 0)))
                    Text(p.map { String(format: "%.0f%%", $0 * 100) } ?? "·").font(.caption.monospacedDigit())
                        .foregroundStyle((p ?? 0) > 0.55 ? Color.white : Color.primary)
                }
            }
            .frame(width: 66, height: 28)
        }
    }
}

// MARK: - Floor maps per group

private struct SideGroupMapsCard: View {
    let inputs: [SideGroupInput]
    let groups: [String]
    let reference: String?
    @AppStorage(HeatmapStyle.storageKey) private var styleText = ""
    @State private var metric = SideMapLayer.Metric.dwell
    @State private var filter = -1
    @State private var difference = false
    @State private var shared = true
    @State private var showStyle = false

    private var style: Binding<HeatmapStyle> { Binding(get: { HeatmapStyle(stored: styleText) }, set: { styleText = $0.stored }) }

    var body: some View {
        let st = style.wrappedValue
        let percent = st.dwellUnit == .percent
        let maps = SideGroupAnalysis.maps(inputs, groups: groups, filter: filter, cellSize: st.cellSize, percent: percent)
        let extent = SideGroupAnalysis.extent(maps)
        let unit = metric == .speed ? "BL/s" : st.dwellUnit.unit
        let manual = metric == .speed ? st.speedRange : st.dwellRange
        let raw = maps.map { m in SideGroupAnalysis.layer(metric == .speed ? m.speed : m.dwell, extent: extent, style: st, unit: unit, manual: manual) }
        let common: HeatRange? = shared ? HeatRange.sequential(raw.flatMap { l in zip(l.values, l.mask).filter { $0.1 }.map(\.0) }, style: st, manual: manual) : nil
        let layers = raw.map { l in common.map { l.with(range: $0) } ?? l }
        let refMap = maps.first { $0.group == reference }
        Card {
            CardHeader(title: L("Floor maps by group", "各组空间分布"), symbol: "",
                       subtitle: L("Mean over animals of where the trunk was during the analysis window (dwell, or mean speed where visited). Camera coordinates: comparable when every video was filmed with the same set-up. Difference = group − reference.",
                                   "分析窗口内躯干位置的各动物平均（停留时间，或到访处的平均速度）。相机坐标：仅当所有视频使用相同拍摄设置时可比。差异 = 本组 − 参照组。")) {
                Button(L("Style…", "样式…")) { showStyle = true }
                    .controlSize(.small)
            }
            // The style popover hangs from the controls row (the header may lay its button out twice
            // while it decides whether the button fits beside the title).
            FlowLayout(spacing: 14, lineSpacing: 8) {
                Picker("", selection: $metric) {
                    Text(SideMapLayer.Metric.dwell.title).tag(SideMapLayer.Metric.dwell)
                    Text(SideMapLayer.Metric.speed.title).tag(SideMapLayer.Metric.speed)
                }
                .labelsHidden().pickerStyle(.segmented).fixedSize()
                Picker("", selection: $filter) {
                    Text(L("All behaviors", "全部行为")).tag(-1)
                    ForEach(SideLabel.scored, id: \.self) { l in Text(l.label.text).tag(l.rawValue) }
                }
                .labelsHidden().fixedSize()
                Toggle(L("Same colour range for all groups", "各组使用相同颜色范围"), isOn: $shared).toggleStyle(.checkbox)
                if groups.count > 1 && metric == .dwell {
                    Toggle(L("Difference from reference", "与参照组的差异"), isOn: $difference).toggleStyle(.checkbox)
                }
            }
            .controlSize(.small)
            .frame(maxWidth: .infinity, alignment: .leading)
            .popover(isPresented: $showStyle, arrowEdge: .top) {
                SideHeatmapStyleEditor(style: style, metric: metric).frame(width: 380).frame(maxHeight: 560)
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 260), spacing: 12)], alignment: .leading, spacing: 12) {
                ForEach(Array(maps.enumerated()), id: \.offset) { item in
                    let m = item.element
                    let showDiff = difference && metric == .dwell && refMap != nil && m.group != reference
                    let layer = showDiff ? SideGroupAnalysis.layer(m.dwell, minus: refMap!.dwell, extent: extent, style: st, unit: unit, manual: manual) : layers[item.offset]
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Circle().fill(groupColor(groups, m.group)).frame(width: 8, height: 8)
                            Text(m.group + (showDiff ? " − " + (reference ?? "") : "")).font(.callout.weight(.medium)).lineLimit(1)
                            Spacer()
                            Text("n = \(m.n)").font(.caption.monospacedDigit()).foregroundStyle(.secondary).fixedSize()
                        }
                        SideGroupMapImage(layer: layer, style: st)
                            .frame(height: 200)
                        SideColorScale(style: st, layer: layer)
                    }
                }
            }
            Text(L("Dwell % = share of the animal's mapped frames (sums to 100 per animal); a cell an animal never visited counts as 0. Mean speed averages the animals that visited the cell.",
                   "停留 % = 占该动物定位帧的比例（每只动物合计 100）；未到访的格子计为 0。平均速度为到访该格的动物的平均值。"))
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct SideGroupMapImage: View {
    let layer: SideMapLayer
    let style: HeatmapStyle

    var body: some View {
        let image = SideHeatImage.make(layer, style: style)
        Canvas { ctx, size in
            guard let image else { return }
            let w = Double(layer.width), h = Double(layer.height)
            let s = min(Double(size.width) / w, Double(size.height) / h)
            let rect = CGRect(x: (Double(size.width) - w * s) / 2, y: (Double(size.height) - h * s) / 2, width: w * s, height: h * s)
            ctx.draw(Image(decorative: image, scale: 1).interpolation(layer.smoothed ? .high : .none), in: rect)
            let bl = s / layer.cellSize
            ctx.fill(Path(CGRect(x: 10, y: Double(size.height) - 10, width: bl, height: 2)), with: .color(.white))
            ctx.draw(Text("1 BL").font(.caption2).foregroundColor(.white), at: CGPoint(x: 10, y: Double(size.height) - 14), anchor: .bottomLeading)
        }
        .background(Color(red: 0.045, green: 0.11, blue: 0.17), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}

// MARK: - Ethograms

private struct SideGroupEthogramCard: View {
    let inputs: [SideGroupInput]
    let groups: [String]

    var body: some View {
        // One row per analysis, grouped; time axis = the longest window.
        let rows: [(group: String, animal: String, runs: [(Double, Double, Int)])] = groups.flatMap { g in
            inputs.filter { $0.group == g }.map { (g, $0.animal + ($0.timepoint.isEmpty ? "" : " · " + $0.timepoint), $0.runs) }
        }
        let span = max(1, rows.flatMap { $0.runs.map(\.1) }.max() ?? 1)
        Card {
            CardHeader(L("Ethograms", "行为谱"),
                       subtitle: L("Every included analysis, grouped; analysed labels in the analysis window.", "所有已纳入的分析，按组排列；分析窗口内的分析标签。"))
            Canvas { ctx, size in
                let left = 130.0, w = max(1, Double(size.width) - left - 6)
                let rh = 12.0
                for (k, r) in rows.enumerated() {
                    let y = Double(k) * (rh + 3)
                    ctx.draw(Text(r.animal).font(.caption2).foregroundColor(groupColor(groups, r.group)), at: CGPoint(x: left - 6, y: y + rh / 2), anchor: .trailing)
                    for run in r.runs {
                        let x0 = left + run.0 / span * w, x1 = left + run.1 / span * w
                        ctx.fill(Path(CGRect(x: x0, y: y, width: max(0.5, x1 - x0), height: rh)),
                                 with: .color(Palette.event(SideLabel(rawValue: run.2)?.color ?? 0)))
                    }
                }
            }
            .frame(height: CGFloat(rows.count) * 15 + 4)
            HStack(alignment: .top, spacing: 10) {
                FlowLayout(spacing: 10, lineSpacing: 4) {
                    ForEach(SideLabel.scored, id: \.self) { l in
                        HStack(spacing: 4) {
                            Circle().fill(Palette.event(l.color)).frame(width: 7, height: 7)
                            Text(l.label.text).lineLimit(1)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Text(String(format: L("0 – %.0f s", "0 – %.0f 秒"), span)).monospacedDigit().foregroundStyle(.secondary).fixedSize()
            }
            .font(.caption)
        }
    }
}
