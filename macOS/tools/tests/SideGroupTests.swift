// SideGroupTests.swift — group processing of the side view (Mac): distributions, effect sizes,
// Holm, per-animal averaging, bins, composition, transitions and group floor maps.

import Foundation

func testSideGroups(track: PoseTrack) throws {
    print("\nOpen field, side view: groups")
    // Distributions against textbook values.
    let p2: Double = 2 * (1 - StatMath.tCDF(2.0, df: 10))
    let q10: Double = StatMath.tQuantile(0.975, df: 10)
    let q4: Double = StatMath.tQuantile(0.975, df: 4)
    let mid: Double = StatMath.tCDF(0, df: 3)
    var okT = abs(p2 - 0.073388) < 1e-5
    okT = okT && abs(q10 - 2.228139) < 1e-5
    okT = okT && abs(q4 - 2.776445) < 1e-5
    okT = okT && abs(mid - 0.5) < 1e-12
    check(okT, "Student t: two-sided p(2.0, 10 df) = 0.0734, t(0.975; 10) = 2.228, t(0.975; 4) = 2.776")
    let c = SideGroupAnalysis.compare([3, 4, 5, 6, 7], [1, 2, 3, 4, 5], group: "B", reference: "A")
    let ct: Double = c.t ?? 0, cdf: Double = c.df ?? 0, cp: Double = c.p ?? 0
    let clo: Double = c.ci?.0 ?? 0, cg: Double = c.hedgesG ?? 0
    var okW = c.difference == 2
    okW = okW && abs(ct - 2) < 1e-12
    okW = okW && abs(cdf - 8) < 1e-9
    okW = okW && abs(cp - 0.080516) < 1e-5
    okW = okW && abs(clo - (2 - 2.306004)) < 1e-5
    okW = okW && abs(cg - 1.1425003) < 1e-6
    check(okW, "Welch: difference 2, t = 2 on 8 df, p = 0.0805, 95 % CI −0.31 to 4.31; Hedges' g = 1.14")
    var comps: [SideGroupAnalysis.Comparison] = []
    for (i, pv) in [0.01, 0.04, 0.03].enumerated() {
        comps.append(SideGroupAnalysis.Comparison(group: String(i), reference: "r", difference: 0, ci: nil, hedgesG: nil, gCI: nil,
                                                  t: nil, df: nil, p: pv, pHolm: nil))
    }
    SideGroupAnalysis.holm(&comps)
    let adjusted: [Double] = comps.map { (($0.pHolm ?? -1) * 1e6).rounded() / 1e6 }
    check(adjusted == [0.03, 0.06, 0.06], "Holm adjustment (0.01, 0.04, 0.03 → 0.03, 0.06, 0.06)")

    // Real results: the reference video as several animals.
    var p = SideViewParams()
    p.binSize = 10
    let r = SideViewAnalyzer.run(track: track, params: p, overrides: [:])
    guard let d = r.side else { check(false, "reference result"); return }
    var shifted = d
    shifted.occupancy?.cells = (d.occupancy?.cells ?? []).map { var x = $0; x.x += 8; return x }
    shifted.window.rear_s *= 2
    let inputs = [
        SideGroupInput(unit: "a1", animal: "A1", group: "WT", timepoint: "", detail: d, metrics: r.metrics),
        SideGroupInput(unit: "a1", animal: "A1", group: "WT", timepoint: "", detail: d, metrics: r.metrics),
        SideGroupInput(unit: "a2", animal: "A2", group: "WT", timepoint: "", detail: d, metrics: r.metrics),
        SideGroupInput(unit: "b1", animal: "B1", group: "KO", timepoint: "", detail: shifted, metrics: scaled(r.metrics, 0)),
        SideGroupInput(unit: "b2", animal: "B2", group: "KO", timepoint: "", detail: shifted, metrics: scaled(r.metrics, 1)),
    ]
    let groups = SideGroupAnalysis.groups(inputs, order: ["WT", "KO"])
    let rows = SideGroupAnalysis.measures(inputs, groups: groups, reference: "WT")
    let rear = rows.first { $0.key == "rear_s" }
    let wtN: Int = rear?.groups[0].summary?.n ?? 0, koN: Int = rear?.groups[1].summary?.n ?? 0
    let wtMean: Double = rear?.groups[0].summary?.mean ?? 0
    let diffMean: Double = rear?.comparisons.first?.difference ?? 0
    var okM = groups == ["WT", "KO"] && wtN == 2 && koN == 2
    okM = okM && abs(wtMean - 19.633) < 0.01
    okM = okM && abs(diffMean - 20.133) < 0.01
    check(okM, "measures per animal (two trials of A1 count once): WT n = 2, KO n = 2, difference of means")
    let tc = SideGroupAnalysis.timeCourse(inputs, groups: groups, measure: .rear_s)
    let wtBins = tc.series[0].bins
    let starts: [Double] = wtBins.map { $0.start }
    let binTotal: Double = wtBins.compactMap { $0.summary?.mean }.reduce(0, +)
    let binSize: Double = tc.binSize ?? 0
    var okB = abs(binSize - 10) < 0.01 && !tc.mixedBins && wtBins.count == 6
    okB = okB && zip(starts, [0.0, 10, 20, 30, 40, 50]).allSatisfy { abs($0 - $1) < 0.02 }
    okB = okB && abs(binTotal - d.window.rear_s) < 1e-6 && tc.series[0].animals.count == 2
    check(okB, "time course: six 10-s bins (300 frames each at 30.009 fps) whose means add up to the window's rearing time; two WT animals")
    let comp = SideGroupAnalysis.composition(inputs, groups: groups)
    let total = comp[0].shares.compactMap { $0.1?.mean }.reduce(0, +)
    check(abs(total - 100) < 1e-6, "composition of the scored time sums to 100 % (no grooming, edge or unscored in the reference)")
    let tm = SideGroupAnalysis.transitions(inputs, groups: groups)
    let rowSums = (0..<8).compactMap { a -> Double? in
        let v = tm[0].p[a].compactMap { $0 }
        return v.isEmpty ? nil : v.reduce(0, +)
    }
    check(!rowSums.isEmpty && rowSums.allSatisfy { abs($0 - 1) < 1e-9 } && tm[0].n[0] == 2, "transition probabilities: each observed row sums to 1; n = animals")
    let maps = SideGroupAnalysis.maps(inputs, groups: groups, filter: -1, cellSize: 0.25, percent: true)
    let wtSum: Double = maps[0].dwell.values.reduce(0, +), koSum: Double = maps[1].dwell.values.reduce(0, +)
    let moved: Bool = maps[1].dwell.keys.allSatisfy { k in maps[0].dwell[SideSpatial.Cell(x: k.x - 8, y: k.y)] != nil }
    var okG = maps[0].n == 2 && maps[0].dwell.count == 139 && moved
    okG = okG && abs(wtSum - 100) < 1e-9 && abs(koSum - 100) < 1e-9
    check(okG, "group maps: mean dwell % sums to 100 per group; KO is the WT map moved by 2 BL")
    let ext = SideGroupAnalysis.extent(maps)
    var style = HeatmapStyle()
    style.dwellUnit = .percent
    let diff = SideGroupAnalysis.layer(maps[1].dwell, minus: maps[0].dwell, extent: ext, style: style, unit: "%", manual: style.dwellRange)
    var diffSum = 0.0
    for (v, m) in zip(diff.values, diff.mask) where m { diffSum += v }
    check(diff.diverging && abs(diffSum) < 1e-9 && diff.range.lo == -diff.range.hi, "difference map: centred on zero, differences sum to 0")
    // Group tables of the study export.
    func row(_ animal: String, _ group: String, _ detail: SideViewDetail, included: String = "1", blinded: Bool = false) -> ExportRow {
        var res = r
        res.side = detail
        return ExportRow(session: Session(assay: .openFieldSide, subject: animal, group: group, notes: "", videoFile: "v.mp4", originalName: "v.mp4"),
                         result: res, study: "S1", animal: animal, blindCode: "Z" + animal, sex: "", cohort: "", cage: "", factors: [],
                         group: group, timepoint: "Day1", trial: 1, recorded: Date(), qcVerdict: "pass", qcCoverage: 1, qcLongestLost: 0,
                         included: included, exclusionReason: "", blinded: blinded)
    }
    let exportRows = [row("A1", "WT", d), row("A2", "WT", d), row("B1", "KO", shifted), row("B2", "KO", shifted), row("B3", "KO", shifted, included: "0")]
    let tables = Dictionary(uniqueKeysWithValues: ExportService.sideGroupTables(exportRows))
    let gm = tables["group_measures"] ?? ""
    let rearRows = gm.split(separator: "\n").filter { $0.contains(",rear_s,") }
    let koRow = rearRows.first { $0.contains(",KO,") }.map(String.init) ?? ""
    var okX = rearRows.count == 2 && koRow.contains(",2,") && koRow.contains(",WT,")
    okX = okX && (tables["group_spatial"] ?? "").contains(",WT,") && (tables["group_bins"] ?? "").contains(",rear_s,s,KO,1,")
    okX = okX && (tables["group_transitions"] ?? "").contains("Rearing") && (tables["group_composition"] ?? "").contains(",KO,Rearing,2,")
    check(okX, "study export group tables: measures with KO vs WT (excluded video left out), bins, composition, transitions, floor cells")
    let blind = ExportService.sideGroupTables([row("A1", "WT", d, blinded: true), row("B1", "KO", shifted, blinded: true)])
    let blindMeasures = blind.first { $0.0 == "group_measures" }?.1 ?? ""
    check(!blindMeasures.contains(",WT,") && !blindMeasures.contains(",KO,") && blindMeasures.contains("All animals"),
          "blinded study: one group, no allocation in the export")
    let tests = tables["group_tests"] ?? ""
    check(tests.contains(",rear_s,s,\"parametric, vs reference\",KO vs WT,Welch t,2;2,") && tests.contains(",\"rank, all pairs\",KO vs WT,Mann-Whitney U,2;2,"),
          "study export: group tests in both families (Welch and Mann–Whitney), against the reference and all pairs")
    let pa = (tables["per_animal"] ?? "").split(separator: "\n")
    check(pa.count == 5 && pa[0].contains("rear_s") && pa[0].hasPrefix("study,timepoint,group,animal,sex,analyses")
          && pa.contains { $0.hasPrefix("S1,Day1,KO,B2,,1,") },
          "study export: one row per animal (excluded video left out) with every measure")
    let blindTests = blind.first { $0.0 == "group_tests" }?.1 ?? ""
    check(blindTests.split(separator: "\n").count == 1, "blinded: no group tests")

    // Statistics of the group section.
    let wtRear = rows.first { $0.key == "rear_s" }
    check(wtRear?.pairs.count == 1 && wtRear?.pairs.first?.a == "KO" && wtRear?.pairs.first?.b == "WT" && wtRear?.omnibus == nil
          && (wtRear?.animals["WT"]?.count ?? 0) == 2,
          "measures: KO vs WT with the animals' values; no omnibus test for two groups")
    let three = inputs + [SideGroupInput(unit: "c1", animal: "C1", group: "HET", timepoint: "", detail: d, metrics: scaled(r.metrics, 3)),
                          SideGroupInput(unit: "c2", animal: "C2", group: "HET", timepoint: "", detail: d, metrics: scaled(r.metrics, 5))]
    let g3 = SideGroupAnalysis.groups(three, order: ["WT", "KO", "HET"])
    let r3 = SideGroupAnalysis.measures(three, groups: g3, reference: "WT", kind: .rank, pairs: .all).first { $0.key == "rear_s" }
    check(r3?.omnibus?.kind == .rank && r3?.pairs.count == 3 && (r3?.pairs.allSatisfy { $0.pAdjusted != nil } ?? false),
          "three groups: Kruskal–Wallis and three pairs with Holm-adjusted p")
    // The same animals at two timepoints.
    var twoTimes: [SideGroupInput] = []
    for (k, i) in inputs.enumerated() {
        var a = i; a.timepoint = "Base"; twoTimes.append(a)
        var b = i; b.timepoint = "Drug"; b.metrics = scaled(i.metrics, Double(k)); twoTimes.append(b)
    }
    let ch = SideGroupAnalysis.changes(twoTimes, groups: groups, from: "Base", to: "Drug", reference: "WT", kind: .parametric,
                                       pairs: .reference, keys: ["rear_s"])
    let wtc = ch.first?.groups.first { $0.group == "WT" }
    check(ch.count == 1 && wtc?.animals.count == 2 && (wtc?.paired.change ?? 0) > 19 && ch.first?.pairs.count == 1,
          "change between timepoints: two paired WT animals (two trials of A1 averaged), their mean change; groups compared on the changes")
    // Two factors.
    var fact: [SideGroupInput] = []
    for (k, i) in three.enumerated() {
        var x = i
        x.levels = ["g": i.group == "WT" ? "WT" : "mut", "sex": k % 2 == 0 ? "Male" : "Female"]
        fact.append(x)
    }
    let tw = SideGroupAnalysis.twoWay(fact, a: "g", b: "sex", names: ("genotype", "sex"), keys: ["rear_s"])
    check(tw.count == 1 && (tw.first?.result != nil || tw.first?.issue != nil) && tw.first?.cells.count == 4,
          "two-factor ANOVA rows: 2 × 2 cells, a result or the reason there is none")
    let coarse = SideGroupAnalysis.maps(inputs, groups: groups, filter: 0, cellSize: 1, percent: true)
    check(abs(coarse[0].dwell.values.reduce(0, +) - 100) < 1e-9, "group maps for one behavior and 1-BL cells")
}

/// The measures with rearing time doubled plus `add` seconds.
private func scaled(_ metrics: [Metric], _ add: Double) -> [Metric] {
    metrics.map { m in
        var m = m
        if m.key == "rear_s", let v = m.value { m.value = v * 2 + add }
        return m
    }
}
