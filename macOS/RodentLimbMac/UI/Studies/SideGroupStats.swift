// SideGroupStats.swift — the statistics of the open-field side view by group (Mac, 1.5): the tests
// researchers usually report, on the Results tab of a side-view task.
//
//   • Group statistics: every measure per group (mean ± SEM or median [IQR], n animals), Welch's
//     ANOVA or Kruskal–Wallis for three or more groups, and each group against the reference (or all
//     pairs) with Welch's t or Mann–Whitney, Holm-adjusted within the measure, with effect sizes.
//     Click a measure for its chart (every animal a dot) and the results as sentences to paste.
//   • Change between timepoints: the same animals at two timepoints (e.g. baseline and drug):
//     paired t or Wilcoxon per group, and the groups compared on the changes.
//   • Two factors: two-way ANOVA (Type III) of two design factors, or of a factor and sex.
//
// Parametric or rank-based, and reference or all pairs, are one choice for the section (remembered).
// The numbers come from Core/SideGroupAnalysis.swift and Core/GroupStats.swift.

import SwiftUI
import Charts

private func sgColor(_ groups: [String], _ g: String) -> Color { GroupPalette.color(groups.firstIndex(of: g) ?? 0) }
private func sgFmt(_ v: Double?, _ d: Int = 2) -> String { Fmt.num(v, d) }

/// Mean ± SEM (parametric) or median [Q1–Q3] (rank-based), with n.
private func sgSummary(_ values: [Double], kind: GroupStats.Kind) -> String {
    guard !values.isEmpty else { return "—" }
    if kind == .rank {
        let q = GroupStats.quartiles(values)
        return sgFmt(GroupStats.median(values)) + (q.map { " [" + sgFmt($0.0) + "–" + sgFmt($0.1) + "]" } ?? "") + " (\(values.count))"
    }
    let s = SideGroupAnalysis.summary(values)
    return sgFmt(s?.mean) + " ± " + sgFmt(s?.sem) + " (\(values.count))"
}

/// The comparisons a table shows as columns: (a, b) = "a vs b".
private func sgPairColumns(_ groups: [String], mode: GroupStats.Pairs, reference: String?) -> [(String, String)] {
    switch mode {
    case .reference:
        guard let ref = reference ?? groups.first else { return [] }
        return groups.filter { $0 != ref }.map { ($0, ref) }
    case .all:
        var out: [(String, String)] = []
        for i in groups.indices { for j in groups.indices where j > i { out.append((groups[j], groups[i])) } }
        return out
    }
}

/// Test choice of the section, remembered.
struct SideStatsChoice: View {
    @Binding var kind: String
    @Binding var pairs: String
    let multipleGroups: Bool

    /// A group (not a stack): inside a FlowLayout each picker moves to the next line on its own.
    var body: some View {
        Group {
            Picker(L("Tests", "检验"), selection: $kind) {
                ForEach(GroupStats.Kind.allCases) { Text($0.title).tag($0.rawValue) }
            }
            .fixedSize()
            .help(L("Parametric: Welch's t-test and Welch's ANOVA (unequal variances allowed). Rank-based: Mann–Whitney and Kruskal–Wallis (no normality assumed; better for counts, latencies and small groups).",
                    "参数检验：Welch t 检验与 Welch 方差分析（允许方差不齐）。秩检验：Mann–Whitney 与 Kruskal–Wallis（不假设正态；适合计数、潜伏期和小样本）。"))
            if multipleGroups {
                Picker(L("Compare", "比较"), selection: $pairs) {
                    ForEach(GroupStats.Pairs.allCases) { Text($0.title).tag($0.rawValue) }
                }
                .fixedSize()
                .help(L("Each group against the reference (as Dunnett), or every pair (as Tukey); p-values are Holm-adjusted within each measure.",
                        "各组与参照组比较（类似 Dunnett），或两两比较（类似 Tukey）；每个指标内的 p 值经 Holm 校正。"))
            }
        }
    }
}

// MARK: - Group statistics

struct SideGroupStatsCard: View {
    let inputs: [SideGroupInput]
    let groups: [String]
    let reference: String?
    @Environment(AppModel.self) private var app
    @AppStorage("rl.side.stats.kind") private var kindRaw = GroupStats.Kind.parametric.rawValue
    @AppStorage("rl.side.stats.pairs") private var pairsRaw = GroupStats.Pairs.reference.rawValue
    @State private var keyOnly = true
    @State private var selected: String?

    var body: some View {
        let kind = GroupStats.Kind(rawValue: kindRaw) ?? .parametric
        let mode = GroupStats.Pairs(rawValue: pairsRaw) ?? .reference
        let rows = SideGroupAnalysis.measures(inputs, groups: groups, reference: reference, kind: kind, pairs: mode)
        let shown = keyOnly ? rows.filter { SideGroupAnalysis.keyMeasures.contains($0.key) } : rows
        let current = shown.first { $0.key == selected } ?? shown.first
        Card {
            CardHeader(title: L("Group statistics", "组间统计"), symbol: "",
                       subtitle: L("Every measure by group, the animal as the unit. Click a measure for its chart and the results written out. Holm adjustment is within a measure; with many measures, treat the table as exploratory and name the primary measures in advance.",
                                   "按组列出每个指标，以动物为单位。点击指标可查看图和写好的结果句。Holm 校正在每个指标内进行；比较大量指标时请视为探索性分析，并事先确定主要指标。")) {
                HStack(spacing: 8) {
                    Button(L("Copy Results", "拷贝结果")) { copyResults(rows, kind: kind) }
                        .help(L("Every comparison as a sentence (test, statistic, p, effect size, n)", "每个比较写成一句（检验、统计量、p、效应量、n）"))
                    Button(L("Copy Table", "拷贝表格")) { copyTable(rows, kind: kind) }
                }
                .controlSize(.small)
            }
            FlowLayout(spacing: 14, lineSpacing: 8) {
                SideStatsChoice(kind: $kindRaw, pairs: $pairsRaw, multipleGroups: groups.count > 1)
                Toggle(L("Key measures only", "仅关键指标"), isOn: $keyOnly).toggleStyle(.checkbox)
            }
            .controlSize(.small)
            SideStatsTable(rows: shown, groups: groups, kind: kind, mode: mode, reference: reference,
                           selected: current?.key) { selected = $0 }
            if let current {
                Divider()
                SideStatsDetail(row: current, groups: groups, kind: kind)
            }
        }
    }

    private func copyTable(_ rows: [SideGroupAnalysis.MeasureRow], kind: GroupStats.Kind) {
        var t = "measure\tunit\tgroup\tn\tmean\tsd\tsem\tmedian\tq1\tq3\n"
        for r in rows {
            for g in groups {
                let v = r.values(g), s = SideGroupAnalysis.summary(v), q = GroupStats.quartiles(v)
                t += [r.key, r.unit, g, "\(v.count)", sgFmt(s?.mean, 4), sgFmt(s?.sd, 4), sgFmt(s?.sem, 4), sgFmt(s?.median, 4),
                      sgFmt(q?.0, 4), sgFmt(q?.1, 4)].joined(separator: "\t") + "\n"
            }
        }
        t += "\nmeasure\ttest\tcomparison\tdifference\tci_low\tci_high\teffect\tstatistic\tdf\tp\tp_holm\n"
        for r in rows {
            if let o = r.omnibus {
                t += [r.key, o.name, L("all groups", "所有组"), "", "", "", "", sgFmt(o.statistic, 4),
                      o.df2.map { sgFmt(o.df1, 0) + ", " + sgFmt($0, 2) } ?? sgFmt(o.df1, 0), GroupStats.pText(o.p), ""].joined(separator: "\t") + "\n"
            }
            for c in r.pairs {
                t += [r.key, c.kind == .parametric ? "Welch t" : "Mann–Whitney U", c.a + " vs " + c.b, sgFmt(c.difference, 4),
                      sgFmt(c.ci?.0, 4), sgFmt(c.ci?.1, 4), sgFmt(c.effect, 3), sgFmt(c.statistic, 4), sgFmt(c.df, 2),
                      GroupStats.pText(c.p), GroupStats.pText(c.pAdjusted)].joined(separator: "\t") + "\n"
            }
        }
        StudyClipboard.copy(t)
        app.toast = L("Table copied", "已拷贝表格")
    }

    private func copyResults(_ rows: [SideGroupAnalysis.MeasureRow], kind: GroupStats.Kind) {
        var t = ""
        for r in rows where !r.pairs.isEmpty || r.omnibus != nil {
            t += r.label.en + (r.unit.isEmpty ? "" : " (\(r.unit))") + "\n"
            if let o = r.omnibus { t += "  " + GroupStats.sentence(o) + "\n" }
            for c in r.pairs { t += "  " + GroupStats.sentence(c, unit: r.unit) + "\n" }
        }
        StudyClipboard.copy(t.isEmpty ? L("Fewer than two groups: nothing to compare.", "少于两组：无可比较。") : t)
        app.toast = L("Results copied", "已拷贝结果")
    }
}

/// The table: one row per measure.
private struct SideStatsTable: View {
    let rows: [SideGroupAnalysis.MeasureRow]
    let groups: [String]
    let kind: GroupStats.Kind
    let mode: GroupStats.Pairs
    let reference: String?
    let selected: String?
    let select: (String) -> Void

    var body: some View {
        let columns = sgPairColumns(groups, mode: mode, reference: reference)
        let omnibus = groups.count >= 3
        ScrollView(.horizontal) {
            Grid(alignment: .trailing, horizontalSpacing: 14, verticalSpacing: 4) {
                SideStatsHeader(groups: groups, columns: columns, kind: kind, mode: mode, omnibus: omnibus)
                Divider()
                ForEach(rows, id: \.key) { r in
                    SideStatsRow(row: r, groups: groups, columns: columns, kind: kind, mode: mode, omnibus: omnibus,
                                 selected: r.key == selected) { select(r.key) }
                }
            }
            .padding(.bottom, 4)
        }
    }
}

private struct SideStatsHeader: View {
    let groups: [String]
    let columns: [(String, String)]
    let kind: GroupStats.Kind
    let mode: GroupStats.Pairs
    let omnibus: Bool

    var body: some View {
        GridRow {
            Text(L("Measure", "指标")).gridColumnAlignment(.leading)
            ForEach(groups, id: \.self) { g in Text(g).lineLimit(1).foregroundStyle(sgColor(groups, g)) }
            if omnibus { Text(kind == .parametric ? L("ANOVA p", "方差分析 p") : L("K–W p", "K–W p")) }
            ForEach(Array(columns.enumerated()), id: \.offset) { item in
                if mode == .reference { Text(kind == .parametric ? "g" : "δ") }
                Text(item.element.0 + L(" vs ", " vs ") + item.element.1 + L(" p (Holm)", " p（Holm）")).lineLimit(1)
            }
        }
        .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
    }
}

private struct SideStatsRow: View {
    let row: SideGroupAnalysis.MeasureRow
    let groups: [String]
    let columns: [(String, String)]
    let kind: GroupStats.Kind
    let mode: GroupStats.Pairs
    let omnibus: Bool
    let selected: Bool
    let select: () -> Void

    var body: some View {
        GridRow {
            Button(action: select) {
                Text(row.label.text + (row.unit.isEmpty ? "" : " (\(row.unit))")).lineLimit(1)
                    .fontWeight(selected ? .semibold : .regular)
                    .foregroundStyle(selected ? Color.accentColor : Color.primary)
            }
            .buttonStyle(.plain)
            .gridColumnAlignment(.leading)
            ForEach(groups, id: \.self) { g in Text(sgSummary(row.values(g), kind: kind)) }
            if omnibus { pCell(row.omnibus?.p) }
            ForEach(Array(columns.enumerated()), id: \.offset) { item in
                let c = row.pairs.first { $0.a == item.element.0 && $0.b == item.element.1 }
                if mode == .reference { Text(sgFmt(c?.effect)) }
                pCell(c?.pAdjusted)
            }
        }
        .font(.callout.monospacedDigit())
    }

    private func pCell(_ p: Double?) -> some View {
        Text(GroupStats.pText(p)).fontWeight((p ?? 1) < 0.05 ? .semibold : .regular)
    }
}

/// One measure: chart of the animals and the results as sentences.
private struct SideStatsDetail: View {
    let row: SideGroupAnalysis.MeasureRow
    let groups: [String]
    let kind: GroupStats.Kind
    @Environment(AppModel.self) private var app

    private var stats: [GroupStat] {
        groups.compactMap { g in
            let v = row.values(g)
            guard let s = SideGroupAnalysis.summary(v) else { return nil }
            return GroupStat(name: g, timepoint: "", values: v, mean: s.mean, sd: s.sd)
        }
    }

    private var sentences: [String] {
        var out: [String] = []
        if let o = row.omnibus { out.append(GroupStats.sentence(o)) }
        out += row.pairs.map { GroupStats.sentence($0, unit: row.unit) }
        return out
    }

    var body: some View {
        let title = row.label.text + (row.unit.isEmpty ? "" : " (\(row.unit))")
        // Chart and sentences side by side when each gets a readable width, else one under the other.
        AdaptiveColumns(side: .half, threshold: 720, spacing: 18) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.subheadline.weight(.semibold)).fixedSize(horizontal: false, vertical: true)
                StudyGroupChart(stats: stats, style: .points, tint: Palette.assay(.openFieldSide), yTitle: title)
                    .frame(maxWidth: 460)
                Text(L("Dots: animals. Bar: mean ± SEM.", "点：单只动物。横线：均值 ± 标准误。"))
                    .font(.caption).foregroundStyle(.secondary)
            }
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(L("Results", "结果")).font(.subheadline.weight(.semibold))
                    Spacer()
                    Button(L("Copy", "拷贝")) {
                        StudyClipboard.copy(title + "\n" + sentences.joined(separator: "\n"))
                        app.toast = L("Results copied", "已拷贝结果")
                    }
                    .controlSize(.small)
                    .disabled(sentences.isEmpty)
                }
                if sentences.isEmpty {
                    Text(L("One group only: nothing to compare.", "只有一组：无可比较。")).font(.callout).foregroundStyle(.secondary)
                }
                ForEach(Array(sentences.enumerated()), id: \.offset) { item in
                    Text(item.element).font(.callout).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                }
                Text(kind == .parametric
                     ? L("Welch's tests do not assume equal variances. Hedges' g: standardized mean difference (small-sample corrected). The animal is the unit; its videos at this timepoint are averaged first.",
                         "Welch 检验不假设方差齐性。Hedges g：标准化均值差（小样本校正）。以动物为单位；同一动物在该时间点的多个视频先取平均。")
                     : L("Rank-based tests compare distributions without assuming normality. Hodges–Lehmann shift: median of all between-group differences. Cliff's δ: P(a > b) − P(a < b).",
                         "秩检验不假设正态分布。Hodges–Lehmann 偏移：两组间所有差值的中位数。Cliff δ：P(a > b) − P(a < b)。"))
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

// MARK: - Change between two timepoints

struct SideGroupChangeCard: View {
    /// Inputs of every timepoint.
    let inputs: [SideGroupInput]
    let groups: [String]
    let timepoints: [String]
    let reference: String?
    @Environment(AppModel.self) private var app
    @AppStorage("rl.side.stats.kind") private var kindRaw = GroupStats.Kind.parametric.rawValue
    @AppStorage("rl.side.stats.pairs") private var pairsRaw = GroupStats.Pairs.reference.rawValue
    @State private var from: String?
    @State private var to: String?
    @State private var measure = "rear_overlapping"

    var body: some View {
        let kind = GroupStats.Kind(rawValue: kindRaw) ?? .parametric
        let mode = GroupStats.Pairs(rawValue: pairsRaw) ?? .reference
        let t1 = timepoints.contains(from ?? "") ? from! : timepoints[0]
        let t2 = timepoints.contains(to ?? "") && to != t1 ? to! : (timepoints.first { $0 != t1 } ?? t1)
        let options = SideGroupAnalysis.metricKeys(inputs).filter { SideGroupAnalysis.keyMeasures.contains($0.key) }
        let key = options.contains { $0.key == measure } ? measure : (options.first?.key ?? measure)
        let rows = SideGroupAnalysis.changes(inputs, groups: groups, from: t1, to: t2, reference: reference, kind: kind, pairs: mode,
                                             keys: [key])
        Card {
            CardHeader(title: L("Change between timepoints", "时间点之间的变化"), symbol: "",
                       subtitle: L("The same animals at two timepoints (for example baseline and treatment): the change in each group, tested within the animals, and the groups compared on their changes.",
                                   "同一批动物在两个时间点（例如基线与给药后）：各组内的变化（配对检验），以及各组变化量之间的比较。")) {
                Button(L("Copy Table", "拷贝表格")) { copy(kind: kind, mode: mode, t1: t1, t2: t2) }.controlSize(.small)
            }
            FlowLayout(spacing: 14, lineSpacing: 8) {
                Picker(L("From", "从"), selection: Binding(get: { t1 }, set: { from = $0 })) {
                    ForEach(timepoints, id: \.self) { Text($0).tag($0) }
                }
                .fixedSize()
                Picker(L("To", "到"), selection: Binding(get: { t2 }, set: { to = $0 })) {
                    ForEach(timepoints.filter { $0 != t1 }, id: \.self) { Text($0).tag($0) }
                }
                .fixedSize()
                Picker(L("Measure", "指标"), selection: Binding(get: { key }, set: { measure = $0 })) {
                    ForEach(options, id: \.key) { m in Text(m.label.text + (m.unit.isEmpty ? "" : " (\(m.unit))")).tag(m.key) }
                }
                .fixedSize()
                SideStatsChoice(kind: $kindRaw, pairs: $pairsRaw, multipleGroups: groups.count > 1)
            }
            .controlSize(.small)
            if let r = rows.first {
                SideChangeContent(row: r, groups: groups, kind: kind, t1: t1, t2: t2)
            }
        }
    }

    private func copy(kind: GroupStats.Kind, mode: GroupStats.Pairs, t1: String, t2: String) {
        let rows = SideGroupAnalysis.changes(inputs, groups: groups, from: t1, to: t2, reference: reference, kind: kind, pairs: mode,
                                             keys: SideGroupAnalysis.keyMeasures)
        var t = "measure\tunit\tgroup\tn\tfrom\tto\tmean_from\tmean_to\tchange\tci_low\tci_high\ttest\tstatistic\tdf\tp\teffect\n"
        for r in rows {
            for g in r.groups {
                let p = g.paired
                t += [r.key, r.unit, g.group, "\(g.animals.count)", t1, t2, sgFmt(g.first?.mean, 4), sgFmt(g.second?.mean, 4),
                      sgFmt(p.change, 4), sgFmt(p.ci?.0, 4), sgFmt(p.ci?.1, 4), p.kind == .parametric ? "paired t" : "Wilcoxon signed-rank",
                      sgFmt(p.statistic, 4), sgFmt(p.df, 0), GroupStats.pText(p.p), sgFmt(p.effect, 3)].joined(separator: "\t") + "\n"
            }
            for c in r.pairs {
                t += [r.key, r.unit, "change: " + c.a + " vs " + c.b, "\(c.nA) vs \(c.nB)", t1, t2, "", "", sgFmt(c.difference, 4),
                      sgFmt(c.ci?.0, 4), sgFmt(c.ci?.1, 4), c.kind == .parametric ? "Welch t" : "Mann–Whitney U", sgFmt(c.statistic, 4),
                      sgFmt(c.df, 2), GroupStats.pText(c.pAdjusted ?? c.p), sgFmt(c.effect, 3)].joined(separator: "\t") + "\n"
            }
        }
        StudyClipboard.copy(t)
        app.toast = L("Table copied", "已拷贝表格")
    }
}

private struct SideChangeContent: View {
    let row: SideGroupAnalysis.ChangeRow
    let groups: [String]
    let kind: GroupStats.Kind
    let t1: String
    let t2: String

    var body: some View {
        let paired = row.groups.contains { !$0.animals.isEmpty }
        if !paired {
            Text(String(format: L("No animal has an included video at both %@ and %@.", "没有动物在 %@ 和 %@ 都有已纳入的视频。"), t1, t2))
                .font(.callout).foregroundStyle(.secondary)
        } else {
            AdaptiveColumns(side: .half, threshold: 720, spacing: 18) {
                SideChangeChart(row: row, groups: groups, t1: t1, t2: t2)
                    .frame(maxWidth: 420, minHeight: 240)
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(row.groups, id: \.group) { g in
                        Text(changeSentence(g)).font(.callout).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    }
                    if let o = row.omnibus {
                        Text(L("Changes compared: ", "变化量比较：") + GroupStats.sentence(o)).font(.callout).textSelection(.enabled)
                    }
                    ForEach(Array(row.pairs.enumerated()), id: \.offset) { item in
                        Text(L("Change, ", "变化量，") + GroupStats.sentence(item.element, unit: row.unit)).font(.callout)
                            .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    }
                    Text(L("Only animals with an included video at both timepoints count. Lines join each animal's two values.",
                           "只计入在两个时间点都有已纳入视频的动物。连线连接同一只动物的两个值。"))
                        .font(.caption).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private func changeSentence(_ g: SideGroupAnalysis.ChangeGroup) -> String {
        let p = g.paired
        let u = row.unit.isEmpty || row.unit == "n" ? "" : " " + row.unit
        guard !g.animals.isEmpty else { return g.group + ": " + L("no paired animals", "无配对动物") }
        var s = String(format: "%@ (n = %d): %@ → %@, change %@%@", g.group, g.animals.count, sgFmt(g.first?.mean), sgFmt(g.second?.mean),
                       sgFmt(p.change, 3), u)
        if let ci = p.ci { s += String(format: " (95%% CI %@ to %@)", sgFmt(ci.0, 3), sgFmt(ci.1, 3)) }
        if p.kind == .parametric, let t = p.statistic, let df = p.df {
            s += String(format: "; paired t(%.0f) = %.2f, p = %@", df, t, GroupStats.pText(p.p))
            if let dz = p.effect { s += String(format: ", dz = %.2f", dz) }
        } else if let w = p.statistic {
            s += String(format: "; Wilcoxon W+ = %.1f, p = %@%@", w, GroupStats.pText(p.p), p.exact ? " (exact)" : "")
            if let r = p.effect { s += String(format: ", r = %.2f", r) }
        } else {
            s += L("; not testable", "；无法检验")
        }
        return s + "."
    }
}

/// Each animal's two values joined by a line, coloured by group.
private struct SideChangeChart: View {
    let row: SideGroupAnalysis.ChangeRow
    let groups: [String]
    let t1: String
    let t2: String

    private struct Point: Identifiable {
        var id: String
        var series: String
        var group: String
        var timepoint: String
        var value: Double
    }

    private var points: [Point] {
        var out: [Point] = []
        for g in row.groups {
            for (k, a) in g.animals.enumerated() {
                let series = g.group + "|" + a.animal + "|\(k)"
                out.append(Point(id: series + "|1", series: series, group: g.group, timepoint: t1, value: a.first))
                out.append(Point(id: series + "|2", series: series, group: g.group, timepoint: t2, value: a.second))
            }
        }
        return out
    }

    var body: some View {
        let pts = points
        Chart(pts) { p in
            LineMark(x: .value(L("Timepoint", "时间点"), p.timepoint), y: .value(row.label.text, p.value), series: .value("Animal", p.series))
                .foregroundStyle(sgColor(groups, p.group).opacity(0.65))
            PointMark(x: .value(L("Timepoint", "时间点"), p.timepoint), y: .value(row.label.text, p.value))
                .foregroundStyle(sgColor(groups, p.group))
                .symbolSize(26)
        }
        .chartXScale(domain: [t1, t2])
        .chartYAxisLabel(row.label.text + (row.unit.isEmpty ? "" : " (\(row.unit))"))
    }
}

// MARK: - Two factors

struct SideGroupTwoWayCard: View {
    let inputs: [SideGroupInput]
    /// Factors offered: (key of SideGroupInput.levels, name).
    let factors: [(key: String, name: String)]
    @Environment(AppModel.self) private var app
    @State private var aKey: String?
    @State private var bKey: String?
    @State private var keyOnly = true

    var body: some View {
        let a = factors.first { $0.key == aKey } ?? factors[0]
        let b = factors.first { $0.key == bKey && $0.key != a.key } ?? (factors.first { $0.key != a.key } ?? factors[0])
        let rows = SideGroupAnalysis.twoWay(inputs, a: a.key, b: b.key, names: (a.name, b.name),
                                            keys: keyOnly ? SideGroupAnalysis.keyMeasures : nil)
        Card {
            CardHeader(title: L("Two-factor ANOVA", "双因素方差分析"), symbol: "",
                       subtitle: L("Main effects and interaction of two factors (for example genotype × treatment, or group × sex), the animal as the unit. Type III sums of squares, so unequal group sizes are allowed; every combination needs at least one animal.",
                                   "两个因素的主效应与交互作用（例如基因型 × 处理，或组别 × 性别），以动物为单位。采用 III 型平方和，允许各组样本量不等；每个组合至少需要一只动物。")) {
                Button(L("Copy Table", "拷贝表格")) { copy(rows) }.controlSize(.small)
            }
            FlowLayout(spacing: 14, lineSpacing: 8) {
                Picker(L("Factor A", "因素 A"), selection: Binding(get: { a.key }, set: { aKey = $0 })) {
                    ForEach(factors, id: \.key) { Text($0.name).tag($0.key) }
                }
                .fixedSize()
                Picker(L("Factor B", "因素 B"), selection: Binding(get: { b.key }, set: { bKey = $0 })) {
                    ForEach(factors.filter { $0.key != a.key }, id: \.key) { Text($0.name).tag($0.key) }
                }
                .fixedSize()
                Toggle(L("Key measures only", "仅关键指标"), isOn: $keyOnly).toggleStyle(.checkbox)
            }
            .controlSize(.small)
            ScrollView(.horizontal) {
                Grid(alignment: .trailing, horizontalSpacing: 14, verticalSpacing: 4) {
                    GridRow {
                        Text(L("Measure", "指标")).gridColumnAlignment(.leading)
                        Text(a.name)
                        Text(b.name)
                        Text(a.name + " × " + b.name)
                    }
                    .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    Divider()
                    ForEach(rows, id: \.key) { r in SideTwoWayRow(row: r) }
                }
                .padding(.bottom, 4)
            }
            Text(L("Each cell: F(df, residual df), p, partial η². A significant interaction means the effect of one factor depends on the other: compare the combinations in Group statistics (Group by: groups).",
                   "每格：F（自由度，残差自由度）、p、偏 η²。交互作用显著表示一个因素的效应取决于另一个因素：请在“组间统计”中比较各组合（分组方式：组别）。"))
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func copy(_ rows: [SideGroupAnalysis.TwoWayRow]) {
        var t = "measure\tunit\tterm\tSS\tdf\tF\tp\tpartial_eta2\tresidual_SS\tresidual_df\tn\n"
        for r in rows {
            guard let x = r.result else {
                t += [r.key, r.unit, "", "", "", "", "", "", "", "", ""].joined(separator: "\t") + "\n"
                continue
            }
            for term in [x.a, x.b, x.ab] {
                t += [r.key, r.unit, term.name, sgFmt(term.ss, 4), sgFmt(term.df, 0), sgFmt(term.f, 4), GroupStats.pText(term.p),
                      sgFmt(term.partialEta2, 3), sgFmt(x.residualSS, 4), sgFmt(x.residualDF, 0), "\(x.n)"].joined(separator: "\t") + "\n"
            }
        }
        StudyClipboard.copy(t)
        app.toast = L("Table copied", "已拷贝表格")
    }
}

private struct SideTwoWayRow: View {
    let row: SideGroupAnalysis.TwoWayRow

    var body: some View {
        GridRow {
            Text(row.label.text + (row.unit.isEmpty ? "" : " (\(row.unit))")).lineLimit(1).gridColumnAlignment(.leading)
            if let r = row.result {
                cell(r.a, r.residualDF)
                cell(r.b, r.residualDF)
                cell(r.ab, r.residualDF)
            } else {
                Text(issue).foregroundStyle(.secondary).gridCellColumns(3)
            }
        }
        .font(.callout.monospacedDigit())
    }

    private var issue: String {
        switch row.issue {
        case .emptyCell: return L("a combination has no animal", "有组合没有动物")
        case .levels: return L("each factor needs two levels", "每个因素需要两个水平")
        default: return L("too few animals", "动物太少")
        }
    }

    private func cell(_ t: GroupStats.TwoWay.Term, _ dfr: Double) -> some View {
        Text(String(format: "F(%.0f, %.0f) = %.2f, p = %@, ηp² = %.2f", t.df, dfr, t.f, GroupStats.pText(t.p), t.partialEta2))
            .fontWeight(t.p < 0.05 ? .semibold : .regular)
    }
}
