// GroupStats.swift — the tests behind the group analyses of the Mac app (1.5): the ones researchers
// usually report for a between-group design, a within-animal change and a two-factor design.
//
//   • two groups / each group against a reference / all pairs:
//       parametric — Welch's t-test, mean difference with its 95 % CI, Hedges' g (95 % CI)
//       rank-based — Mann–Whitney U (exact when there are no ties and both groups have ≤ 20 animals,
//                    otherwise normal with tie and continuity correction), Hodges–Lehmann shift,
//                    Cliff's δ
//     Holm's adjustment within the family of comparisons of one measure.
//   • three or more groups: Welch's one-way ANOVA, or Kruskal–Wallis H (tie-corrected).
//   • the same animals at two timepoints: paired t-test (mean change, 95 % CI, dz) and Wilcoxon
//     signed-rank (zeros dropped; exact without ties up to 25 pairs, otherwise normal with tie and
//     continuity correction).
//   • two factors (e.g. genotype × treatment, or group × sex): two-way ANOVA with Type III sums of
//     squares (sum-to-zero coding; every cell must hold an animal), partial η².
//
// Checked against SciPy 1.18 and statsmodels 0.15 (tools/tests/GroupStatsTests.swift).

import Foundation

extension StatMath {
    /// Standard normal cumulative distribution.
    static func normalCDF(_ z: Double) -> Double { 0.5 * erfc(-z / 2.0.squareRoot()) }

    /// Regularised upper incomplete gamma Q(a, x) (series below a + 1, continued fraction above).
    static func gammaQ(_ a: Double, _ x: Double) -> Double {
        guard a > 0 else { return .nan }
        if x <= 0 { return 1 }
        let front = exp(-x + a * log(x) - lgamma(a))
        if x < a + 1 {
            var sum = 1 / a, term = 1 / a, n = a
            for _ in 0..<2000 {
                n += 1
                term *= x / n
                sum += term
                if abs(term) < abs(sum) * 1e-16 { break }
            }
            return max(0, 1 - sum * front)
        }
        var b = x + 1 - a, c = 1 / 1e-300, d = 1 / b, h = d
        for i in 1...2000 {
            let an = -Double(i) * (Double(i) - a)
            b += 2
            d = an * d + b
            if abs(d) < 1e-300 { d = 1e-300 }
            c = b + an / c
            if abs(c) < 1e-300 { c = 1e-300 }
            d = 1 / d
            let del = d * c
            h *= del
            if abs(del - 1) < 1e-16 { break }
        }
        return front * h
    }

    /// P(χ²_df > x).
    static func chi2SF(_ x: Double, df: Double) -> Double { gammaQ(df / 2, x / 2) }

    /// P(F(d1, d2) > f).
    static func fSF(_ f: Double, _ d1: Double, _ d2: Double) -> Double {
        guard f.isFinite, d1 > 0, d2 > 0 else { return .nan }
        if f <= 0 { return 1 }
        return betaInc(d2 / 2, d1 / 2, d2 / (d2 + d1 * f))
    }

    /// Two-sided p of Student's t.
    static func tTwoSided(_ t: Double, df: Double) -> Double {
        guard t.isFinite, df > 0 else { return .nan }
        return betaInc(df / 2, 0.5, df / (df + t * t))
    }
}

enum GroupStats {
    /// Which family of tests.
    enum Kind: String, CaseIterable, Identifiable, Codable {
        case parametric, rank
        var id: String { rawValue }
        var title: String {
            switch self {
            case .parametric: return L("Parametric (Welch)", "参数检验（Welch）")
            case .rank: return L("Rank-based (nonparametric)", "秩检验（非参数）")
            }
        }
    }

    /// Which pairs of groups are compared.
    enum Pairs: String, CaseIterable, Identifiable, Codable {
        case reference, all
        var id: String { rawValue }
        var title: String {
            switch self {
            case .reference: return L("Each vs reference", "各组 vs 参照组")
            case .all: return L("All pairs", "两两比较")
            }
        }
    }

    // MARK: Descriptive

    static func mean(_ x: [Double]) -> Double { x.reduce(0, +) / Double(max(1, x.count)) }
    static func variance(_ x: [Double]) -> Double? {
        guard x.count > 1 else { return nil }
        let m = mean(x)
        return x.reduce(0) { $0 + ($1 - m) * ($1 - m) } / Double(x.count - 1)
    }
    static func median(_ x: [Double]) -> Double {
        let s = x.sorted()
        guard !s.isEmpty else { return .nan }
        return s.count % 2 == 1 ? s[s.count / 2] : (s[s.count / 2 - 1] + s[s.count / 2]) / 2
    }
    /// First and third quartile (linear interpolation, as R type 7).
    static func quartiles(_ x: [Double]) -> (Double, Double)? {
        let s = x.sorted()
        guard s.count > 1 else { return nil }
        func q(_ p: Double) -> Double {
            let h = Double(s.count - 1) * p, i = Int(h.rounded(.down))
            return i + 1 < s.count ? s[i] + (h - Double(i)) * (s[i + 1] - s[i]) : s[i]
        }
        return (q(0.25), q(0.75))
    }

    /// Average ranks (1-based) and the tie groups' sizes.
    static func ranks(_ x: [Double]) -> (ranks: [Double], ties: [Int]) {
        let order = x.indices.sorted { x[$0] < x[$1] }
        var r = [Double](repeating: 0, count: x.count), ties: [Int] = []
        var i = 0
        while i < order.count {
            var j = i + 1
            while j < order.count && x[order[j]] == x[order[i]] { j += 1 }
            let avg = Double(i + j + 1) / 2
            for k in i..<j { r[order[k]] = avg }
            if j - i > 1 { ties.append(j - i) }
            i = j
        }
        return (r, ties)
    }

    // MARK: Two groups

    /// One comparison of group `a` with group `b` (a − b).
    struct Pair {
        var a: String
        var b: String
        var kind: Kind
        /// Welch: mean difference; rank: Hodges–Lehmann shift (median of all a − b differences).
        var difference: Double
        var ci: (Double, Double)?
        /// Hedges' g (Welch) or Cliff's δ (rank).
        var effect: Double?
        var effectCI: (Double, Double)?
        /// t (Welch) or U of group a (rank).
        var statistic: Double?
        var df: Double?
        var p: Double?
        var pAdjusted: Double?
        /// Exact distribution used (rank tests).
        var exact = false
        /// 100 × mean (or median) of a / that of b.
        var percent: Double?
        var nA = 0
        var nB = 0
    }

    static func welch(_ a: [Double], _ b: [Double], names: (String, String) = ("", "")) -> Pair {
        var c = Pair(a: names.0, b: names.1, kind: .parametric, difference: .nan, nA: a.count, nB: b.count)
        guard !a.isEmpty, !b.isEmpty else { return c }
        let ma = mean(a), mb = mean(b)
        c.difference = ma - mb
        if mb != 0 { c.percent = 100 * ma / mb }
        guard let va = variance(a), let vb = variance(b) else { return c }
        let na = Double(a.count), nb = Double(b.count)
        let se2 = va / na + vb / nb
        if se2 > 0 {
            let se = se2.squareRoot()
            let df = se2 * se2 / ((va / na) * (va / na) / (na - 1) + (vb / nb) * (vb / nb) / (nb - 1))
            let t = c.difference / se
            c.statistic = t
            c.df = df
            c.p = StatMath.tTwoSided(t, df: df)
            let q = StatMath.tQuantile(0.975, df: df)
            c.ci = (c.difference - q * se, c.difference + q * se)
        }
        let pooled = (((na - 1) * va + (nb - 1) * vb) / (na + nb - 2)).squareRoot()
        if pooled > 0, na + nb > 3 {
            let g = c.difference / pooled * (1 - 3 / (4 * (na + nb) - 9))
            let seG = ((na + nb) / (na * nb) + g * g / (2 * (na + nb))).squareRoot()
            c.effect = g
            c.effectCI = (g - 1.959964 * seG, g + 1.959964 * seG)
        }
        return c
    }

    /// Exact null distribution of U for sizes (m, n) without ties: counts of each U = 0…mn.
    static func uCounts(_ m: Int, _ n: Int) -> [Double] {
        // f[i][j][u]: arrangements of i a's and j b's with U = u (a counted over b).
        var prev = [[Double]](repeating: [1], count: n + 1)   // i = 0: U = 0 only
        for i in 1...max(1, m) {
            var cur = [[Double]](repeating: [], count: n + 1)
            cur[0] = [1]
            for j in 1...max(1, n) where j <= n {
                let size = i * j + 1
                var row = [Double](repeating: 0, count: size)
                // Largest element is an a (adds j to U) or a b.
                let up = prev[j]
                for (u, v) in up.enumerated() where u + j < size { row[u + j] += v }
                let left = cur[j - 1]
                for (u, v) in left.enumerated() where u < size { row[u] += v }
                cur[j] = row
            }
            prev = cur
            if i == m { break }
        }
        return prev[n]
    }

    static func mannWhitney(_ a: [Double], _ b: [Double], names: (String, String) = ("", "")) -> Pair {
        var c = Pair(a: names.0, b: names.1, kind: .rank, difference: .nan, nA: a.count, nB: b.count)
        guard !a.isEmpty, !b.isEmpty else { return c }
        var diffs: [Double] = []
        diffs.reserveCapacity(a.count * b.count)
        var greater = 0.0, less = 0.0
        for x in a { for y in b {
            diffs.append(x - y)
            if x > y { greater += 1 } else if x < y { less += 1 }
        } }
        c.difference = median(diffs)
        let ma = median(a), mb = median(b)
        if mb != 0 { c.percent = 100 * ma / mb }
        let m = Double(a.count), n = Double(b.count)
        c.effect = (greater - less) / (m * n)
        let (r, ties) = ranks(a + b)
        let ra = r.prefix(a.count).reduce(0, +)
        let u = ra - m * (m + 1) / 2
        c.statistic = u
        let mu = m * n / 2
        if ties.isEmpty && a.count <= 20 && b.count <= 20 {
            let counts = uCounts(a.count, b.count)
            let total = counts.reduce(0, +)
            let k = Int(u.rounded())
            let lower = counts.prefix(k + 1).reduce(0, +) / total
            let upper = counts.suffix(from: k).reduce(0, +) / total
            c.p = min(1, 2 * min(lower, upper))
            c.exact = true
        } else {
            let N = m + n
            let tieSum = ties.reduce(0.0) { $0 + Double($1 * $1 * $1 - $1) }
            let sigma = (m * n / 12 * ((N + 1) - tieSum / (N * (N - 1)))).squareRoot()
            if sigma > 0 {
                let z = max(0, abs(u - mu) - 0.5) / sigma
                c.p = min(1, 2 * (1 - StatMath.normalCDF(z)))
            } else {
                c.p = 1
            }
        }
        return c
    }

    /// One family (one measure): comparisons of the groups, with Holm-adjusted p.
    static func pairs(_ values: [(String, [Double])], kind: Kind, pairs: Pairs, reference: String?) -> [Pair] {
        var out: [Pair] = []
        func test(_ a: (String, [Double]), _ b: (String, [Double])) -> Pair {
            kind == .parametric ? welch(a.1, b.1, names: (a.0, b.0)) : mannWhitney(a.1, b.1, names: (a.0, b.0))
        }
        switch pairs {
        case .reference:
            guard let ref = reference, let r = values.first(where: { $0.0 == ref }) else { return [] }
            for v in values where v.0 != ref { out.append(test(v, r)) }
        case .all:
            for i in values.indices { for j in values.indices where j > i { out.append(test(values[j], values[i])) } }
        }
        holm(&out)
        return out
    }

    /// Holm's step-down adjustment (in place) of the pairs with a p-value.
    static func holm(_ pairs: inout [Pair]) {
        let idx = pairs.indices.filter { pairs[$0].p != nil }.sorted { pairs[$0].p! < pairs[$1].p! }
        let m = Double(idx.count)
        var running = 0.0
        for (rank, i) in idx.enumerated() {
            running = max(running, min(1, (m - Double(rank)) * pairs[i].p!))
            pairs[i].pAdjusted = running
        }
    }

    // MARK: Several groups

    struct Omnibus {
        var kind: Kind
        /// F (Welch ANOVA) or H (Kruskal–Wallis).
        var statistic: Double
        var df1: Double
        var df2: Double?
        var p: Double
        var name: String { kind == .parametric ? "Welch ANOVA" : "Kruskal–Wallis" }
    }

    /// Welch's one-way ANOVA; groups need ≥ 2 animals and some spread.
    static func welchANOVA(_ groups: [[Double]]) -> Omnibus? {
        let g = groups.filter { $0.count > 1 && (variance($0) ?? 0) > 0 }
        guard g.count >= 2, g.count == groups.count else { return nil }
        let k = Double(g.count)
        let w = g.map { Double($0.count) / variance($0)! }
        let m = g.map { mean($0) }
        let sw = w.reduce(0, +)
        let mw = zip(w, m).reduce(0) { $0 + $1.0 * $1.1 } / sw
        let a = zip(w, m).reduce(0) { $0 + $1.0 * ($1.1 - mw) * ($1.1 - mw) } / (k - 1)
        let lambda = zip(w, g).reduce(0.0) { acc, p in
            let r = 1 - p.0 / sw
            return acc + r * r / Double(p.1.count - 1)
        }
        let f = a / (1 + 2 * (k - 2) / (k * k - 1) * lambda)
        let df2 = (k * k - 1) / (3 * lambda)
        return Omnibus(kind: .parametric, statistic: f, df1: k - 1, df2: df2, p: StatMath.fSF(f, k - 1, df2))
    }

    /// Kruskal–Wallis H with the tie correction, χ² with k − 1 df.
    static func kruskalWallis(_ groups: [[Double]]) -> Omnibus? {
        let g = groups.filter { !$0.isEmpty }
        guard g.count >= 2, g.count == groups.count else { return nil }
        let all = g.flatMap { $0 }
        let N = Double(all.count)
        guard N > 1 else { return nil }
        let (r, ties) = ranks(all)
        var h = 0.0, k = 0
        for x in g {
            let s = r[k..<(k + x.count)].reduce(0, +)
            h += s * s / Double(x.count)
            k += x.count
        }
        h = 12 / (N * (N + 1)) * h - 3 * (N + 1)
        let corr = 1 - ties.reduce(0.0) { $0 + Double($1 * $1 * $1 - $1) } / (N * N * N - N)
        guard corr > 0 else { return nil }
        h /= corr
        let df = Double(g.count - 1)
        return Omnibus(kind: .rank, statistic: h, df1: df, df2: nil, p: StatMath.chi2SF(h, df: df))
    }

    static func omnibus(_ groups: [[Double]], kind: Kind) -> Omnibus? {
        kind == .parametric ? welchANOVA(groups) : kruskalWallis(groups)
    }

    // MARK: Paired (same animals at two timepoints)

    struct Paired {
        var kind: Kind
        var n: Int
        /// Mean (paired t) or median (Wilcoxon) of the changes (second − first).
        var change: Double
        var ci: (Double, Double)?
        /// Cohen's dz (paired t) or matched-pairs rank-biserial r (Wilcoxon).
        var effect: Double?
        /// t, or W+ (sum of the ranks of the positive changes).
        var statistic: Double?
        var df: Double?
        var p: Double?
        var exact = false
    }

    static func pairedT(_ first: [Double], _ second: [Double]) -> Paired {
        let d = zip(first, second).map { $1 - $0 }
        var r = Paired(kind: .parametric, n: d.count, change: d.isEmpty ? .nan : mean(d))
        guard let v = variance(d) else { return r }
        let sd = v.squareRoot(), n = Double(d.count)
        if sd > 0 {
            let se = sd / n.squareRoot()
            let t = r.change / se
            r.statistic = t
            r.df = n - 1
            r.p = StatMath.tTwoSided(t, df: n - 1)
            let q = StatMath.tQuantile(0.975, df: n - 1)
            r.ci = (r.change - q * se, r.change + q * se)
            r.effect = r.change / sd
        }
        return r
    }

    /// Exact null distribution of W+ for n pairs without ties: counts of each sum 0…n(n+1)/2.
    static func signedRankCounts(_ n: Int) -> [Double] {
        var c = [Double](repeating: 0, count: n * (n + 1) / 2 + 1)
        c[0] = 1
        var top = 0
        if n > 0 {
            for k in 1...n {
                top += k
                var s = top
                while s >= k { c[s] += c[s - k]; s -= 1 }
            }
        }
        return c
    }

    static func wilcoxon(_ first: [Double], _ second: [Double]) -> Paired {
        let all = zip(first, second).map { $1 - $0 }
        var r = Paired(kind: .rank, n: all.count, change: all.isEmpty ? .nan : median(all))
        let d = all.filter { $0 != 0 }
        guard !d.isEmpty else { r.p = 1; return r }
        let (rk, ties) = ranks(d.map { abs($0) })
        let wPlus = zip(d, rk).reduce(0.0) { $0 + ($1.0 > 0 ? $1.1 : 0) }
        let n = Double(d.count), total = n * (n + 1) / 2
        r.statistic = wPlus
        r.effect = (wPlus - (total - wPlus)) / total
        if ties.isEmpty && d.count <= 25 {
            let counts = signedRankCounts(d.count)
            let sum = counts.reduce(0, +)
            let k = Int(wPlus.rounded())
            let lower = counts.prefix(k + 1).reduce(0, +) / sum
            let upper = counts.suffix(from: k).reduce(0, +) / sum
            r.p = min(1, 2 * min(lower, upper))
            r.exact = true
        } else {
            let mu = total / 2
            let v = n * (n + 1) * (2 * n + 1) / 24 - ties.reduce(0.0) { $0 + Double($1 * $1 * $1 - $1) } / 48
            r.p = v > 0 ? min(1, 2 * (1 - StatMath.normalCDF(max(0, abs(wPlus - mu) - 0.5) / v.squareRoot()))) : 1
        }
        return r
    }

    static func paired(_ first: [Double], _ second: [Double], kind: Kind) -> Paired {
        kind == .parametric ? pairedT(first, second) : wilcoxon(first, second)
    }

    // MARK: Two factors

    struct TwoWay {
        struct Term {
            var name: String
            var ss: Double
            var df: Double
            var f: Double
            var p: Double
            var partialEta2: Double
        }
        var a: Term
        var b: Term
        var ab: Term
        var residualSS: Double
        var residualDF: Double
        var n: Int
    }

    enum TwoWayIssue: Error, Equatable {
        case levels, emptyCell, tooFew
    }

    /// Two-way ANOVA with Type III sums of squares (sum-to-zero coding). Every cell of the a × b
    /// design must hold at least one value, and there must be more values than cells.
    static func twoWay(_ data: [(a: String, b: String, y: Double)], names: (String, String) = ("A", "B")) throws -> TwoWay {
        let rows = data.filter { $0.y.isFinite }
        var la: [String] = [], lb: [String] = []
        for r in rows {
            if !la.contains(r.a) { la.append(r.a) }
            if !lb.contains(r.b) { lb.append(r.b) }
        }
        guard la.count >= 2, lb.count >= 2 else { throw TwoWayIssue.levels }
        for x in la { for y in lb where !rows.contains(where: { $0.a == x && $0.b == y }) { throw TwoWayIssue.emptyCell } }
        guard rows.count > la.count * lb.count else { throw TwoWayIssue.tooFew }
        func code(_ v: String, _ levels: [String]) -> [Double] {
            let last = levels.count - 1
            return (0..<last).map { j in v == levels[j] ? 1 : (v == levels[last] ? -1 : 0) }
        }
        let na = la.count - 1, nb = lb.count - 1
        var X: [[Double]] = []
        for r in rows {
            let ca = code(r.a, la), cb = code(r.b, lb)
            var row = [1.0] + ca + cb
            for i in 0..<na { for j in 0..<nb { row.append(ca[i] * cb[j]) } }
            X.append(row)
        }
        let y = rows.map(\.y)
        let all = Array(0..<X[0].count)
        let colsA = Array(1...na), colsB = Array((na + 1)...(na + nb)), colsAB = Array((na + nb + 1)..<all.count)
        let full = rss(X, y, all)
        func term(_ name: String, _ cols: [Int]) -> TwoWay.Term {
            let reduced = rss(X, y, all.filter { !cols.contains($0) })
            let ss = max(0, reduced - full)
            let df = Double(cols.count), dfr = Double(rows.count - all.count)
            let f = (ss / df) / (full / dfr)
            return TwoWay.Term(name: name, ss: ss, df: df, f: f, p: StatMath.fSF(f, df, dfr), partialEta2: ss / (ss + full))
        }
        return TwoWay(a: term(names.0, colsA), b: term(names.1, colsB), ab: term(names.0 + " × " + names.1, colsAB),
                      residualSS: full, residualDF: Double(rows.count - all.count), n: rows.count)
    }

    /// Residual sum of squares of the least-squares fit on the given columns (normal equations,
    /// Gaussian elimination with partial pivoting).
    static func rss(_ X: [[Double]], _ y: [Double], _ cols: [Int]) -> Double {
        let p = cols.count
        var A = [[Double]](repeating: [Double](repeating: 0, count: p + 1), count: p)
        for (r, row) in X.enumerated() {
            for i in 0..<p {
                let xi = row[cols[i]]
                for j in 0..<p { A[i][j] += xi * row[cols[j]] }
                A[i][p] += xi * y[r]
            }
        }
        for c in 0..<p {
            var best = c
            for r in (c + 1)..<max(c + 1, p) where abs(A[r][c]) > abs(A[best][c]) { best = r }
            A.swapAt(c, best)
            let piv = A[c][c]
            guard abs(piv) > 1e-12 else { continue }
            for r in 0..<p where r != c {
                let f = A[r][c] / piv
                if f == 0 { continue }
                for k in c...p { A[r][k] -= f * A[c][k] }
            }
        }
        let beta = (0..<p).map { abs(A[$0][$0]) > 1e-12 ? A[$0][p] / A[$0][$0] : 0 }
        var s = 0.0
        for (r, row) in X.enumerated() {
            var fit = 0.0
            for i in 0..<p { fit += beta[i] * row[cols[i]] }
            s += (y[r] - fit) * (y[r] - fit)
        }
        return s
    }

    // MARK: Text

    /// p as reported: "< 0.001" or three decimals.
    static func pText(_ p: Double?) -> String {
        guard let p, p.isFinite else { return "—" }
        return p < 0.001 ? "< 0.001" : String(format: "%.3f", p)
    }

    /// One reportable sentence for a comparison of two groups.
    static func sentence(_ c: Pair, unit: String) -> String {
        let u = unit.isEmpty || unit == "n" ? "" : " " + unit
        if c.kind == .parametric {
            guard let t = c.statistic, let df = c.df else { return "\(c.a) vs \(c.b): not testable (fewer than two animals or no spread)" }
            var s = String(format: "%@ vs %@: difference %.3g%@", c.a, c.b, c.difference, u)
            if let ci = c.ci { s += String(format: " (95%% CI %.3g to %.3g)", ci.0, ci.1) }
            s += String(format: "; Welch's t(%.1f) = %.2f, p = %@", df, t, pText(c.p))
            if let a = c.pAdjusted, a != c.p { s += ", Holm-adjusted p = " + pText(a) }
            if let g = c.effect { s += String(format: "; Hedges' g = %.2f", g) }
            if let gc = c.effectCI { s += String(format: " (95%% CI %.2f to %.2f)", gc.0, gc.1) }
            return s + String(format: "; n = %d vs %d animals.", c.nA, c.nB)
        }
        guard let u0 = c.statistic else { return "\(c.a) vs \(c.b): not testable" }
        var s = String(format: "%@ vs %@: Hodges–Lehmann shift %.3g%@; Mann–Whitney U = %.1f, p = %@%@", c.a, c.b, c.difference, u, u0,
                       pText(c.p), c.exact ? " (exact)" : "")
        if let a = c.pAdjusted, a != c.p { s += ", Holm-adjusted p = " + pText(a) }
        if let d = c.effect { s += String(format: "; Cliff's δ = %.2f", d) }
        return s + String(format: "; n = %d vs %d animals.", c.nA, c.nB)
    }

    static func sentence(_ o: Omnibus) -> String {
        if o.kind == .parametric, let d2 = o.df2 {
            return String(format: "Welch's ANOVA: F(%.0f, %.1f) = %.2f, p = %@.", o.df1, d2, o.statistic, pText(o.p))
        }
        return String(format: "Kruskal–Wallis: H(%.0f) = %.2f, p = %@.", o.df1, o.statistic, pText(o.p))
    }
}
