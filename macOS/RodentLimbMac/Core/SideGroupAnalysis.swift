// SideGroupAnalysis.swift — group-level processing of the open-field side view (Mac, 1.5): the
// numbers behind the task's group cards and the group exports.
//
//   • time courses of the time bins (mean ± SEM per group, per animal), with a habituation ratio
//   • behavior composition (% of scored time per behavior)
//   • transition probabilities per group, and the difference between two groups
//   • floor occupancy per group (mean dwell %, mean speed) and the difference map
//   • every measure per group: Welch or rank-based tests (each group against a reference, or all
//     pairs; Holm within a measure), Welch's ANOVA / Kruskal–Wallis for three or more groups, effect
//     sizes (Hedges' g, Cliff's δ) — GroupStats.swift
//   • the change between two timepoints in the same animals (paired t or Wilcoxon per group, and the
//     groups compared on the changes)
//   • two factors (design factors or sex): two-way ANOVA, Type III
//
// The animal is the experimental unit: an animal's trials at one timepoint are averaged first, so
// n counts animals. Inputs are included analyses only (the caller filters). Designs beyond these
// (time bins as a repeated factor, more than two factors) need a (mixed) model on the exported long
// tables.

import Foundation

/// One analysis of the side view, placed in its group.
struct SideGroupInput {
    /// Experimental unit (animal id; the video id when no animal is linked).
    var unit: String
    /// Animal as shown (code, or blind code while blinded).
    var animal: String
    var group: String
    var timepoint: String
    var detail: SideViewDetail
    var metrics: [Metric]
    /// Analysed label runs for the ethogram raster: (start s, end s, label) within the window.
    var runs: [(Double, Double, Int)] = []
    /// The animal's level of every design factor ("factor:<id>") and its sex ("sex"); empty = none.
    var levels: [String: String] = [:]
}

enum SideGroupAnalysis {

    // MARK: Descriptive statistics

    struct Summary: Equatable {
        var n: Int
        var mean: Double
        var sd: Double?
        var median: Double
        var sem: Double? { sd.map { $0 / Double(n).squareRoot() } }
        var ci95: (Double, Double)? {
            guard let se = sem, n > 1 else { return nil }
            let t = StatMath.tQuantile(0.975, df: Double(n - 1))
            return (mean - t * se, mean + t * se)
        }
        static func == (a: Summary, b: Summary) -> Bool { a.n == b.n && a.mean == b.mean && a.sd == b.sd && a.median == b.median }
    }

    static func summary(_ v: [Double]) -> Summary? {
        let x = v.filter { $0.isFinite }
        guard !x.isEmpty else { return nil }
        let m = x.reduce(0, +) / Double(x.count)
        let sd: Double? = x.count > 1 ? (x.reduce(0) { $0 + ($1 - m) * ($1 - m) } / Double(x.count - 1)).squareRoot() : nil
        let s = x.sorted()
        let med = s.count % 2 == 1 ? s[s.count / 2] : (s[s.count / 2 - 1] + s[s.count / 2]) / 2
        return Summary(n: x.count, mean: m, sd: sd, median: med)
    }

    /// Ordered groups (first appearance order unless `order` is given).
    static func groups(_ inputs: [SideGroupInput], order: [String] = []) -> [String] {
        var seen: [String] = []
        for g in order where inputs.contains(where: { $0.group == g }) && !seen.contains(g) { seen.append(g) }
        for i in inputs where !seen.contains(i.group) { seen.append(i.group) }
        return seen
    }

    /// Per animal (unit) of a group: the mean over its analyses of a value (nil values skipped).
    static func perAnimal(_ inputs: [SideGroupInput], group: String, _ value: (SideGroupInput) -> Double?) -> [(unit: String, animal: String, value: Double)] {
        var order: [String] = [], acc: [String: (String, [Double])] = [:]
        for i in inputs where i.group == group {
            guard let v = value(i), v.isFinite else { continue }
            if acc[i.unit] == nil { order.append(i.unit); acc[i.unit] = (i.animal, []) }
            acc[i.unit]!.1.append(v)
        }
        return order.compactMap { u in
            guard let (a, vs) = acc[u], !vs.isEmpty else { return nil }
            return (u, a, vs.reduce(0, +) / Double(vs.count))
        }
    }

    // MARK: Measures and comparisons

    struct Comparison {
        var group: String
        var reference: String
        var difference: Double
        var ci: (Double, Double)?
        var hedgesG: Double?
        var gCI: (Double, Double)?
        var t: Double?
        var df: Double?
        var p: Double?
        var pHolm: Double?
    }

    struct MeasureRow {
        var key: String
        var label: LText
        var unit: String
        var groups: [(name: String, summary: Summary?)]
        /// Welch against the reference with Holm (the group tables of the export).
        var comparisons: [Comparison]
        /// Each animal's value per group (its trials averaged).
        var animals: [String: [(animal: String, value: Double)]] = [:]
        /// Three or more groups: Welch's ANOVA or Kruskal–Wallis.
        var omnibus: GroupStats.Omnibus? = nil
        /// The comparisons asked for (kind, pairs), Holm within the measure.
        var pairs: [GroupStats.Pair] = []

        func values(_ group: String) -> [Double] { animals[group]?.map(\.value) ?? [] }
    }

    /// The measures most studies report (the group tables' default view).
    static let keyMeasures: Set<String> = ["rear_overlapping", "rear_s", "rear_onsets", "complete_rears", "median_complete_rear_s",
                                           "high_neck_rear_s", "rear_latency_s", "grooming_s", "grooming_onsets", "grooming_latency_s",
                                           "face_s", "body_s", "walking_s", "turning_s", "mean_trunk_speed_BLps", "distance_BL",
                                           "agreement_kappa"]

    /// The measures of the side view in the results (in the order of the first result).
    static func metricKeys(_ inputs: [SideGroupInput]) -> [Metric] {
        var keys: [Metric] = []
        var seen = Set<String>()
        for i in inputs { for m in i.metrics where !seen.contains(m.key) { seen.insert(m.key); keys.append(m) } }
        return keys
    }

    /// Every measure present in the results: per-group summaries, the omnibus test (≥ 3 groups) and
    /// the comparisons of `kind` between `pairs` (against `reference`, or all pairs).
    static func measures(_ inputs: [SideGroupInput], groups: [String], reference: String?,
                         kind: GroupStats.Kind = .parametric, pairs mode: GroupStats.Pairs = .reference) -> [MeasureRow] {
        metricKeys(inputs).map { m in
            var animals: [String: [(animal: String, value: Double)]] = [:]
            for g in groups {
                animals[g] = perAnimal(inputs, group: g) { i in i.metrics.first { $0.key == m.key }?.value }.map { ($0.animal, $0.value) }
            }
            func vals(_ g: String) -> [Double] { animals[g]?.map(\.value) ?? [] }
            var comps: [Comparison] = []
            if let ref = reference, animals[ref] != nil {
                for g in groups where g != ref && animals[g] != nil { comps.append(compare(vals(g), vals(ref), group: g, reference: ref)) }
                holm(&comps)
            }
            let present = groups.filter { !vals($0).isEmpty }
            var row = MeasureRow(key: m.key, label: m.label, unit: m.unit, groups: groups.map { ($0, summary(vals($0))) },
                                 comparisons: comps, animals: animals)
            if present.count >= 3 { row.omnibus = GroupStats.omnibus(present.map(vals), kind: kind) }
            if present.count >= 2 {
                row.pairs = GroupStats.pairs(present.map { ($0, vals($0)) }, kind: kind, pairs: mode,
                                             reference: present.contains(reference ?? "") ? reference : present.first)
            }
            return row
        }
    }

    // MARK: Change between two timepoints (same animals)

    struct ChangeGroup {
        var group: String
        /// Animals measured at both timepoints, with their two values.
        var animals: [(animal: String, first: Double, second: Double)]
        var first: Summary?
        var second: Summary?
        var change: Summary?
        var paired: GroupStats.Paired
    }

    struct ChangeRow {
        var key: String
        var label: LText
        var unit: String
        var groups: [ChangeGroup]
        /// The groups compared on the changes (second − first).
        var pairs: [GroupStats.Pair]
        var omnibus: GroupStats.Omnibus?
    }

    /// For every measure: per group, the animals seen at both timepoints, their change and its test;
    /// then the groups compared on the changes. `inputs` hold both timepoints.
    static func changes(_ inputs: [SideGroupInput], groups: [String], from t1: String, to t2: String, reference: String?,
                        kind: GroupStats.Kind, pairs mode: GroupStats.Pairs, keys: Set<String>? = nil) -> [ChangeRow] {
        let a = inputs.filter { $0.timepoint == t1 }, b = inputs.filter { $0.timepoint == t2 }
        return metricKeys(inputs).filter { keys?.contains($0.key) ?? true }.map { m in
            func value(_ i: SideGroupInput) -> Double? { i.metrics.first { $0.key == m.key }?.value }
            var rows: [ChangeGroup] = []
            for g in groups {
                let x = perAnimal(a, group: g, value), y = perAnimal(b, group: g, value)
                var pairs: [(animal: String, first: Double, second: Double)] = []
                for u in x {
                    guard let v = y.first(where: { $0.unit == u.unit }) else { continue }
                    pairs.append((u.animal, u.value, v.value))
                }
                let first = pairs.map(\.first), second = pairs.map(\.second)
                rows.append(ChangeGroup(group: g, animals: pairs, first: summary(first), second: summary(second),
                                        change: summary(zip(first, second).map { $1 - $0 }),
                                        paired: GroupStats.paired(first, second, kind: kind)))
            }
            let deltas = rows.filter { !$0.animals.isEmpty }.map { r in (r.group, r.animals.map { $0.second - $0.first }) }
            let ref = deltas.contains { $0.0 == reference } ? reference : deltas.first?.0
            return ChangeRow(key: m.key, label: m.label, unit: m.unit, groups: rows,
                             pairs: deltas.count >= 2 ? GroupStats.pairs(deltas, kind: kind, pairs: mode, reference: ref) : [],
                             omnibus: deltas.count >= 3 ? GroupStats.omnibus(deltas.map(\.1), kind: kind) : nil)
        }
    }

    // MARK: Two factors

    struct TwoWayRow {
        var key: String
        var label: LText
        var unit: String
        var result: GroupStats.TwoWay?
        var issue: GroupStats.TwoWayIssue?
        /// Mean per cell: (level of A, level of B, summary over animals).
        var cells: [(a: String, b: String, summary: Summary?)]
    }

    /// Two-way ANOVA (Type III) of every measure on the animals' levels of `a` and `b` (keys of
    /// `SideGroupInput.levels`). Animals without a level of either factor are left out.
    static func twoWay(_ inputs: [SideGroupInput], a: String, b: String, names: (String, String), keys: Set<String>? = nil) -> [TwoWayRow] {
        let usable = inputs.filter { !($0.levels[a] ?? "").isEmpty && !($0.levels[b] ?? "").isEmpty }
        var la: [String] = [], lb: [String] = []
        for i in usable {
            if let x = i.levels[a], !la.contains(x) { la.append(x) }
            if let y = i.levels[b], !lb.contains(y) { lb.append(y) }
        }
        return metricKeys(usable).filter { keys?.contains($0.key) ?? true }.map { m in
            // Per animal: mean over its analyses (an animal keeps its levels).
            var order: [String] = [], acc: [String: (String, String, [Double])] = [:]
            for i in usable {
                guard let v = i.metrics.first(where: { $0.key == m.key })?.value, v.isFinite else { continue }
                if acc[i.unit] == nil { order.append(i.unit); acc[i.unit] = (i.levels[a]!, i.levels[b]!, []) }
                acc[i.unit]!.2.append(v)
            }
            let data: [(a: String, b: String, y: Double)] = order.compactMap { u in
                guard let (x, y, vs) = acc[u], !vs.isEmpty else { return nil }
                return (x, y, vs.reduce(0, +) / Double(vs.count))
            }
            var cells: [(a: String, b: String, summary: Summary?)] = []
            for x in la { for y in lb { cells.append((x, y, summary(data.filter { $0.a == x && $0.b == y }.map(\.y)))) } }
            do {
                let r = try GroupStats.twoWay(data, names: names)
                return TwoWayRow(key: m.key, label: m.label, unit: m.unit, result: r, issue: nil, cells: cells)
            } catch let e as GroupStats.TwoWayIssue {
                return TwoWayRow(key: m.key, label: m.label, unit: m.unit, result: nil, issue: e, cells: cells)
            } catch {
                return TwoWayRow(key: m.key, label: m.label, unit: m.unit, result: nil, issue: .tooFew, cells: cells)
            }
        }
    }

    /// b − a: Welch difference and CI, Hedges' g (pooled SD, small-sample corrected) with an
    /// approximate 95 % CI, and Welch's two-sided t-test.
    static func compare(_ b: [Double], _ a: [Double], group: String, reference: String) -> Comparison {
        let x = b.filter { $0.isFinite }, y = a.filter { $0.isFinite }
        var c = Comparison(group: group, reference: reference, difference: .nan, ci: nil, hedgesG: nil, gCI: nil, t: nil, df: nil, p: nil, pHolm: nil)
        guard let sx = summary(x), let sy = summary(y) else { return c }
        c.difference = sx.mean - sy.mean
        guard let vx = sx.sd.map({ $0 * $0 }), let vy = sy.sd.map({ $0 * $0 }) else { return c }
        let nx = Double(sx.n), ny = Double(sy.n)
        let se2 = vx / nx + vy / ny
        if se2 > 0 {
            let se = se2.squareRoot()
            let df = se2 * se2 / ((vx / nx) * (vx / nx) / (nx - 1) + (vy / ny) * (vy / ny) / (ny - 1))
            let t = c.difference / se
            c.t = t; c.df = df
            c.p = 2 * (1 - StatMath.tCDF(abs(t), df: df))
            let q = StatMath.tQuantile(0.975, df: df)
            c.ci = (c.difference - q * se, c.difference + q * se)
        }
        let pooled = (((nx - 1) * vx + (ny - 1) * vy) / (nx + ny - 2)).squareRoot()
        if pooled > 0, nx + ny > 3 {
            let d = c.difference / pooled
            let g = d * (1 - 3 / (4 * (nx + ny) - 9))
            let seG = ((nx + ny) / (nx * ny) + g * g / (2 * (nx + ny))).squareRoot()
            c.hedgesG = g
            c.gCI = (g - 1.959964 * seG, g + 1.959964 * seG)
        }
        return c
    }

    /// Holm's step-down adjustment of the p-values of one family (in place).
    static func holm(_ comps: inout [Comparison]) {
        let idx = comps.indices.filter { comps[$0].p != nil }.sorted { comps[$0].p! < comps[$1].p! }
        let m = Double(idx.count)
        var running = 0.0
        for (rank, i) in idx.enumerated() {
            let adj = min(1, (m - Double(rank)) * comps[i].p!)
            running = max(running, adj)
            comps[i].pHolm = running
        }
    }

    // MARK: Time course of the bins

    enum BinMeasure: String, CaseIterable, Identifiable {
        case rear_s, rear_onsets, high_neck_rear_s, grooming_s, face_s, body_s, walking_s, turning_s, mean_trunk_speed_BLps, sniffing_residual_s
        var id: String { rawValue }
        var label: LText {
            switch self {
            case .rear_s: return LText("Rearing time", "站立时间")
            case .rear_onsets: return LText("Rear onsets", "站立起始次数")
            case .high_neck_rear_s: return LText("High rearing time", "高位站立时间")
            case .grooming_s: return LText("Grooming time", "理毛时间")
            case .face_s: return LText("Face grooming", "面部理毛")
            case .body_s: return LText("Body grooming", "躯干理毛")
            case .walking_s: return LText("Walking time", "行走时间")
            case .turning_s: return LText("Turning time", "转向时间")
            case .mean_trunk_speed_BLps: return LText("Mean trunk speed", "平均躯干速度")
            case .sniffing_residual_s: return LText("Sniffing (residual)", "嗅探（剩余类）")
            }
        }
        var unit: String {
            switch self {
            case .rear_onsets: return "n"
            case .mean_trunk_speed_BLps: return "BL/s"
            default: return "s"
            }
        }
        func value(_ s: SideViewReport.Stats) -> Double? {
            switch self {
            case .rear_s: return s.rear_s
            case .rear_onsets: return Double(s.rear_onsets)
            case .high_neck_rear_s: return s.high_neck_rear_s
            case .grooming_s: return s.grooming_s
            case .face_s: return s.face_s
            case .body_s: return s.body_s
            case .walking_s: return s.walking_s
            case .turning_s: return s.turning_s
            case .mean_trunk_speed_BLps: return s.mean_trunk_speed_BLps
            case .sniffing_residual_s: return s.sniffing_residual_s
            }
        }
    }

    struct BinSeries {
        var group: String
        /// Bin start relative to the window (s) and the group summary of the animals' values.
        var bins: [(start: Double, summary: Summary?)]
        /// Each animal's values per bin (nil = no such bin).
        var animals: [(animal: String, values: [Double?])]
        /// Habituation ratio last / (first + last) of each animal (Bolivar 2009 style), when defined.
        var habituation: [Double]
    }

    /// The bins inside the analysis window (phase ≠ "pre"), aligned by their order.
    static func timeCourse(_ inputs: [SideGroupInput], groups: [String], measure: BinMeasure) -> (series: [BinSeries], binSize: Double?, mixedBins: Bool) {
        let sizes = Set(inputs.compactMap { i -> Double? in
            let b = i.detail.bins.filter { $0.phase != "pre" }
            guard let f = b.first else { return nil }
            return ((f.end_exclusive_s - f.start_s) * 1000).rounded() / 1000
        })
        var out: [BinSeries] = []
        for g in groups {
            // Per animal: mean over its analyses, bin by bin.
            var order: [String] = [], names: [String: String] = [:], acc: [String: [[Double]]] = [:]
            for i in inputs where i.group == g {
                let bins = i.detail.bins.filter { $0.phase != "pre" }
                if acc[i.unit] == nil { order.append(i.unit); names[i.unit] = i.animal; acc[i.unit] = [] }
                for (k, b) in bins.enumerated() {
                    while acc[i.unit]!.count <= k { acc[i.unit]!.append([]) }
                    if let v = measure.value(b), v.isFinite { acc[i.unit]![k].append(v) }
                }
            }
            let maxBins = acc.values.map(\.count).max() ?? 0
            var animals: [(String, [Double?])] = []
            for u in order {
                let perBin: [[Double]] = acc[u] ?? []
                var values: [Double?] = []
                for k in 0..<maxBins {
                    if k < perBin.count && !perBin[k].isEmpty {
                        let sum: Double = perBin[k].reduce(0, +)
                        values.append(sum / Double(perBin[k].count))
                    } else {
                        values.append(nil)
                    }
                }
                animals.append((names[u] ?? u, values))
            }
            var starts = [Double](repeating: 0, count: maxBins)
            for i in inputs where i.group == g {
                let inside = i.detail.bins.filter { $0.phase != "pre" }
                for k in 0..<min(maxBins, inside.count) where starts[k] == 0 { starts[k] = inside[k].relative_start_s }
            }
            var bins: [(start: Double, summary: Summary?)] = []
            for k in 0..<maxBins {
                let column: [Double] = animals.compactMap { $0.1[k] }
                bins.append((starts[k], summary(column)))
            }
            let hab: [Double] = animals.compactMap { a in
                guard let first = a.1.first ?? nil, let last = a.1.last ?? nil, a.1.count > 1, first + last > 0 else { return nil }
                return last / (first + last)
            }
            out.append(BinSeries(group: g, bins: bins, animals: animals, habituation: hab))
        }
        return (out, sizes.count == 1 ? sizes.first : nil, sizes.count > 1)
    }

    // MARK: Composition

    static let compositionLabels: [SideLabel] = [.rearing, .faceGrooming, .bodyGrooming, .walking, .turning, .immobility, .sniffing]

    static func share(_ s: SideViewReport.Stats, _ l: SideLabel) -> Double? {
        guard s.scored_s > 0 else { return nil }
        let v: Double
        switch l {
        case .rearing: v = s.rear_s
        case .faceGrooming: v = s.face_s
        case .bodyGrooming: v = s.body_s
        case .walking: v = s.walking_s
        case .turning: v = s.turning_s
        case .immobility: v = s.immobility_exploratory_s
        case .sniffing: v = s.sniffing_residual_s
        default: return nil
        }
        return 100 * v / s.scored_s
    }

    /// % of scored time per behavior, per group (mean over animals).
    static func composition(_ inputs: [SideGroupInput], groups: [String]) -> [(group: String, shares: [(SideLabel, Summary?)])] {
        groups.map { g in
            (g, compositionLabels.map { l in (l, summary(perAnimal(inputs, group: g) { share($0.detail.window, l) }.map(\.value))) })
        }
    }

    // MARK: Transitions

    struct TransitionMatrix {
        var group: String
        /// p[i][j] mean over animals with transitions out of i (nil = none), and those animals' count.
        var p: [[Double?]]
        var n: [Int]
    }

    static func transitions(_ inputs: [SideGroupInput], groups: [String]) -> [TransitionMatrix] {
        groups.map { g in
            var acc = [[[Double]]](repeating: [[Double]](repeating: [], count: 8), count: 8)
            var animalsPerRow = [Set<String>](repeating: [], count: 8)
            // Per animal: pooled counts of its analyses, then probabilities.
            var units: [String: [[Int]]] = [:]
            for i in inputs where i.group == g {
                var m = units[i.unit] ?? [[Int]](repeating: [Int](repeating: 0, count: 8), count: 8)
                for a in 0..<min(8, i.detail.transitions.count) { for b in 0..<min(8, i.detail.transitions[a].count) { m[a][b] += i.detail.transitions[a][b] } }
                units[i.unit] = m
            }
            for (u, m) in units {
                for a in 0..<8 {
                    let total = m[a].enumerated().filter { $0.offset != a }.reduce(0) { $0 + $1.element }
                    guard total > 0 else { continue }
                    animalsPerRow[a].insert(u)
                    for b in 0..<8 where b != a { acc[a][b].append(Double(m[a][b]) / Double(total)) }
                }
            }
            var p = [[Double?]](repeating: [Double?](repeating: nil, count: 8), count: 8)
            for a in 0..<8 {
                for b in 0..<8 where a != b && !acc[a][b].isEmpty {
                    let sum: Double = acc[a][b].reduce(0, +)
                    p[a][b] = sum / Double(acc[a][b].count)
                }
            }
            return TransitionMatrix(group: g, p: p, n: animalsPerRow.map(\.count))
        }
    }

    // MARK: Floor occupancy

    struct GroupMap {
        var group: String
        /// Animals that contributed (with mapped frames of the selection).
        var n: Int
        /// Mean over animals of each animal's dwell (% of its mapped frames, or seconds) per cell;
        /// a cell an animal never visited counts as 0.
        var dwell: [SideSpatial.Cell: Double]
        var dwellSD: [SideSpatial.Cell: Double]
        /// Mean over the animals that visited the cell of their mean speed there (BL/s), and how many.
        var speed: [SideSpatial.Cell: Double]
        var speedN: [SideSpatial.Cell: Int]
    }

    static func maps(_ inputs: [SideGroupInput], groups: [String], filter: Int, cellSize: Double, percent: Bool) -> [GroupMap] {
        groups.map { g in
            // Per animal: pooled occupancy of its analyses.
            var units: [String: (cells: [SideSpatial.Cell: (t: Double, ts: Double, ss: Double)], total: Double)] = [:]
            for i in inputs where i.group == g {
                guard let occ = i.detail.occupancy else { continue }
                let grid = occ.grid(filter: filter, size: cellSize)
                var u = units[i.unit] ?? ([:], 0)
                for (k, v) in grid {
                    let o = u.cells[k] ?? (0, 0, 0)
                    u.cells[k] = (o.t + v.t, o.ts + v.ts, o.ss + v.ss)
                }
                u.total += occ.total(filter: filter)
                units[i.unit] = u
            }
            let animals = units.values.filter { $0.total > 0 }
            var keys = Set<SideSpatial.Cell>()
            for a in animals { keys.formUnion(a.cells.keys) }
            var dwell: [SideSpatial.Cell: Double] = [:], sd: [SideSpatial.Cell: Double] = [:]
            var speed: [SideSpatial.Cell: Double] = [:], speedN: [SideSpatial.Cell: Int] = [:]
            let n = Double(animals.count)
            for k in keys {
                let values = animals.map { a -> Double in
                    let c = a.cells[k]?.t ?? 0
                    return percent ? 100 * c / a.total : c
                }
                let m = values.reduce(0, +) / n
                dwell[k] = m
                if values.count > 1 { sd[k] = (values.reduce(0) { $0 + ($1 - m) * ($1 - m) } / (n - 1)).squareRoot() }
                let speeds = animals.compactMap { a -> Double? in
                    guard let c = a.cells[k], c.ts > 0 else { return nil }
                    return c.ss / c.ts
                }
                if !speeds.isEmpty { speed[k] = speeds.reduce(0, +) / Double(speeds.count); speedN[k] = speeds.count }
            }
            return GroupMap(group: g, n: animals.count, dwell: dwell, dwellSD: sd, speed: speed, speedN: speedN)
        }
    }

    /// Common extent (cells) of several maps, one cell of margin.
    static func extent(_ maps: [GroupMap]) -> [Double] {
        let keys = maps.flatMap { $0.dwell.keys }
        guard let x0 = keys.map(\.x).min(), let x1 = keys.map(\.x).max(), let y0 = keys.map(\.y).min(), let y1 = keys.map(\.y).max() else { return [-1, 1, -1, 1] }
        return [Double(x0 - 1), Double(x1 + 2), Double(y0 - 1), Double(y1 + 2)]
    }

    /// A drawable layer of group values (dwell or speed, or a difference when `minus` is given).
    static func layer(_ values: [SideSpatial.Cell: Double], minus: [SideSpatial.Cell: Double]? = nil, extent b: [Double], style: HeatmapStyle,
                      unit: String, manual: HeatmapStyle.ManualRange, shared: HeatRange? = nil) -> SideMapLayer {
        let x0 = Int(b[0]), x1 = Int(b[1]), y0 = Int(b[2]), y1 = Int(b[3])
        let w = max(1, x1 - x0), h = max(1, y1 - y0)
        var v = [Double](repeating: .nan, count: w * h), mask = [Bool](repeating: false, count: w * h)
        var keys = Set(values.keys)
        if let minus { keys.formUnion(minus.keys) }
        for k in keys where k.x >= x0 && k.x < x1 && k.y >= y0 && k.y < y1 {
            let i = (k.y - y0) * w + (k.x - x0)
            if let minus { v[i] = (values[k] ?? 0) - (minus[k] ?? 0) } else if let x = values[k] { v[i] = x } else { continue }
            mask[i] = true
        }
        if style.render == .smooth && minus == nil {
            var sums: [SideSpatial.Cell: Double] = [:], counts: [SideSpatial.Cell: Double] = [:]
            for (k, x) in values { sums[k] = x; counts[k] = 1 }
            let s = HeatGrid.smooth(sums: sums, counts: counts, x0: x0, x1: x1, y0: y0, y1: y1, sigma: style.smoothing, mean: unit == "BL/s")
            v = s.values; mask = s.mask
        }
        let shown = zip(v, mask).filter { $0.1 }.map(\.0)
        let range = shared ?? (minus != nil ? HeatRange.diverging(shown, style: style) : HeatRange.sequential(shown, style: style, manual: manual))
        return SideMapLayer(values: v, mask: mask, width: w, height: h, x0: x0, y0: y0, cellSize: style.cellSize, range: range,
                            unit: unit, diverging: minus != nil, smoothed: style.render == .smooth && minus == nil)
    }
}

// MARK: - Distributions

enum StatMath {
    /// ln Γ(x) (Lanczos, g = 7).
    static func lgamma(_ x: Double) -> Double {
        if x < 0.5 { return log(Double.pi / abs(sin(Double.pi * x))) - lgamma(1 - x) }
        let c = [0.99999999999980993, 676.5203681218851, -1259.1392167224028, 771.32342877765313, -176.61502916214059,
                 12.507343278686905, -0.13857109526572012, 9.9843695780195716e-6, 1.5056327351493116e-7]
        let z = x - 1
        var a = c[0]
        let t = z + 7.5
        for i in 1..<9 { a += c[i] / (z + Double(i)) }
        return 0.5 * log(2 * Double.pi) + (z + 0.5) * log(t) - t + log(a)
    }

    /// Regularised incomplete beta I_x(a, b) (continued fraction, Lentz).
    static func betaInc(_ a: Double, _ b: Double, _ x: Double) -> Double {
        if x <= 0 { return 0 }
        if x >= 1 { return 1 }
        let front = exp(lgamma(a + b) - lgamma(a) - lgamma(b) + a * log(x) + b * log(1 - x))
        if x > (a + 1) / (a + b + 2) { return 1 - betaInc(b, a, 1 - x) }
        var f = 1.0, c = 1.0, d = 0.0
        for i in 0...400 {
            let m = Double(i / 2)
            var num: Double
            if i == 0 { num = 1 } else if i % 2 == 0 { num = m * (b - m) * x / ((a + 2 * m - 1) * (a + 2 * m)) } else { num = -((a + m) * (a + b + m) * x) / ((a + 2 * m) * (a + 2 * m + 1)) }
            d = 1 + num * d
            if abs(d) < 1e-300 { d = 1e-300 }
            d = 1 / d
            c = 1 + num / c
            if abs(c) < 1e-300 { c = 1e-300 }
            let cd = c * d
            f *= cd
            if abs(1 - cd) < 1e-14 { break }
        }
        return front * (f - 1) / a
    }

    /// Student's t cumulative distribution.
    static func tCDF(_ t: Double, df: Double) -> Double {
        guard df > 0, t.isFinite else { return t > 0 ? 1 : 0 }
        let x = df / (df + t * t)
        let tail = 0.5 * betaInc(df / 2, 0.5, x)
        return t >= 0 ? 1 - tail : tail
    }

    /// Quantile of Student's t (bisection on the CDF).
    static func tQuantile(_ p: Double, df: Double) -> Double {
        guard df > 0, p > 0, p < 1 else { return .nan }
        var lo = -1000.0, hi = 1000.0
        for _ in 0..<200 {
            let mid = (lo + hi) / 2
            if tCDF(mid, df: df) < p { lo = mid } else { hi = mid }
        }
        return (lo + hi) / 2
    }
}
