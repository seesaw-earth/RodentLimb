// Heatmap.swift — how floor maps are drawn: colour palettes (perceptually uniform matplotlib maps,
// sampled at 17 points), cells or a smoothed surface, linear / square-root / log colour scales, and
// the colour range (automatic, a percentile, or typed in, optionally shared by several maps so that
// groups or videos can be compared). Renders RGBA pixels; the apps turn them into an image once
// and scale it, so a map with thousands of cells costs one image draw per frame.
//
// Display only: the numbers in the maps and in the exports never depend on these settings.

import Foundation

struct HeatmapStyle: Codable, Equatable {
    enum Palette: String, Codable, CaseIterable, Identifiable {
        case original, viridis, magma, inferno, plasma, cividis, turbo, greys, blues
        var id: String { rawValue }
        var title: String {
            switch self {
            case .original: return L("RodentLimb (teal–yellow)", "RodentLimb（青–黄）")
            case .viridis: return "Viridis"
            case .magma: return "Magma"
            case .inferno: return "Inferno"
            case .plasma: return "Plasma"
            case .cividis: return L("Cividis (colour-blind safe)", "Cividis（色盲友好）")
            case .turbo: return "Turbo"
            case .greys: return L("Greys (print)", "灰度（打印）")
            case .blues: return L("Blues", "蓝色")
            }
        }
    }

    /// Palettes for differences between groups (centred on zero).
    enum Diverging: String, Codable, CaseIterable, Identifiable {
        case rdbu, puor, coolwarm
        var id: String { rawValue }
        var title: String {
            switch self {
            case .rdbu: return L("Blue–red", "蓝–红")
            case .puor: return L("Purple–orange (colour-blind safe)", "紫–橙（色盲友好）")
            case .coolwarm: return "Cool–warm"
            }
        }
    }

    enum Render: String, Codable, CaseIterable, Identifiable {
        case cells, smooth
        var id: String { rawValue }
        var title: String { self == .cells ? L("Cells", "方格") : L("Smoothed", "平滑") }
    }

    enum Scale: String, Codable, CaseIterable, Identifiable {
        case linear, sqrt, log
        var id: String { rawValue }
        var title: String {
            switch self {
            case .linear: return L("Linear", "线性")
            case .sqrt: return L("Square root", "平方根")
            case .log: return L("Logarithmic", "对数")
            }
        }
    }

    enum RangeMode: String, Codable, CaseIterable, Identifiable {
        case auto, p99, p95, manual
        var id: String { rawValue }
        var title: String {
            switch self {
            case .auto: return L("0 to maximum", "0 到最大值")
            case .p99: return L("0 to 99th percentile", "0 到第 99 百分位")
            case .p95: return L("0 to 95th percentile", "0 到第 95 百分位")
            case .manual: return L("Fixed range", "固定范围")
            }
        }
    }

    enum DwellUnit: String, Codable, CaseIterable, Identifiable {
        case seconds, percent
        var id: String { rawValue }
        var title: String { self == .seconds ? L("Seconds", "秒") : L("% of mapped time", "占定位时间 %") }
        var unit: String { self == .seconds ? "s" : "%" }
    }

    struct ManualRange: Codable, Equatable {
        var min: Double
        var max: Double
    }

    var palette = Palette.original
    var reversed = false
    var diverging = Diverging.puor
    var render = Render.cells
    /// Gaussian smoothing (standard deviation, in cells) of the smoothed surface.
    var smoothing = 1.0
    var scale = Scale.linear
    var range = RangeMode.auto
    /// Fixed ranges, kept separately for each kind of map.
    var dwellRange = ManualRange(min: 0, max: 1)
    var speedRange = ManualRange(min: 0, max: 2)
    /// Fixed limit (±) of difference maps, in the dwell unit.
    var differenceLimit = 1.0
    var dwellUnit = DwellUnit.seconds
    /// Cell edge in body lengths (0.25 as the original and the exports).
    var cellSize = 0.25
    var showGrid = true
    /// Small gaps between cells.
    var tileGaps = true

    static let cellSizes: [Double] = [0.25, 0.5, 1.0]

    init() {}
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = HeatmapStyle()
        palette = (try? c.decodeIfPresent(Palette.self, forKey: .palette)) ?? d.palette
        reversed = (try? c.decodeIfPresent(Bool.self, forKey: .reversed)) ?? d.reversed
        diverging = (try? c.decodeIfPresent(Diverging.self, forKey: .diverging)) ?? d.diverging
        render = (try? c.decodeIfPresent(Render.self, forKey: .render)) ?? d.render
        smoothing = ((try? c.decodeIfPresent(Double.self, forKey: .smoothing)) ?? nil).map { min(3, max(0.3, $0)) } ?? d.smoothing
        scale = (try? c.decodeIfPresent(Scale.self, forKey: .scale)) ?? d.scale
        range = (try? c.decodeIfPresent(RangeMode.self, forKey: .range)) ?? d.range
        dwellRange = (try? c.decodeIfPresent(ManualRange.self, forKey: .dwellRange)) ?? d.dwellRange
        speedRange = (try? c.decodeIfPresent(ManualRange.self, forKey: .speedRange)) ?? d.speedRange
        differenceLimit = (try? c.decodeIfPresent(Double.self, forKey: .differenceLimit)) ?? d.differenceLimit
        dwellUnit = (try? c.decodeIfPresent(DwellUnit.self, forKey: .dwellUnit)) ?? d.dwellUnit
        let size = (try? c.decodeIfPresent(Double.self, forKey: .cellSize)) ?? d.cellSize
        cellSize = Self.cellSizes.contains(size) ? size : d.cellSize
        showGrid = (try? c.decodeIfPresent(Bool.self, forKey: .showGrid)) ?? d.showGrid
        tileGaps = (try? c.decodeIfPresent(Bool.self, forKey: .tileGaps)) ?? d.tileGaps
    }

    /// Stored as JSON text (UserDefaults / AppStorage).
    var stored: String { (try? String(decoding: JSONEncoder().encode(self), as: UTF8.self)) ?? "" }
    init(stored: String) {
        self = (try? JSONDecoder().decode(HeatmapStyle.self, from: Data(stored.utf8))) ?? HeatmapStyle()
    }

    static let storageKey = "rl.side.heatmapStyle"
}

// MARK: - Colours

enum HeatColors {
    /// 17 samples (0, 1/16 … 1) of each matplotlib colormap, sRGB.
    private static let tables: [String: [UInt32]] = [
        "viridis": [0x440154, 0x48186A, 0x472D7B, 0x424086, 0x3B528B, 0x33638D, 0x2C728E, 0x26828E, 0x21918C, 0x1FA088, 0x28AE80, 0x3FBC73, 0x5EC962, 0x84D44B, 0xADDC30, 0xD8E219, 0xFDE725],
        "magma": [0x000004, 0x0A0822, 0x1D1147, 0x36106B, 0x51127C, 0x6A1C81, 0x832681, 0x9C2E7F, 0xB73779, 0xD0416F, 0xE75263, 0xF56B5C, 0xFC8961, 0xFEA772, 0xFEC488, 0xFDE2A3, 0xFCFDBF],
        "inferno": [0x000004, 0x0B0724, 0x210C4A, 0x3D0965, 0x57106E, 0x71196E, 0x8A226A, 0xA32C61, 0xBC3754, 0xD24644, 0xE45A31, 0xF1731D, 0xF98E09, 0xFCAC11, 0xF9CB35, 0xF2EA69, 0xFCFFA4],
        "plasma": [0x0D0887, 0x310597, 0x4C02A1, 0x6600A7, 0x7E03A8, 0x9511A1, 0xAA2395, 0xBC3587, 0xCC4778, 0xDA5A6A, 0xE66C5C, 0xF0804E, 0xF89540, 0xFDAC33, 0xFDC527, 0xF8DF25, 0xF0F921],
        "cividis": [0x00224E, 0x002E6A, 0x1A386F, 0x32436D, 0x434E6C, 0x535A6D, 0x61656F, 0x6F7073, 0x7D7C78, 0x8C8878, 0x9B9476, 0xABA072, 0xBCAE6C, 0xCDBB63, 0xDEC958, 0xF0D846, 0xFEE838],
        "turbo": [0x30123B, 0x4040A2, 0x466BE3, 0x4294FF, 0x28BCEB, 0x18DDC2, 0x32F298, 0x6DFE62, 0xA4FC3C, 0xCDEC34, 0xEECF3A, 0xFDAC34, 0xFB7E21, 0xEB500E, 0xD02F05, 0xA91601, 0x7A0403],
        // Greys and Blues run light → dark: on the dark map background the light end is "little".
        "greys": [0x111111, 0x242424, 0x3A3A3A, 0x515151, 0x626262, 0x727272, 0x848484, 0x959595, 0xA9A9A9, 0xBDBDBD, 0xCBCBCB, 0xD9D9D9, 0xE4E4E4, 0xF0F0F0, 0xF7F7F7, 0xFBFBFB, 0xFFFFFF],
        "blues": [0x08306B, 0x084082, 0x08509B, 0x1460A8, 0x2070B4, 0x3181BD, 0x4191C6, 0x56A0CE, 0x6AAED6, 0x84BCDB, 0x9DCAE1, 0xB2D2E8, 0xC6DBEF, 0xD2E3F3, 0xDEEBF7, 0xEAF3FB, 0xF7FBFF],
        "rdbu": [0x053061, 0x175290, 0x2A71B2, 0x3F8EC0, 0x6BACD1, 0x9BC9E0, 0xC2DDEC, 0xE0ECF3, 0xF7F6F6, 0xFBE5D8, 0xFBCCB4, 0xF5AA89, 0xE48066, 0xD05548, 0xBA2832, 0x930E26, 0x67001F],
        "puor": [0x2D004B, 0x451871, 0x5F3A91, 0x7B6AA8, 0x9990BF, 0xB7B1D5, 0xCFCFE5, 0xE4E5F0, 0xF7F7F6, 0xFCE8CD, 0xFED59F, 0xFDBC6B, 0xEE9B39, 0xD97B12, 0xBD6109, 0x9E4C07, 0x7F3B08],
        "coolwarm": [0x3B4CC0, 0x4E68D8, 0x6282EA, 0x779AF7, 0x8DB0FE, 0xA3C2FE, 0xB9D0F9, 0xCCD9ED, 0xDDDCDC, 0xECD3C5, 0xF5C4AC, 0xF7B093, 0xF4987A, 0xEB7D62, 0xDD5F4B, 0xCA3B37, 0xB40426],
    ]

    struct RGB: Equatable { var r: Double; var g: Double; var b: Double }

    private static func lerp(_ table: [UInt32], _ t: Double) -> RGB {
        let x = min(1, max(0, t.isFinite ? t : 0)) * Double(table.count - 1)
        let i = min(table.count - 2, Int(x)), f = x - Double(i)
        func c(_ v: UInt32, _ shift: UInt32) -> Double { Double((v >> shift) & 0xFF) / 255 }
        let a = table[i], b = table[i + 1]
        return RGB(r: c(a, 16) + (c(b, 16) - c(a, 16)) * f, g: c(a, 8) + (c(b, 8) - c(a, 8)) * f, b: c(a, 0) + (c(b, 0) - c(a, 0)) * f)
    }

    /// The stand-alone app's teal → yellow ramp.
    private static func original(_ t: Double) -> RGB {
        let t = min(1, max(0, t))
        let r = t < 0.5 ? 0.15 - 0.08 * t : 0.11 + 1.76 * (t - 0.5)
        return RGB(r: min(1, r), g: min(1, 0.32 + 0.60 * t), b: max(0, min(1, 0.69 + 0.12 * t - 0.92 * max(0, t - 0.5))))
    }

    static func color(_ p: HeatmapStyle.Palette, _ t: Double, reversed: Bool = false) -> RGB {
        let u = reversed ? 1 - t : t
        return p == .original ? original(u) : lerp(tables[p.rawValue] ?? tables["viridis"]!, u)
    }

    /// t in -1…1 (0 = no difference).
    static func diverging(_ p: HeatmapStyle.Diverging, _ t: Double) -> RGB {
        lerp(tables[p.rawValue] ?? tables["puor"]!, (min(1, max(-1, t)) + 1) / 2)
    }
}

// MARK: - Range and scale

struct HeatRange: Equatable {
    var lo: Double
    var hi: Double
    /// Some values lie above `hi` (drawn in the top colour; the colour bar says ≥).
    var clipped: Bool

    /// Range of a sequential map (values ≥ 0). `manual` is the fixed range of this kind of map.
    static func sequential(_ values: [Double], style: HeatmapStyle, manual: HeatmapStyle.ManualRange) -> HeatRange {
        let v = values.filter { $0.isFinite }
        let top = v.max() ?? 0
        var lo = 0.0, hi: Double
        switch style.range {
        case .auto: hi = top
        case .p99: hi = percentile(v, 0.99)
        case .p95: hi = percentile(v, 0.95)
        case .manual:
            lo = manual.min.isFinite ? max(0, manual.min) : 0
            hi = manual.max.isFinite ? manual.max : top
        }
        if style.scale == .log {
            let positive = v.filter { $0 > 0 }.min() ?? 1e-3
            lo = max(lo, positive * 0.999, 1e-9)
        }
        if !(hi > lo) { hi = lo + max(1e-9, abs(lo) * 0.01 + 1e-6) }
        return HeatRange(lo: lo, hi: hi, clipped: top > hi * (1 + 1e-9))
    }

    /// Symmetric range of a difference map (−limit … +limit).
    static func diverging(_ values: [Double], style: HeatmapStyle) -> HeatRange {
        let v = values.filter { $0.isFinite }.map { abs($0) }
        let top = v.max() ?? 0
        var lim: Double
        switch style.range {
        case .auto: lim = top
        case .p99: lim = percentile(v, 0.99)
        case .p95: lim = percentile(v, 0.95)
        case .manual: lim = style.differenceLimit.isFinite && style.differenceLimit > 0 ? style.differenceLimit : top
        }
        if !(lim > 0) { lim = 1e-6 }
        return HeatRange(lo: -lim, hi: lim, clipped: top > lim * (1 + 1e-9))
    }

    /// Linear interpolation between order statistics (as numpy's default).
    static func percentile(_ values: [Double], _ q: Double) -> Double {
        let s = values.sorted()
        guard !s.isEmpty else { return 0 }
        let x = q * Double(s.count - 1)
        let i = Int(x.rounded(.down)), f = x - Double(i)
        return i + 1 < s.count ? s[i] + (s[i + 1] - s[i]) * f : s[i]
    }

    /// Position 0…1 of a value on the colour scale.
    func position(_ v: Double, scale: HeatmapStyle.Scale) -> Double {
        func tf(_ x: Double) -> Double {
            switch scale {
            case .linear: return x
            case .sqrt: return x >= 0 ? x.squareRoot() : -(-x).squareRoot()
            case .log: return log10(max(x, 1e-12))
            }
        }
        let a = tf(lo), b = tf(hi)
        guard b > a else { return 0 }
        return min(1, max(0, (tf(v) - a) / (b - a)))
    }

    /// The value at a position (colour-bar labels).
    func value(at t: Double, scale: HeatmapStyle.Scale) -> Double {
        switch scale {
        case .linear: return lo + (hi - lo) * t
        case .sqrt:
            let a = lo.squareRoot(), b = hi.squareRoot()
            let r = a + (b - a) * t
            return r * r
        case .log: return pow(10, log10(max(lo, 1e-12)) + (log10(max(hi, 1e-12)) - log10(max(lo, 1e-12))) * t)
        }
    }
}

// MARK: - Grid and pixels

/// Values on a floor grid (cell index → value), with its extent in cells.
struct HeatGrid {
    var values: [SideSpatial.Cell: Double]
    /// Extent in cells: x0 ≤ x < x1, y0 ≤ y < y1.
    var x0: Int, x1: Int, y0: Int, y1: Int
    var width: Int { max(1, x1 - x0) }
    var height: Int { max(1, y1 - y0) }

    init(values: [SideSpatial.Cell: Double], bounds: [Double]) {
        self.values = values
        x0 = Int(bounds[0]); x1 = Int(bounds[1]); y0 = Int(bounds[2]); y1 = Int(bounds[3])
    }

    /// Gaussian smoothing (σ in cells) of a grid of sums, with the weight of the occupied cells, so
    /// that a mean (speed) is smoothed as Σ sum / Σ count and a density (dwell) keeps its mass.
    /// Returns values per cell of the extent and a coverage mask (smoothed occupancy ≥ 2 % of a cell).
    static func smooth(sums: [SideSpatial.Cell: Double], counts: [SideSpatial.Cell: Double], x0: Int, x1: Int, y0: Int, y1: Int,
                       sigma: Double, mean: Bool) -> (values: [Double], mask: [Bool], width: Int, height: Int) {
        let w = max(1, x1 - x0), h = max(1, y1 - y0)
        var s = [Double](repeating: 0, count: w * h), c = s, occ = s
        for (k, v) in sums where k.x >= x0 && k.x < x1 && k.y >= y0 && k.y < y1 { s[(k.y - y0) * w + (k.x - x0)] = v }
        for (k, v) in counts where k.x >= x0 && k.x < x1 && k.y >= y0 && k.y < y1 {
            c[(k.y - y0) * w + (k.x - x0)] = v
            occ[(k.y - y0) * w + (k.x - x0)] = v > 0 ? 1 : 0
        }
        let r = max(1, Int((3 * sigma).rounded(.up)))
        let kernel = (-r...r).map { exp(-Double($0 * $0) / (2 * sigma * sigma)) }
        let norm = kernel.reduce(0, +)
        let k = kernel.map { $0 / norm }
        func blur(_ a: [Double]) -> [Double] {
            var t = [Double](repeating: 0, count: w * h), o = t
            for y in 0..<h { for x in 0..<w {
                var acc = 0.0
                for d in -r...r { let xx = x + d; if xx >= 0 && xx < w { acc += a[y * w + xx] * k[d + r] } }
                t[y * w + x] = acc
            } }
            for y in 0..<h { for x in 0..<w {
                var acc = 0.0
                for d in -r...r { let yy = y + d; if yy >= 0 && yy < h { acc += t[yy * w + x] * k[d + r] } }
                o[y * w + x] = acc
            } }
            return o
        }
        let bs = blur(s), bc = mean ? blur(c) : c, bo = blur(occ)
        var values = [Double](repeating: .nan, count: w * h), mask = [Bool](repeating: false, count: w * h)
        for i in 0..<(w * h) where bo[i] >= 0.02 {
            mask[i] = true
            values[i] = mean ? (bc[i] > 1e-12 ? bs[i] / bc[i] : .nan) : bs[i]
            if !values[i].isFinite { mask[i] = false }
        }
        return (values, mask, w, h)
    }
}

enum HeatmapRenderer {
    /// RGBA pixels (premultiplied, top row first; y grows away from the camera = up in the image).
    /// Cells: `pixelsPerCell` pixels per cell, with a 1-pixel gap when `tileGaps`. Smoothed: the
    /// smoothed grid sampled bilinearly. Empty cells are transparent.
    static func pixels(values: [Double], mask: [Bool], width w: Int, height h: Int, style: HeatmapStyle, range: HeatRange,
                       divergingMap: Bool, pixelsPerCell k: Int, smoothed: Bool) -> (bytes: [UInt8], width: Int, height: Int) {
        let pw = max(1, w * k), ph = max(1, h * k)
        var out = [UInt8](repeating: 0, count: pw * ph * 4)
        func rgb(_ v: Double) -> HeatColors.RGB {
            if divergingMap {
                let t = range.hi > 0 ? v / range.hi : 0
                return HeatColors.diverging(style.diverging, t)
            }
            return HeatColors.color(style.palette, range.position(v, scale: style.scale), reversed: style.reversed)
        }
        func put(_ px: Int, _ py: Int, _ c: HeatColors.RGB, _ a: Double) {
            let i = (py * pw + px) * 4
            out[i] = UInt8(max(0, min(255, (c.r * a * 255).rounded())))
            out[i + 1] = UInt8(max(0, min(255, (c.g * a * 255).rounded())))
            out[i + 2] = UInt8(max(0, min(255, (c.b * a * 255).rounded())))
            out[i + 3] = UInt8(max(0, min(255, (a * 255).rounded())))
        }
        if !smoothed {
            let gap = style.tileGaps && k >= 4 ? 1 : 0
            for cy in 0..<h { for cx in 0..<w {
                let i = cy * w + cx
                guard mask[i], values[i].isFinite else { continue }
                let c = rgb(values[i])
                let top = (h - 1 - cy) * k
                for py in (top + gap)..<(top + k) { for px in (cx * k + gap)..<(cx * k + k) { put(px, py, c, 1) } }
            } }
            return (out, pw, ph)
        }
        // Bilinear between cell centres; alpha fades at the edge of the visited area.
        func at(_ x: Int, _ y: Int) -> (Double, Bool) {
            let cx = min(w - 1, max(0, x)), cy = min(h - 1, max(0, y))
            let i = cy * w + cx
            return (values[i], mask[i])
        }
        for py in 0..<ph { for px in 0..<pw {
            let fx = (Double(px) + 0.5) / Double(k) - 0.5
            let fy = Double(h) - (Double(py) + 0.5) / Double(k) - 0.5
            let x0 = Int(fx.rounded(.down)), y0 = Int(fy.rounded(.down))
            let tx = fx - Double(x0), ty = fy - Double(y0)
            var acc = 0.0, wsum = 0.0, cover = 0.0
            for (dx, dy, wt) in [(0, 0, (1 - tx) * (1 - ty)), (1, 0, tx * (1 - ty)), (0, 1, (1 - tx) * ty), (1, 1, tx * ty)] {
                let (v, ok) = at(x0 + dx, y0 + dy)
                if ok && v.isFinite { acc += v * wt; wsum += wt; cover += wt }
            }
            guard wsum > 1e-9 else { continue }
            put(px, py, rgb(acc / wsum), min(1, cover * 1.6))
        } }
        return (out, pw, ph)
    }

    /// Colour-bar samples (n colours from the bottom of the range to the top).
    static func bar(style: HeatmapStyle, divergingMap: Bool, samples n: Int = 32) -> [HeatColors.RGB] {
        (0..<n).map { i in
            let t = Double(i) / Double(max(1, n - 1))
            return divergingMap ? HeatColors.diverging(style.diverging, 2 * t - 1) : HeatColors.color(style.palette, t, reversed: style.reversed)
        }
    }

    /// Short number for colour-bar labels.
    static func label(_ v: Double) -> String {
        let a = abs(v)
        if a == 0 { return "0" }
        if a >= 100 { return String(format: "%.0f", v) }
        if a >= 10 { return String(format: "%.1f", v) }
        if a >= 1 { return String(format: "%.2f", v) }
        return String(format: "%.3g", v)
    }
}

// MARK: - Side-view floor maps

/// One drawable map: per-cell values on the extent, their colour range and unit.
struct SideMapLayer {
    enum Metric: Int, CaseIterable, Identifiable {
        case path, dwell, speed
        var id: Int { rawValue }
        var title: String {
            switch self {
            case .path: return L("Path", "轨迹")
            case .dwell: return L("Dwell", "停留时间")
            case .speed: return L("Mean speed", "平均速度")
            }
        }
    }

    var values: [Double]
    var mask: [Bool]
    var width: Int
    var height: Int
    /// Cell index of the bottom-left cell.
    var x0: Int
    var y0: Int
    var cellSize: Double
    var range: HeatRange
    var unit: String
    var diverging: Bool
    var smoothed: Bool

    /// Dwell or mean speed of a selection on the given extent (in cells of `style.cellSize`).
    static func make(_ slice: SideSpatial.Slice, metric: Metric, style: HeatmapStyle, fps: Double, bounds b: [Double]) -> SideMapLayer {
        let x0 = Int(b[0]), x1 = Int(b[1]), y0 = Int(b[2]), y1 = Int(b[3])
        let w = max(1, x1 - x0), h = max(1, y1 - y0)
        let total = max(1e-12, slice.seconds)
        var sums: [SideSpatial.Cell: Double] = [:], counts: [SideSpatial.Cell: Double] = [:]
        for (k, v) in slice.cells {
            if metric == .speed {
                guard v.speedSeconds > 0 else { continue }
                sums[k] = v.speedSum; counts[k] = v.speedSeconds
            } else {
                sums[k] = style.dwellUnit == .percent ? 100 * v.seconds / total : v.seconds
                counts[k] = v.seconds
            }
        }
        let smoothed = style.render == .smooth
        var values = [Double](repeating: .nan, count: w * h), mask = [Bool](repeating: false, count: w * h)
        if smoothed {
            let s = HeatGrid.smooth(sums: sums, counts: counts, x0: x0, x1: x1, y0: y0, y1: y1, sigma: style.smoothing, mean: metric == .speed)
            values = s.values; mask = s.mask
        } else {
            for (k, c) in counts where k.x >= x0 && k.x < x1 && k.y >= y0 && k.y < y1 && c > 0 {
                let i = (k.y - y0) * w + (k.x - x0)
                values[i] = metric == .speed ? (sums[k] ?? 0) / c : (sums[k] ?? 0)
                mask[i] = true
            }
        }
        let shown = zip(values, mask).filter { $0.1 }.map(\.0)
        let manual = metric == .speed ? style.speedRange : style.dwellRange
        return SideMapLayer(values: values, mask: mask, width: w, height: h, x0: x0, y0: y0, cellSize: style.cellSize,
                            range: HeatRange.sequential(shown, style: style, manual: manual),
                            unit: metric == .speed ? "BL/s" : style.dwellUnit.unit, diverging: false, smoothed: smoothed)
    }

    /// The same layer with another colour range (shared by several maps).
    func with(range r: HeatRange) -> SideMapLayer { var c = self; c.range = r; return c }

    /// Value of a cell (nil = not visited), for read-outs.
    func value(at cell: SideSpatial.Cell) -> Double? {
        let x = cell.x - x0, y = cell.y - y0
        guard x >= 0, x < width, y >= 0, y < height else { return nil }
        let i = y * width + x
        return mask[i] && values[i].isFinite ? values[i] : nil
    }

    func pixels(style: HeatmapStyle, pixelsPerCell k: Int) -> (bytes: [UInt8], width: Int, height: Int) {
        HeatmapRenderer.pixels(values: values, mask: mask, width: width, height: height, style: style, range: range,
                               divergingMap: diverging, pixelsPerCell: smoothed ? max(2, k / 2) : k, smoothed: smoothed)
    }
}
