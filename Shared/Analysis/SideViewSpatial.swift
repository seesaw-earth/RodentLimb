// SideViewSpatial.swift — the spatial views of the open-field side view (port of the stand-alone
// side-view app 1.5.0's SpatialStudy): every analysed frame as a floor position, nose and paw
// heights, the short gaps that may be bridged for display, the per-signal tracking support, and
// floor grids for the path, dwell-time and mean-speed maps.
//
// Display only: nothing here changes a label, a measure or the 3D skeleton. Positions are the
// midpoint of the neck and the tail base on the floor (body lengths, camera frame: X right, Y away
// from the camera). Maps leave out unscored and fully interpolated frames. Same numbers as the
// original (reference video: 1,798 mapped frames in 139 cells of 0.25 BL, 3 short bridges).

import Foundation

struct SideSpatial: @unchecked Sendable {
    /// One analysed frame.
    struct Sample {
        /// Seconds the frame lasts (1 / fps at a constant rate, else its own duration; 1.5.1).
        var duration: Double
        /// Analysed label (0–7, 8 = unscored).
        var label: Int
        /// 0 all eight points, 1 an optional point missing, 2 interpolated.
        var quality: Int
        /// Floor position of the trunk (neck–tail-base midpoint), body lengths.
        var x: Double
        var y: Double
        /// Nose, mm.
        var nose: (x: Double, y: Double, z: Double)
        var noseSeen: Bool
        var leftSeen: Bool
        var rightSeen: Bool
        /// The reviewer marked the frame unscored.
        var manualGap: Bool
        var neck: Double?
        var speed: Double?
        var angle: Double?
        /// Forepaw heights above the hind-paw floor, body lengths.
        var left: Double?
        var right: Double?
        var usable: Bool { quality != 2 && (0..<8).contains(label) }
    }

    /// A gap of interpolated frames between two usable frames that may be drawn as a dashed
    /// estimate: ≤ 100 ms missing, ≤ 0.5 BL travelled, no step faster than 6 BL/s, no reviewer gap.
    struct ShortGap: Equatable {
        var before: Int
        var after: Int
        var missing: Int { after - before - 1 }

        static func find(_ p: [Sample], fps: Double) -> [ShortGap] {
            var gaps: [ShortGap] = []
            var i = 0
            while i < p.count {
                if p[i].quality != 2 { i += 1; continue }
                let a = i - 1
                while i < p.count && p[i].quality == 2 { i += 1 }
                let b = i
                guard a >= 0, b < p.count, p[a].usable, p[b].usable,
                      p[(a + 1)..<b].reduce(0.0, { $0 + $1.duration }) <= 0.100000001 else { continue }
                var length = 0.0
                for j in (a + 1)...b {
                    let step = hypot(p[j].x - p[j - 1].x, p[j].y - p[j - 1].y)
                    if p[j].manualGap || step / p[j - 1].duration > 6.0 { length = .infinity; break }
                    length += step
                }
                if length <= 0.5 { gaps.append(ShortGap(before: a, after: b)) }
            }
            return gaps
        }

        /// The whole bridge carries this label (or any label when `filter` < 0).
        func matches(_ p: [Sample], filter: Int) -> Bool {
            filter < 0 || (before...after).allSatisfy { p[$0].label == filter }
        }
    }

    /// One curve: values and, per frame, 0 = tracking support, 1 = short estimate, 2 = other estimate.
    /// Values are never altered; every height, supported or not, comes from the 3D reconstruction.
    struct Signal {
        var values: [Double?]
        var kind: [UInt8]

        /// index: 0 neck height, 1 left forepaw, 2 trunk speed, 3 head–spine angle, 4 right forepaw.
        init(index: Int, frames: [Sample], fps: Double, accepted: Set<Int>) {
            let v: [Double?] = frames.map { f in
                switch index {
                case 0: return f.neck
                case 1: return f.left
                case 2: return f.speed
                case 3: return f.angle
                default: return f.right
                }
            }
            var status: [UInt8] = frames.map { f in
                let seen: Bool
                switch index {
                case 1: seen = f.leftSeen
                case 4: seen = f.rightSeen
                case 3: seen = f.noseSeen
                default: seen = true
                }
                return f.quality != 2 && seen ? 0 : 2
            }
            var i = 0
            while i < frames.count {
                if status[i] == 0 { i += 1; continue }
                let a = i - 1
                while i < frames.count && status[i] == 2 { i += 1 }
                let b = i
                guard a >= 0, b < frames.count, frames[(a + 1)..<b].reduce(0.0, { $0 + $1.duration }) <= 0.150000001 else { continue }
                let valid = (a...b).allSatisfy { j in
                    guard let value = v[j], value.isFinite, !frames[j].manualGap else { return false }
                    return frames[j].quality != 2 || accepted.contains(j)
                }
                if !valid { continue }
                if index == 1 || index == 4 {
                    let span = v[a...b].compactMap { $0 }
                    guard let low = span.min(), let high = span.max(), high - low <= 0.5 else { continue }
                }
                for j in (a + 1)..<b { status[j] = 1 }
            }
            values = v
            kind = status
        }
    }

    /// One floor cell (index = floor(position / cell size)).
    struct Cell: Hashable, Comparable {
        var x: Int
        var y: Int
        static func < (a: Cell, b: Cell) -> Bool { a.y == b.y ? a.x < b.x : a.y < b.y }
    }

    struct CellValues {
        var count = 0
        /// Seconds in the cell (sum of the frames' durations).
        var seconds = 0.0
        /// Frames and seconds with a speed, and the duration-weighted sum of those speeds.
        var speeds = 0
        var speedSeconds = 0.0
        var speedSum = 0.0
        /// First frame that entered the cell.
        var first = -1
        /// Time-weighted mean speed (BL/s).
        var mean: Double? { speedSeconds > 0 ? speedSum / speedSeconds : nil }
    }

    /// The usable frames of one selection on a grid.
    struct Slice {
        var cellSize: Double
        var cells: [Cell: CellValues] = [:]
        var indices: [Int] = []
        /// Seconds of the selection, and the most seconds in one cell.
        var seconds = 0.0
        var maxSeconds = 0.0
        var maxSpeed = 0.0

        init(_ samples: [Sample], filter: Int, cellSize: Double = 0.25, frames range: Range<Int>? = nil) {
            self.cellSize = cellSize
            let r = range.map { $0.clamped(to: 0..<samples.count) } ?? 0..<samples.count
            for i in r {
                let f = samples[i]
                guard f.usable && (filter < 0 || filter == f.label) else { continue }
                indices.append(i)
                let c = SideSpatial.cell(f, size: cellSize)
                var v = cells[c] ?? CellValues()
                if v.first < 0 { v.first = i }
                v.count += 1
                v.seconds += f.duration
                if let sp = f.speed, sp.isFinite { v.speeds += 1; v.speedSeconds += f.duration; v.speedSum += sp * f.duration }
                cells[c] = v
            }
            for v in cells.values {
                seconds += v.seconds
                maxSeconds = max(maxSeconds, v.seconds)
                maxSpeed = max(maxSpeed, v.mean ?? 0)
            }
        }
    }

    static func cell(_ f: Sample, size: Double) -> Cell {
        Cell(x: Int((f.x / size).rounded(.down)), y: Int((f.y / size).rounded(.down)))
    }

    let frames: [Sample]
    let fps: Double
    let bl: Double
    let z0: Double
    /// Floor grid spacing (mm) of the 3D view.
    let grid: Double
    /// World floor limits (mm): x0, x1, y0, y1.
    let bounds: [Double]
    let top: Double
    let bottom: Double
    /// Map limits in 0.25-BL cells: x0, x1, y0, y1.
    let mapBounds: [Double]
    /// Elevation (degrees) of the camera seen from the trunk: the "Camera" preset of the 3D view.
    let cameraPitch: Double
    /// Upper limits of the curves: neck, forepaws, speed, angle.
    let scales: [Double]
    let gaps: [ShortGap]
    let signals: [Signal]
    /// First frame of every stretch in which any curve lacks tracking support.
    let gapStarts: [Int]
    let all: Slice
    let nominal: Bool
    /// The 3D skeleton per frame (14 joints × x, y, z mm) and the analysis window (frames).
    let xyz: [[Float]]
    let window: Range<Int>
    /// Track time (s) of every analysed frame, for the player.
    let times: [Double]

    /// The analysed frame shown at a track time (the last frame that has started).
    func frame(at t0: Double) -> Int {
        guard !times.isEmpty, t0.isFinite else { return 0 }
        let t = t0 + 0.001
        if t <= times[0] { return 0 }
        var lo = 0, hi = times.count - 1
        if t >= times[hi] { return hi }
        while lo < hi {
            let mid = (lo + hi + 1) / 2
            if times[mid] <= t { lo = mid } else { hi = mid - 1 }
        }
        return lo
    }

    func time(of frame: Int) -> Double {
        guard !times.isEmpty else { return 0 }
        return times[max(0, min(times.count - 1, frame))]
    }

    enum Failure: LocalizedError {
        case no3D
        var errorDescription: String? { "No usable 3D coordinates." }
    }

    /// From a side-view computation (the analysed labels after review and human labels).
    static func make(_ c: SideViewAnalyzer.Computation) throws -> SideSpatial {
        let lifted = c.lifted, cal = lifted.calibration
        let n = lifted.n, labels = c.report.track.labels
        guard n > 0, labels.count == n, cal.bl.isFinite, cal.bl > 0, cal.k > 0, lifted.fps > 0 else { throw Failure.no3D }
        let bl = cal.bl
        var frames: [Sample] = []
        frames.reserveCapacity(n)
        var depths: [Double] = []
        var minX = Double.infinity, maxX = -Double.infinity, minY = Double.infinity, maxY = -Double.infinity
        var top = 1.5 * bl, bottom = -0.1 * bl
        var maxNeck = 1.2, maxPaw = 1.2, maxSpeed = 1.0
        func opt(_ v: Double) -> Double? { v.isFinite ? v : nil }
        for i in 0..<n {
            let f = lifted.frames[i]
            let q = lifted.xyz[i].map(Double.init)
            guard q.count == 42 else { throw Failure.no3D }
            let quality = f.quality
            let pts = i < c.points.count ? c.points[i] : []
            func seen(_ j: Int) -> Bool { quality != 2 && j < pts.count && pts[j] != nil }
            let duration = c.clock.map { $0[i + 1] - $0[i] } ?? 1 / lifted.fps
            let s = Sample(duration: duration, label: labels[i], quality: quality,
                           x: (q[9] + q[27]) / (2 * bl), y: (q[10] + q[28]) / (2 * bl),
                           nose: (q[0], q[1], q[2]), noseSeen: seen(0), leftSeen: seen(3), rightSeen: seen(4),
                           manualGap: f.human == .unscored,
                           neck: opt(f.neck), speed: opt(f.speed), angle: opt(f.angle),
                           left: (q[32] - cal.z0) / bl, right: (q[35] - cal.z0) / bl)
            frames.append(s)
            if quality != 2 {
                depths.append(q[28])
                for j in 0..<14 {
                    minX = min(minX, q[j * 3]); maxX = max(maxX, q[j * 3])
                    minY = min(minY, q[j * 3 + 1]); maxY = max(maxY, q[j * 3 + 1])
                    top = max(top, q[j * 3 + 2]); bottom = min(bottom, q[j * 3 + 2])
                }
            }
            maxNeck = max(maxNeck, s.neck ?? 0)
            maxPaw = max(maxPaw, max(s.left ?? 0, s.right ?? 0))
            maxSpeed = max(maxSpeed, s.speed ?? 0)
        }
        guard !depths.isEmpty else { throw Failure.no3D }
        depths.sort()
        let depth = (depths[depths.count / 2] + depths[(depths.count - 1) / 2]) / 2
        let pitch = atan2(cal.scale / cal.k, max(0.001, depth)) * 180 / Double.pi
        let step = 50.0
        let world = [(minX / step).rounded(.down) * step - step, (maxX / step).rounded(.up) * step + step,
                     (minY / step).rounded(.down) * step - step, (maxY / step).rounded(.up) * step + step]
        let all = Slice(frames, filter: -1)
        let xs = all.cells.keys.map { Double($0.x) }, ys = all.cells.keys.map { Double($0.y) }
        let map = [(xs.min() ?? 0) - 1, (xs.max() ?? 0) + 2, (ys.min() ?? 0) - 1, (ys.max() ?? 0) + 2]
        let scales = [(maxNeck * 2).rounded(.up) / 2, (maxPaw * 2).rounded(.up) / 2, maxSpeed.rounded(.up), 180.0]
        let gaps = ShortGap.find(frames, fps: lifted.fps)
        var accepted = Set<Int>()
        for g in gaps where g.after > g.before + 1 { for j in (g.before + 1)..<g.after { accepted.insert(j) } }
        let signals = (0..<5).map { Signal(index: $0, frames: frames, fps: lifted.fps, accepted: accepted) }
        var starts: [Int] = []
        for i in 0..<n {
            let missing = signals.contains { $0.kind[i] != 0 }
            if missing && (i == 0 || signals.allSatisfy { $0.kind[i - 1] == 0 }) { starts.append(i) }
        }
        let w = max(0, min(n, c.report.i0))..<max(0, min(n, c.report.end))
        return SideSpatial(frames: frames, fps: lifted.fps, bl: bl, z0: cal.z0, grid: step, bounds: world, top: top, bottom: bottom,
                           mapBounds: map, cameraPitch: pitch, scales: scales, gaps: gaps, signals: signals, gapStarts: starts,
                           all: all, nominal: cal.nominalScale, xyz: lifted.xyz, window: w.lowerBound <= w.upperBound ? w : 0..<n,
                           times: c.times.count == n ? c.times : (0..<n).map { Double($0) / lifted.fps })
    }

    /// Map limits for another cell size (in cells of that size), with a one-cell margin.
    func mapBounds(cellSize: Double) -> [Double] {
        let s = Slice(frames, filter: -1, cellSize: cellSize)
        let xs = s.cells.keys.map { Double($0.x) }, ys = s.cells.keys.map { Double($0.y) }
        return [(xs.min() ?? 0) - 1, (xs.max() ?? 0) + 2, (ys.min() ?? 0) - 1, (ys.max() ?? 0) + 2]
    }

    /// spatial_cells.csv of the original: occupied 0.25-BL cells per behavior, whole video.
    func cellsCSV(id: String) -> String {
        var out = "recording_id,analyzed_label,x_min_BL,x_max_BL,y_min_BL,y_max_BL,frames,dwell_s,speed_frames,mean_speed_BLps,first_frame\n"
        for label in 0..<8 {
            let slice = Slice(frames, filter: label)
            let name = SideLabel.names[label]
            for key in slice.cells.keys.sorted() {
                guard let v = slice.cells[key] else { continue }
                let x = Double(key.x) / 4, y = Double(key.y) / 4
                let parts = [Exporter.csvField(id), name, String(x), String(x + 0.25), String(y), String(y + 0.25),
                             String(v.count), String(v.seconds), String(v.speeds), v.mean.map { String($0) } ?? "", String(v.first)]
                out += parts.joined(separator: ",") + "\n"
            }
        }
        return out
    }
}

// MARK: - Occupancy kept with the result (group maps)

/// Where the mouse was during the analysis window: usable frames per 0.25-BL floor cell and
/// analysed label, with their speeds. Small enough to keep in result.json, so group maps need no
/// pose files. Coarser cells (0.5, 1 BL) are sums of these.
struct SideOccupancy: Codable, Equatable {
    struct Cell: Codable, Equatable {
        var x: Int
        var y: Int
        /// Analysed label 0–7.
        var l: Int
        /// Frames and seconds; seconds with a speed and the duration-weighted sum of those speeds.
        var n: Int
        var t: Double
        var ts: Double
        var ss: Double
    }

    static let cellSize = 0.25
    var cells: [Cell]
    /// Usable frames and seconds in the window (seconds = the denominator of dwell %).
    var frames: Int
    var seconds: Double
    var fps: Double

    static func make(_ c: SideViewAnalyzer.Computation) -> SideOccupancy? {
        let lifted = c.lifted, bl = lifted.calibration.bl, labels = c.report.track.labels
        guard bl.isFinite, bl > 0, labels.count == lifted.n, lifted.fps > 0 else { return nil }
        struct Key: Hashable { var x: Int; var y: Int; var l: Int }
        var acc: [Key: Cell] = [:]
        var frames = 0, seconds = 0.0
        for i in max(0, c.report.i0)..<min(lifted.n, max(c.report.i0, c.report.end)) {
            let f = lifted.frames[i], l = labels[i]
            guard f.quality != 2, (0..<8).contains(l) else { continue }
            let q = lifted.xyz[i]
            let x = (Double(q[9]) + Double(q[27])) / (2 * bl), y = (Double(q[10]) + Double(q[28])) / (2 * bl)
            guard x.isFinite, y.isFinite else { continue }
            let key = Key(x: Int((x * 4).rounded(.down)), y: Int((y * 4).rounded(.down)), l: l)
            let d = c.clock.map { $0[i + 1] - $0[i] } ?? 1 / lifted.fps
            var cell = acc[key] ?? Cell(x: key.x, y: key.y, l: l, n: 0, t: 0, ts: 0, ss: 0)
            cell.n += 1
            cell.t += d
            if f.speed.isFinite { cell.ts += d; cell.ss += f.speed * d }
            acc[key] = cell
            frames += 1
            seconds += d
        }
        let cells = acc.values.sorted { ($0.l, $0.y, $0.x) < ($1.l, $1.y, $1.x) }
        return SideOccupancy(cells: cells, frames: frames, seconds: seconds, fps: lifted.fps)
    }

    /// Seconds, seconds with a speed and the weighted speed sum per cell of `size` BL (0.25, 0.5 or
    /// 1), for one label or all (filter < 0).
    func grid(filter: Int, size: Double) -> [SideSpatial.Cell: (t: Double, ts: Double, ss: Double)] {
        let m = max(1, Int((size / Self.cellSize).rounded()))
        var out: [SideSpatial.Cell: (t: Double, ts: Double, ss: Double)] = [:]
        for c in cells where filter < 0 || c.l == filter {
            let k = SideSpatial.Cell(x: Int((Double(c.x) / Double(m)).rounded(.down)), y: Int((Double(c.y) / Double(m)).rounded(.down)))
            let v = out[k] ?? (0, 0, 0)
            out[k] = (v.t + c.t, v.ts + c.ts, v.ss + c.ss)
        }
        return out
    }

    /// Usable seconds of one label (or all).
    func total(filter: Int) -> Double { filter < 0 ? seconds : cells.filter { $0.l == filter }.reduce(0) { $0 + $1.t } }
}
