// SideViewReport.swift — the statistics of the open-field side-view task: label runs, rearing and
// grooming episodes, the measures of a time window, time bins and transitions.
//
// A port of the original report.js (RodentLimb · Open Field · Side View 1.4.2): zero-based, half-open
// timing; every bout is a single run of one label; an episode cut by the start of the window or of
// the video adds its duration but no onset; a latency is reported only when the onset was seen
// (otherwise its status says why: ongoing at the start, onset not visible, a gap before the onset,
// or no onset before the end).

import Foundation

enum SideViewReport {
    struct Bout: Codable, Equatable {
        var s: Int
        var e: Int
        var l: Int
        var prev: Int?
        var next: Int?
        var startKnown: Bool
        var endKnown: Bool
    }

    struct Track {
        /// Analyzed label per frame (reviewer label, else automatic; unscored = 8).
        var labels: [Int]
        var bouts: [Bout]
        /// Grooming episodes (face and body grooming together).
        var episodes: [Bout]
        var rears: [Bout]
        var hasQuality: Bool
    }

    /// The measures of one window. Optional = null in the original (not measurable).
    struct Stats: Codable, Equatable {
        var start_s: Double
        var end_exclusive_s: Double
        var observed_s: Double
        var scored_s: Double
        var interpolated_s: Double?
        var unscored_s: Double
        var rear_s: Double
        var rear_pct: Double?
        var rear_overlapping: Int
        var rear_onsets: Int
        var rear_onsets_min: Double?
        var rear_latency_s: Double?
        var rear_latency_status: String
        var high_neck_rear_s: Double?
        var neck_measurable_rear_s: Double
        var grooming_s: Double
        var grooming_pct: Double?
        var grooming_overlapping: Int
        var grooming_onsets: Int
        var grooming_latency_s: Double?
        var grooming_latency_status: String
        var face_s: Double
        var body_s: Double
        var body_latency_s: Double?
        var body_latency_status: String
        var face_to_body: Int
        var body_to_face: Int
        var walking_s: Double
        var walking_pct: Double?
        var walking_onsets: Int
        var turning_s: Double
        var turning_pct: Double?
        var turning_onsets: Int
        var walk_or_turn_pct: Double?
        var mean_trunk_speed_BLps: Double?
        var walking_speed_BLps: Double?
        var speed_measurable_s: Double
        var mean_abs_turn_degps: Double?
        var sniffing_residual_s: Double
        var immobility_exploratory_s: Double
        var edge_sniffing_s: Double
        var relative_start_s: Double = 0
        var relative_end_s: Double = 0
        var phase: String? = nil
    }

    struct Extras: Codable, Equatable {
        var complete_rears: Int
        var median_complete_rear_s: Double?
        var turn_rear_turn: Int
        var median_complete_peak_neck_BL: Double?
    }

    struct Result {
        var track: Track
        var i0: Int
        var start: Int
        var end: Int
        var baseline: Stats?
        var window: Stats
        var bins: [Stats]
        /// transitions[from][to], 8 × 8 (unscored excluded).
        var transitions: [[Int]]
        var extras: Extras
    }

    static func groom(_ l: Int?) -> Bool { l == 1 || l == 2 }

    /// The time axis of the analysed frames (1.5.1): constant rate (`clock` nil, frame i at i / fps)
    /// or the source timestamps (`clock` = start of every frame from the first one, plus the end of
    /// the last; frame i lasts clock[i + 1] − clock[i]).
    struct Timing {
        var n: Int
        var fps: Double
        var clock: [Double]?
        /// secondsAt
        func at(_ i: Int) -> Double { clock.map { $0[i] } ?? Double(i) / fps }
        /// span
        func span(_ a: Int, _ b: Int) -> Double { clock.map { $0[b] - $0[a] } ?? Double(b - a) / fps }
        /// nearestBoundary: the frame boundary nearest to `t` (ties to the later one).
        func nearestBoundary(_ t: Double) -> Int {
            guard let clock else { return Swift.min(Swift.max(Int(JS.round(t * fps)), 0), n) }
            var lo = 0, hi = n
            while lo < hi {
                let m = (lo + hi) >> 1
                if clock[m] < t { lo = m + 1 } else { hi = m }
            }
            return lo > 0 && t - clock[lo - 1] < clock[lo] - t ? lo - 1 : lo
        }
        /// Duration weight of frame i in mean-frame units (1 at a constant rate).
        func weight(_ i: Int) -> Double { clock == nil ? 1 : span(i, i + 1) * fps }
        var duration: Double { clock?.last ?? Double(n) / fps }
    }

    static func makeTrack(_ frames: [SideViewEngine.Frame], exclude: Bool) -> Track {
        let labels = frames.map { f -> Int in
            if exclude && f.quality == 2 { return 8 }
            return (f.human ?? f.auto).rawValue
        }
        func withNeighbors(_ a: [SideViewEngine.Run]) -> [Bout] {
            a.map { r in
                Bout(s: r.s, e: r.e, l: r.l,
                     prev: r.s > 0 ? labels[r.s - 1] : nil,
                     next: r.e < labels.count ? labels[r.e] : nil,
                     startKnown: r.s > 0 && labels[r.s - 1] != 8,
                     endKnown: r.e < labels.count && labels[r.e] != 8)
            }
        }
        let bouts = withNeighbors(SideViewEngine.runs(labels))
        let episodes = withNeighbors(SideViewEngine.regions(labels) { groom($0) })
        let rears = withNeighbors(SideViewEngine.regions(labels) { $0 == 0 })
        return Track(labels: labels, bouts: bouts, episodes: episodes, rears: rears,
                     hasQuality: frames.allSatisfy { (0...2).contains($0.quality) })
    }

    static func windowStats(_ frames: [SideViewEngine.Frame], fps: Double, clock: [Double]? = nil, track: Track, _ s: Int, _ e: Int) -> Stats {
        let labels = track.labels
        let time = Timing(n: frames.count, fps: fps, clock: clock)
        // Durations in mean-frame units (1.5.1); event counts stay integers.
        var counts = [Double](repeating: 0, count: 9), starts = [Int](repeating: 0, count: 9)
        var n = 0.0, ns = 0.0, nw = 0.0, nt = 0.0, full = 0.0, nh = 0.0, interp = 0.0, ftb = 0, btf = 0
        var vs = 0.0, vw = 0.0, angle = 0.0
        var rearObserved = 0, groomObserved = 0, rearStarts = 0, groomStarts = 0
        var firstGroom: Int?, firstRear: Int?, firstBody: Int?
        if s < e {
            for i in s..<e {
                let l = labels[i]
                let prev: Int? = i > 0 ? labels[i - 1] : nil
                let r = frames[i]
                let known = i > 0 && prev != 8
                let changed = l != prev
                let w = time.weight(i)
                if r.quality == 2 { interp += w }
                counts[l] += w
                if l == 8 { continue }
                n += w
                if r.speed.isFinite { vs += r.speed * w; ns += w; if l == 4 { vw += r.speed * w; nw += w } }
                if r.turn.isFinite { nt += w; angle += Swift.abs(r.turn) * w }
                if l == 0 && r.neck.isFinite { nh += w; if r.neck > 0.8 { full += w } }
                if i > s && l == 1 && prev == 2 { ftb += 1 }
                if i > s && l == 2 && prev == 1 { btf += 1 }
                if l == 0 && (i == s || changed) { rearObserved += 1 }
                if groom(l) && (i == s || !groom(prev)) { groomObserved += 1 }
                if !known || !changed { continue }
                starts[l] += 1
                if l == 0 { rearStarts += 1; if firstRear == nil { firstRear = i } }
                if l == 1 && firstBody == nil { firstBody = i }
                if groom(l) && !groom(prev) { groomStarts += 1; if firstGroom == nil { firstGroom = i } }
            }
        }
        func pct(_ c: Double) -> Double? { n != 0 ? c * 100 / n : nil }
        func latency(_ test: (Int?) -> Bool, _ first: Int?) -> (Double?, String) {
            if n == 0 { return (nil, "no_scored_data") }
            if test(labels[s]) && first != s {
                return (nil, s > 0 && test(labels[s - 1]) ? "ongoing" : "onset_unknown")
            }
            let stop = first ?? e
            if s < stop { for i in s..<stop where labels[i] == 8 { return (nil, "gap_before_onset") } }
            guard let first else { return (nil, "right_censored") }
            return (time.span(s, first), "observed")
        }
        let (gl, gs) = latency({ groom($0) }, firstGroom)
        let (rl, rs) = latency({ $0 == 0 }, firstRear)
        let (bl, bs) = latency({ $0 == 1 }, firstBody)
        return Stats(
            start_s: time.at(s), end_exclusive_s: time.at(e), observed_s: time.span(s, e),
            scored_s: n / fps, interpolated_s: track.hasQuality ? interp / fps : nil,
            unscored_s: counts[8] / fps,
            rear_s: counts[0] / fps, rear_pct: pct(counts[0]), rear_overlapping: rearObserved, rear_onsets: rearStarts,
            rear_onsets_min: n != 0 ? Double(rearStarts) * 60 * fps / n : nil, rear_latency_s: rl, rear_latency_status: rs,
            high_neck_rear_s: nh != 0 ? full / fps : nil, neck_measurable_rear_s: nh / fps,
            grooming_s: (counts[1] + counts[2]) / fps, grooming_pct: pct(counts[1] + counts[2]),
            grooming_overlapping: groomObserved, grooming_onsets: groomStarts, grooming_latency_s: gl, grooming_latency_status: gs,
            face_s: counts[2] / fps, body_s: counts[1] / fps, body_latency_s: bl, body_latency_status: bs,
            face_to_body: ftb, body_to_face: btf,
            walking_s: counts[4] / fps, walking_pct: pct(counts[4]), walking_onsets: starts[4],
            turning_s: counts[3] / fps, turning_pct: pct(counts[3]), turning_onsets: starts[3],
            walk_or_turn_pct: pct(counts[4] + counts[3]), mean_trunk_speed_BLps: ns != 0 ? vs / ns : nil,
            walking_speed_BLps: nw != 0 ? vw / nw : nil, speed_measurable_s: ns / fps,
            mean_abs_turn_degps: nt != 0 ? angle / nt : nil,
            sniffing_residual_s: counts[7] / fps, immobility_exploratory_s: counts[6] / fps,
            edge_sniffing_s: counts[5] / fps)
    }

    enum ReportError: LocalizedError {
        case bin, window, empty
        var errorDescription: String? {
            switch self {
            case .bin: return "Check bin width."
            case .window: return "The analysis window must fall inside this recording."
            case .empty: return "No frames within this time window."
            }
        }
    }

    /// `t0` = start of the analysed window (nil = whole video); `post` = its length (nil = to the
    /// end). Frames before t0 are reported as a baseline window and as "pre" bins.
    static func report(_ frames: [SideViewEngine.Frame], fps: Double, clock: [Double]? = nil, t0: Double?, pre: Double? = nil, post: Double?,
                       bin: Double, exclude: Bool) throws -> Result {
        let n = frames.count
        let time = Timing(n: n, fps: fps, clock: clock)
        func bound(_ t: Double) -> Int {
            clock != nil ? time.nearestBoundary(t) : Swift.min(Swift.max(Int(Foundation.ceil(t * fps - 1e-8)), 0), n)
        }
        guard bin.isFinite, bin > 0, bin * fps >= 1 else { throw ReportError.bin }
        if let t0, !t0.isFinite || t0 < 0 || bound(t0) >= n { throw ReportError.window }
        for v in [pre, post] { if let v, !v.isFinite || v <= 0 { throw ReportError.window } }
        let pivot = t0 ?? 0
        let i0 = bound(pivot)
        let start = t0 == nil ? 0 : bound(pivot - (pre ?? pivot))
        let end = t0 == nil ? n : bound(pivot + (post ?? Double(n) / fps))
        guard i0 < end else { throw ReportError.empty }
        let track = makeTrack(frames, exclude: exclude)
        func stat(_ a: Int, _ b: Int) -> Stats {
            var s = windowStats(frames, fps: fps, clock: clock, track: track, a, b)
            s.relative_start_s = time.span(i0, a)
            s.relative_end_s = time.span(i0, b)
            return s
        }
        let baseline = start < i0 ? stat(start, i0) : nil
        let window = stat(i0, end)
        var bins: [Stats] = []
        func boundary(_ j: Int) -> Int {
            clock != nil ? time.nearestBoundary(time.at(i0) + Double(j) * bin) : Int(JS.round(Double(i0) + Double(j) * fps * bin))
        }
        let lo = -Int(Foundation.ceil(time.span(start, i0) / bin))
        let hi = Int(Foundation.ceil(time.span(i0, end) / bin))
        var j = lo
        while j < hi {
            let a = Swift.max(start, boundary(j))
            let b = Swift.min(end, boundary(j + 1))
            if b > a {
                var s = stat(a, b)
                s.phase = t0 == nil ? "session" : (a < i0 ? "pre" : "post")
                bins.append(s)
            }
            j += 1
        }
        var transitions = [[Int]](repeating: [Int](repeating: 0, count: 8), count: 8)
        if i0 + 1 < end {
            for i in (i0 + 1)..<end {
                let a = track.labels[i - 1], b = track.labels[i]
                if a != b && a != 8 && b != 8 { transitions[a][b] += 1 }
            }
        }
        let complete = track.rears.filter { $0.s > i0 && $0.e < end && $0.startKnown && $0.endKnown }
        let peaks = complete.compactMap { peak(frames, $0) }
        func optional(_ v: Double) -> Double? { v.isFinite ? v : nil }
        let extras = Extras(complete_rears: complete.count,
                            median_complete_rear_s: optional(JS.median(complete.map { time.span($0.s, $0.e) })),
                            turn_rear_turn: complete.filter { $0.prev == 3 && $0.next == 3 }.count,
                            median_complete_peak_neck_BL: optional(JS.median(peaks)))
        return Result(track: track, i0: i0, start: start, end: end, baseline: baseline, window: window, bins: bins,
                      transitions: transitions, extras: extras)
    }

    /// Highest neck height (BL) in a bout.
    static func peak(_ frames: [SideViewEngine.Frame], _ r: Bout) -> Double? {
        var mx = -Double.infinity
        for i in r.s..<r.e where frames[i].neck.isFinite { mx = JS.max(mx, frames[i].neck) }
        return mx.isFinite ? mx : nil
    }

    /// Distance travelled by the trunk (BL) and the seconds over which it was measured, frames
    /// [from, to); interpolated and unscored frames are left out.
    static func distance(_ frames: [SideViewEngine.Frame], labels: [Int], fps: Double, clock: [Double]? = nil,
                         from: Int, to: Int) -> (bl: Double?, seconds: Double) {
        var d = 0.0, s = 0.0
        let time = Timing(n: frames.count, fps: fps, clock: clock)
        if from < to {
            for i in from..<to {
                let f = frames[i]
                if f.quality == 2 || labels[i] == 8 { continue }
                if f.speed.isFinite { d += clock != nil ? f.speed * time.span(i, i + 1) : f.speed / fps; s += time.span(i, i + 1) }
            }
        }
        return (s != 0 ? d : nil, s)
    }

    /// Trunk positions on the floor (BL), at most about 2,200 points; `broken` starts a new line.
    struct PathDot: Codable, Equatable {
        var x: Double
        var y: Double
        var i: Int
        var broken: Bool
        /// Time of the frame (s) when the frames are not evenly spaced; else i / fps.
        var t: Double? = nil
    }

    static func path(_ lifted: SideViewEngine.Lifted, labels: [Int]) -> [PathDot] {
        let n = lifted.n
        let step = Swift.max(1, Int(Foundation.ceil(Double(n) / 2200)))
        var out: [PathDot] = []
        var broken = true
        for i in 0..<n {
            let f = lifted.frames[i]
            if f.quality == 2 || labels[i] == 8 { broken = true; continue }
            if i % step != 0 && i != n - 1 { continue }
            let c = lifted.joint(i, 3).mid(lifted.joint(i, 9))
            out.append(PathDot(x: c.x / lifted.calibration.bl, y: c.y / lifted.calibration.bl, i: i, broken: broken,
                               t: lifted.clock.map { $0[i] }))
            broken = false
        }
        return out
    }
}
