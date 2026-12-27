// GroupStatsTests.swift — the group tests against SciPy 1.18 and statsmodels 0.15 (reference values
// computed once by tools/tests/group_stats_reference.py; datasets inline).

import Foundation

func testGroupStats() throws {
    print("\nGroup statistics (against SciPy / statsmodels)")
    func near(_ a: Double?, _ b: Double, _ tol: Double = 1e-6) -> Bool {
        guard let a, a.isFinite else { return false }
        return abs(a - b) <= tol * max(1, abs(b))
    }
    let a = [12.1, 15.3, 9.8, 14.2, 11.7, 13.9, 10.4]
    let b = [16.8, 18.2, 14.9, 19.5, 17.1, 15.6]
    let c = [11.0, 12.5, 10.2, 13.8, 9.9, 12.2, 11.4, 10.8]
    let w = GroupStats.welch(b, a, names: ("B", "A"))
    check(near(w.statistic, 4.380225393441334) && near(w.df, 10.98997887598521) && near(w.p, 0.001101061639761284, 1e-5),
          "Welch's t-test: t, df and p as scipy.stats.ttest_ind(equal_var=False)")
    let mw = GroupStats.mannWhitney(b, a)
    check(mw.exact && mw.statistic == 41.0 && near(mw.p, 0.002331002331002331, 1e-9)
          && near(GroupStats.mannWhitney(a, c).p, 0.39689199689199695, 1e-9),
          "Mann–Whitney exact (no ties, small groups): U and p as scipy (method='exact')")
    let tiedA = [3.0, 4.0, 4.0, 5.0, 6.0, 6.0, 7.0, 9.0, 10.0]
    let tiedB = [5.0, 6.0, 7.0, 7.0, 8.0, 9.0, 9.0, 11.0, 12.0, 13.0]
    let mt = GroupStats.mannWhitney(tiedA, tiedB)
    check(!mt.exact && mt.statistic == 19.5 && near(mt.p, 0.03998614293732074, 1e-6),
          "Mann–Whitney with ties: normal approximation, tie and continuity correction, as scipy")
    let bigA = [10.691, 11.643, 10.661, 7.394, 11.811, 10.893, 8.926, 11.162, 10.729, 10.588, 10.057, 11.093, 8.527, 9.674, 9.036, 11.198, 10.079, 9.415, 8.436, 9.486, 10.016, 9.449, 12.588, 12.013, 4.578]
    let bigB = [11.973, 10.193, 10.467, 5.396, 15.999, 14.36, 10.686, 13.435, 12.203, 10.115, 13.944, 10.724, 10.678, 9.52, 12.637, 11.252, 12.863, 9.982, 11.817, 9.269, 13.604, 11.97]
    let mb = GroupStats.mannWhitney(bigA, bigB)
    check(!mb.exact && near(mb.p, 0.007946161404153726, 1e-6), "Mann–Whitney, more than 20 animals per group: normal approximation")
    let wa = GroupStats.welchANOVA([a, b, c])
    check(near(wa?.statistic, 21.55143277753309) && near(wa?.p, 0.00017612123508307516, 1e-5),
          "Welch's one-way ANOVA as scipy.stats.f_oneway(equal_var=False)")
    let kw = GroupStats.kruskalWallis([a, b, c])
    let kt = GroupStats.kruskalWallis([tiedA, tiedB, [2, 3, 3, 4, 8]])
    check(near(kw?.statistic, 12.239950525664824) && near(kw?.p, 0.0021985103472887775) && near(kt?.statistic, 9.050121939322995) && near(kt?.p, 0.01083405386770207),
          "Kruskal–Wallis H (tie-corrected) and p as scipy.stats.kruskal")
    let pre = [10.2, 11.5, 9.8, 12.3, 10.9, 11.1, 9.5, 10.7]
    let post = [12.0, 12.9, 10.1, 14.2, 11.8, 12.6, 10.9, 11.0]
    let pt = GroupStats.pairedT(pre, post)
    check(near(pt.statistic, 5.3795476346150215) && near(pt.p, 0.0010308720765916145, 1e-5) && pt.df == 7,
          "paired t-test as scipy.stats.ttest_rel")
    let wt = GroupStats.wilcoxon(pre, post)
    check(!wt.exact && wt.statistic == 36 && near(wt.p, 0.014147403886021512, 1e-6),
          "Wilcoxon signed-rank with tied changes: normal approximation as scipy (approx, correction=True)")
    let pre3 = [10.2, 11.5, 9.8, 12.3, 10.9, 11.1, 9.5, 10.7, 10.0, 12.1]
    let post3 = [12.0, 12.85, 10.1, 14.2, 11.8, 12.6, 10.95, 10.45, 10.65, 11.6]
    let wx = GroupStats.wilcoxon(pre3, post3)
    check(wx.exact && near(wx.p, 0.013671875, 1e-9) && wx.statistic == 51,
          "Wilcoxon signed-rank, exact without ties: p as scipy (min(W+, W−) = 4 of 55)")
    let pre2 = [1.0, 2.0, 3.0, 4.0, 5.0, 6.0, 7.0, 8.0, 9.0, 10.0, 11.0, 12.0]
    let post2 = [2.0, 2.0, 5.0, 5.0, 4.0, 8.0, 9.0, 9.0, 12.0, 11.0, 14.0, 15.0]
    let wy = GroupStats.wilcoxon(pre2, post2)
    check(!wy.exact && near(wy.p, 0.007815795544847248, 1e-6),
          "Wilcoxon signed-rank with ties and zeros: normal approximation with continuity correction, as scipy")
    let rows: [(a: String, b: String, y: Double)] = [("WT", "veh", 9.038), ("WT", "veh", 8.411), ("WT", "veh", 9.702), ("WT", "veh", 10.505), ("WT", "veh", 11.363), ("WT", "drug", 11.632), ("WT", "drug", 10.837), ("WT", "drug", 10.558), ("WT", "drug", 12.398), ("WT", "drug", 13.462), ("WT", "drug", 11.827), ("WT", "high", 11.52), ("WT", "high", 11.85), ("WT", "high", 14.92), ("WT", "high", 13.243), ("KO", "veh", 9.921), ("KO", "veh", 11.9), ("KO", "veh", 10.604), ("KO", "veh", 11.245), ("KO", "veh", 11.414), ("KO", "veh", 11.144), ("KO", "veh", 12.664), ("KO", "drug", 13.424), ("KO", "drug", 12.793), ("KO", "drug", 13.992), ("KO", "drug", 14.496), ("KO", "drug", 11.528), ("KO", "high", 15.692), ("KO", "high", 14.823), ("KO", "high", 15.792), ("KO", "high", 14.453), ("KO", "high", 16.025), ("KO", "high", 15.955)]
    let tw = try GroupStats.twoWay(rows, names: ("genotype", "treatment"))
    check(near(tw.a.ss, 26.86862852713669) && near(tw.a.f, 23.881630225545006) && near(tw.a.p, 4.1276862625335145e-05, 1e-5)
          && near(tw.b.ss, 70.33648038220664) && near(tw.b.f, 31.258570085883825) && tw.b.df == 2
          && near(tw.ab.ss, 2.073374418747629) && near(tw.ab.p, 0.41010034802823064, 1e-5)
          && near(tw.residualSS, 30.377028845238097) && tw.residualDF == 27.0,
          "two-way ANOVA, unbalanced 2 × 3, Type III sums of squares as statsmodels anova_lm(typ=3)")
    do {
        _ = try GroupStats.twoWay(rows.filter { !($0.a == "KO" && $0.b == "high") })
        check(false, "an empty cell is refused")
    } catch let e as GroupStats.TwoWayIssue {
        check(e == .emptyCell, "an empty cell is refused")
    }
    var ps = GroupStats.pairs([("A", a), ("B", b), ("C", c)], kind: .parametric, pairs: .all, reference: nil)
    check(ps.count == 3 && ps.allSatisfy { ($0.pAdjusted ?? 0) >= ($0.p ?? 1) }, "all pairs: three comparisons, Holm-adjusted p ≥ p")
    ps = GroupStats.pairs([("A", a), ("B", b), ("C", c)], kind: .rank, pairs: .reference, reference: "A")
    check(ps.map { $0.a } == ["B", "C"] && ps.allSatisfy { $0.b == "A" && $0.kind == .rank }, "each vs reference: two comparisons with A")
    check(GroupStats.pText(0.0004) == "< 0.001" && GroupStats.pText(0.0234) == "0.023", "p as reported")
    check(GroupStats.sentence(w, unit: "s").contains("Welch's t(11.0) = 4.38, p = 0.001"), "a reportable sentence: " + GroupStats.sentence(w, unit: "s"))
}
