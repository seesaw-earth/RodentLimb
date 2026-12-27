// SideViewAnalyzer.swift — open field, side view (1.5): a tracked video → 3D skeleton → frame labels
// (rearing, face / body grooming, turning, walking, immobility, sniffing) → measures, events,
// ethogram, time course, transitions and the floor trajectory.
//
// The numbers come from SideViewEngine / SideViewReport, the exact port of the stand-alone side-view
// app's engine. This file connects them to RodentLimb: the time base of the track, the ears stored
// as extra keypoints, reviewer edits (one edit relabels a whole automatic label run), the analysis
// window, and the result types shared with the other behavior assays.

import Foundation

// MARK: - Parameters

struct SideViewParams: Codable, Equatable {
    /// Horizontal field of view of the camera (degrees). 65° fits most webcams and phone main cameras
    /// at 1×; a wrong value mainly changes depth (the trajectory), little the behavior labels.
    var hfov: Double = 65
    /// Camera height above the floor (mm). 0 = unknown: lengths are then nominal, and every measure
    /// is reported in body lengths anyway.
    var cameraHeight: Double = 0
    /// Analysis window (s from the start of the video). 0 / 0 = the whole video. Frames before the
    /// start are reported as a baseline.
    var windowStart: Double = 0
    /// 0 = to the end of the video.
    var windowEnd: Double = 0
    var binSize: Double = 60
    /// Count frames in which the skeleton had to be interpolated (floor points not seen) as unscored.
    var excludeInterpolated: Bool = false
    /// Labels scored by a person (imported file), kept per video. They replace the automatic labels in
    /// every measure and are compared with them (SideViewAnnotations.swift).
    var annotations: SideAnnotations?

    init() {}
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = SideViewParams()
        hfov = (try? c.decodeIfPresent(Double.self, forKey: .hfov)) ?? d.hfov
        cameraHeight = (try? c.decodeIfPresent(Double.self, forKey: .cameraHeight)) ?? d.cameraHeight
        windowStart = (try? c.decodeIfPresent(Double.self, forKey: .windowStart)) ?? d.windowStart
        windowEnd = (try? c.decodeIfPresent(Double.self, forKey: .windowEnd)) ?? d.windowEnd
        binSize = (try? c.decodeIfPresent(Double.self, forKey: .binSize)) ?? d.binSize
        excludeInterpolated = (try? c.decodeIfPresent(Bool.self, forKey: .excludeInterpolated)) ?? d.excludeInterpolated
        annotations = (try? c.decodeIfPresent(SideAnnotations.self, forKey: .annotations)) ?? nil
    }
}

// MARK: - Result

struct SideViewDetail: Codable {
    var ruleSource: String
    var lifter: String
    var lifterSHA256: String
    /// Analysed frames and their rate (fitted to the timestamps).
    var frames: Int
    var fps: Double
    /// Largest distance of a timestamp from the constant-rate grid (frames).
    var timingJitter: Double
    /// Results made by 1.5.0 only: the timestamps were too irregular (> 0.25 frame) and the frames
    /// were taken at a constant rate from the nearest decoded frame. Since 1.5.1 every decoded frame
    /// is kept with its own timestamp instead (`variableTiming`).
    var resampled: Bool
    /// The timestamps deviate by more than 0.25 frame from a constant rate: every decoded frame was
    /// kept with its own timestamp and duration; only the automatic classification ran on a uniform
    /// time grid (1.5.1).
    var variableTiming: Bool? = nil
    /// Seconds per analysed label (9, unscored last), from the frames' own durations.
    var stateSeconds: [Double]? = nil
    /// Longest run of interpolated frames, in seconds, and the longest single frame (s).
    var longestInterpolatedSeconds: Double? = nil
    var longestFrameSeconds: Double? = nil
    var calibration: SideViewEngine.Calibration
    var hfov: Double
    var cameraHeight: Double
    /// Frames with all eight points, with an optional point missing, and interpolated.
    var quality: [Int]
    /// Frames in which each of the eight keypoints was found (confidence ≥ 0.5).
    var seen: [Int]
    var longestInterpolated: Int
    /// Frames labelled by a reviewer.
    var humanFrames: Int
    /// Frames per analysed label (9, unscored last).
    var states: [Int]
    var window: SideViewReport.Stats
    var baseline: SideViewReport.Stats?
    var bins: [SideViewReport.Stats]
    var extras: SideViewReport.Extras
    /// transitions[from][to] between the eight behaviors (unscored left out).
    var transitions: [[Int]]
    var path: [SideViewReport.PathDot]
    var distanceBL: Double?
    var distanceSeconds: Double
    /// Agreement of the automatic labels with imported human labels (nil = none imported).
    var agreement: SideAgreement? = nil
    /// Floor occupancy of the analysis window (group maps).
    var occupancy: SideOccupancy? = nil

    /// Transition probability from → to (share of the transitions out of `from`).
    func probability(_ from: Int, _ to: Int) -> Double? {
        guard from < transitions.count, to < transitions[from].count else { return nil }
        let sum = transitions[from].reduce(0, +)
        return sum > 0 ? Double(transitions[from][to]) / Double(sum) : nil
    }
}

extension SideLabel {
    var label: LText {
        switch self {
        case .rearing: return LText("Rearing", "站立")
        case .bodyGrooming: return LText("Body grooming", "躯干理毛")
        case .faceGrooming: return LText("Face grooming", "面部理毛")
        case .turning: return LText("Turning", "转向")
        case .walking: return LText("Walking", "行走")
        case .edgeSniffing: return LText("Edge sniffing", "边缘嗅探")
        case .immobility: return LText("Immobility", "不动")
        case .sniffing: return LText("Sniffing (other)", "嗅探（其余）")
        case .unscored: return LText("Unscored", "未评分")
        }
    }

    /// Okabe–Ito based, distinct from one another in the ethogram.
    var color: UInt32 {
        switch self {
        case .rearing: return 0x009E73
        case .bodyGrooming: return 0xCC79A7
        case .faceGrooming: return 0xD55E00
        case .turning: return 0x56B4E9
        case .walking: return 0x0072B2
        case .edgeSniffing: return 0xF0E442
        case .immobility: return 0x8E8E93
        case .sniffing: return 0xE69F00
        case .unscored: return 0xC7C7CC
        }
    }

    /// The behaviors the rules can produce (edge sniffing is off in the no-edge preset).
    static let scored: [SideLabel] = [.rearing, .faceGrooming, .bodyGrooming, .walking, .turning, .immobility, .sniffing]
}

// MARK: - Analyzer

enum SideViewAnalyzer {
    static let ruleSource = "Side8 V1.3.1, no-edge preset"
    /// Keypoint confidence below which a point is missing (as in the original).
    static let pointThreshold = 0.5
    /// Largest timestamp deviation (frames) for which the recording counts as constant-rate.
    static let maxJitter = 0.25
    /// A frame may last at most this long (or 4 mean frames, if longer) when the timestamps are
    /// used directly (1.5.1): a longer gap is an interruption, not one continuing behavior.
    static let maxFrameGap = 0.25

    struct Computation {
        var lifted: SideViewEngine.Lifted
        var report: SideViewReport.Result
        /// Track time of every analysed frame (s), and the end of the last one.
        var times: [Double]
        var endTime: Double
        /// Track frame of every analysed frame (nil = no decoded frame near that time).
        var source: [Int?]
        var resampled: Bool
        var jitter: Double
        /// Source time axis (n + 1 entries from 0) when the frames are not evenly spaced.
        var clock: [Double]? = nil
        /// Automatic label runs (before reviewer edits): the reviewable events.
        var runs: [SideViewEngine.Run]
        var seen: [Int]
        var lifter: SideLifter
        var params: SideViewParams
        /// Agreement with the imported human labels.
        var agreement: SideAgreement? = nil
        /// The eight Side8 points of every analysed frame (nil = missing), as the engine received them.
        var points: [[P2?]] = []
    }

    // MARK: Lift cache

    /// The 3D lift (and the automatic labels) depend only on the pose, the field of view and the
    /// camera height. Window, bins, reviewer edits and human labels change only the report, so the
    /// last few lifts are kept: moving a parameter slider or relabelling an event, and opening the
    /// 3D views right after an analysis, then cost milliseconds instead of a new lift.
    final class LiftCache: @unchecked Sendable {
        static let shared = LiftCache()
        private let lock = NSLock()
        private var entries: [(key: String, lifted: SideViewEngine.Lifted)] = []
        private let capacity = 3

        func get(_ key: String) -> SideViewEngine.Lifted? {
            lock.lock(); defer { lock.unlock() }
            guard let i = entries.firstIndex(where: { $0.key == key }) else { return nil }
            let e = entries.remove(at: i)
            entries.append(e)
            return e.lifted
        }

        func put(_ key: String, _ lifted: SideViewEngine.Lifted) {
            lock.lock(); defer { lock.unlock() }
            entries.removeAll { $0.key == key }
            entries.append((key, lifted))
            if entries.count > capacity { entries.removeFirst(entries.count - capacity) }
        }

        func removeAll() { lock.lock(); entries.removeAll(); lock.unlock() }
    }

    /// FNV-1a over everything in the track that the lift reads (sizes, times, every coordinate and
    /// confidence, the ears), so a re-tracked video never reuses an old lift.
    static func fingerprint(_ t: PoseTrack) -> UInt64 {
        var h: UInt64 = 0xcbf29ce484222325
        @inline(__always) func mix(_ v: UInt64) { h = (h ^ v) &* 0x100000001b3 }
        mix(UInt64(t.width)); mix(UInt64(t.height)); mix(UInt64(t.safeFrameCount))
        for c in t.modelName.utf8 { mix(UInt64(c)) }
        for v in t.times.prefix(t.safeFrameCount) { mix(v.bitPattern) }
        for k in 0..<t.x.count {
            for v in t.x[k] { mix(UInt64(v.bitPattern)) }
            for v in t.y[k] { mix(UInt64(v.bitPattern)) }
            for v in t.c[k] { mix(UInt64(v.bitPattern)) }
        }
        for list in [t.ex, t.ey, t.ec] { for row in list ?? [] { for v in row { mix(UInt64(v.bitPattern)) } } }
        return h
    }

    enum Failure: LocalizedError {
        case notSideTrack(String)
        case tooShort
        case engine(String)
        /// Missing or non-increasing timestamp at a frame.
        case timestamps(Int)
        /// A frame lasting longer than the limit (frame, seconds, limit).
        case gap(Int, Double, Double)
        var errorDescription: String? {
            switch self {
            case .notSideTrack(let m):
                return "This video was tracked with \(m), which has no ears. The side-view analysis needs the side-view model: track the video again (video page › Re-track) with “Side view (open field)”."
            case .tooShort: return "Too few frames for the side-view analysis."
            case .engine(let m): return m
            case .timestamps(let i): return "Missing or non-increasing timestamp at frame \(i). Check the original recording."
            case .gap(let i, let d, let limit):
                return String(format: "Frame %d lasts %.3f s, above the %.3f s limit: the recording is interrupted there. Analyze the uninterrupted parts separately (trim the video).", i, d, limit)
            }
        }
        var zh: String {
            switch self {
            case .notSideTrack(let m):
                return "该视频由 \(m) 识别，没有耳朵关键点。侧视分析需要侧视模型：请在视频页“重新识别”，选择“侧视（旷场）”。"
            case .tooShort: return "帧数太少，无法进行侧视分析。"
            case .engine(let m): return "侧视分析失败：\(m)"
            case .timestamps(let i): return "第 \(i) 帧时间戳缺失或未递增，请核对原录像。"
            case .gap(let i, let d, let limit):
                return String(format: "第 %d 帧持续 %.3f 秒，超过 %.3f 秒：录像在此中断。请按连续片段分开分析（剪切视频）。", i, d, limit)
            }
        }
    }

    // MARK: Time base and points

    /// The time base of the analysis. Constant rate (as the original required) when the timestamps
    /// lie within 0.25 frame of a constant rate: frame i at i / fps. Otherwise (1.5.1) every decoded
    /// frame is kept with its own timestamp: `clock` holds the start of every frame from the first
    /// one plus the end of the last (the mean frame interval), `fps` is the mean rate
    /// (n − 1) / last time, and a frame longer than max(0.25 s, 4 mean frames) is refused.
    static func timeBase(_ t: [Double]) throws -> (fps: Double, times: [Double], source: [Int?], jitter: Double, clock: [Double]?) {
        let n = t.count
        guard n >= 3 else { throw Failure.tooShort }
        for i in 0..<n where !t[i].isFinite || (i > 0 && !(t[i] > t[i - 1])) { throw Failure.timestamps(i) }
        let first = t[0], last = t[n - 1]
        let fit = Double(n - 1) / (last - first)
        guard fit.isFinite, fit > 0, fit <= 2000 else { throw Failure.tooShort }
        var jitter = 0.0
        for i in 0..<n { jitter = max(jitter, abs((t[i] - first) * fit - Double(i))) }
        let source = Array(0..<n).map { Optional($0) }
        if jitter <= maxJitter { return (fit, t, source, jitter, nil) }
        let tail = 1 / fit
        let limit = max(maxFrameGap, 4 / fit)
        for i in 0..<n {
            let dt = i + 1 < n ? t[i + 1] - t[i] : tail
            if dt > limit + 1e-7 { throw Failure.gap(i, dt, limit) }
        }
        var clock = t.map { $0 - first }
        clock.append(clock[n - 1] + tail)
        let fps = 1 / (clock[n - 1] / Double(n - 1))
        return (fps, t, source, jitter, clock)
    }

    /// The eight Side8 points of a track frame (nil = missing, below 0.5 or outside the image).
    static func points(_ track: PoseTrack, _ i: Int?, earL: Int, earR: Int) -> [P2?] {
        guard let i else { return [P2?](repeating: nil, count: 8) }
        let w = Double(track.width), h = Double(track.height)
        func ok(_ p: CGPoint?) -> P2? {
            guard let p, p.x.isFinite, p.y.isFinite, Double(p.x) <= w, Double(p.y) <= h else { return nil }
            return P2(Double(p.x), Double(p.y))
        }
        let th = pointThreshold
        return [ok(track.point(.nose, i, threshold: th)),
                ok(track.extraPoint(earL, i, threshold: th)),
                ok(track.extraPoint(earR, i, threshold: th)),
                ok(track.point(.lf, i, threshold: th)),
                ok(track.point(.rf, i, threshold: th)),
                ok(track.point(.lh, i, threshold: th)),
                ok(track.point(.rh, i, threshold: th)),
                ok(track.point(.tail, i, threshold: th))]
    }

    // MARK: Computation

    /// Everything the result and the exports need. Throws `Failure`.
    static func compute(track: PoseTrack, params p: SideViewParams, overrides: [Int: String],
                        progress: ((Double) -> Void)? = nil) throws -> Computation {
        guard let earL = track.extraIndex("ear_left"), let earR = track.extraIndex("ear_right") else {
            let model = PoseModelID(modelName: track.modelName)?.displayName ?? track.modelName
            throw Failure.notSideTrack(model.isEmpty ? "another model" : model)
        }
        guard track.safeFrameCount >= 3 else { throw Failure.tooShort }
        let base = try timeBase(Array(track.times.prefix(track.safeFrameCount)))
        let pts = base.source.map { points(track, $0, earL: earL, earR: earR) }
        var seen = [Int](repeating: 0, count: 8)
        for a in pts { for j in 0..<8 where a[j] != nil { seen[j] += 1 } }
        let lifter: SideLifter
        do { lifter = try SideLifter.bundled() } catch { throw Failure.engine(error.localizedDescription) }
        var lifted: SideViewEngine.Lifted
        let camera = max(0, p.cameraHeight.finiteOr(0))
        let cacheKey = "\(fingerprint(track))|\(p.hfov.bitPattern)|\(camera.bitPattern)|\(lifter.sourceSHA256)|\(base.clock == nil ? "c" : "t")"
        if let cached = LiftCache.shared.get(cacheKey), cached.n == pts.count {
            lifted = cached
            progress?(1)
        } else {
            do {
                lifted = try SideViewEngine.lift(points: pts, fps: base.fps,
                                                 options: .init(width: track.width, height: track.height, hfov: p.hfov, cameraHeight: camera),
                                                 lifter: lifter, clock: base.clock, progress: progress)
            } catch {
                throw Failure.engine(error.localizedDescription)
            }
            LiftCache.shared.put(cacheKey, lifted)
        }
        let runs = SideViewEngine.runs(lifted.frames.map { $0.auto.rawValue })
        // Imported human labels replace the automatic ones (reviewer edits of single events still win).
        var agreement: SideAgreement? = nil
        if let a = p.annotations {
            let resolved = a.resolve(times: Array(track.times.prefix(track.safeFrameCount)), offset: track.timeOffset ?? 0)
            var human = [SideLabel?](repeating: nil, count: lifted.n)
            for i in 0..<lifted.n {
                guard let s = base.source[i], s < resolved.labels.count, resolved.labels[s] >= 0 else { continue }
                human[i] = SideLabel(rawValue: Int(resolved.labels[s]))
            }
            agreement = SideAgreement.compute(auto: lifted.frames.map(\.auto), human: human, fps: base.fps, clock: base.clock,
                                              source: a.source, conflicts: resolved.conflicts, unmatched: resolved.unmatched)
            for i in 0..<lifted.n where human[i] != nil { lifted.frames[i].human = human[i] }
        }
        for r in runs {
            guard let key = overrides[r.s] else { continue }
            let label: SideLabel? = key == EventClass.ignore.key ? .unscored : SideLabel(key: key)
            guard let label, label.rawValue != r.l else { continue }
            for i in r.s..<r.e { lifted.frames[i].human = label }
        }
        let n = lifted.n
        let windowed = p.windowStart > 0 || p.windowEnd > 0
        let t0: Double? = windowed ? max(0, p.windowStart) : nil
        let post: Double? = windowed && p.windowEnd > max(0, p.windowStart) ? p.windowEnd - max(0, p.windowStart) : nil
        let report: SideViewReport.Result
        do {
            report = try SideViewReport.report(lifted.frames, fps: base.fps, clock: base.clock, t0: t0, post: post,
                                               bin: max(1 / base.fps, p.binSize.finiteOr(60)), exclude: p.excludeInterpolated)
        } catch {
            throw Failure.engine(error.localizedDescription)
        }
        let endTime = base.clock.map { (base.times.first ?? 0) + $0[n] } ?? (base.times.last ?? 0) + 1 / base.fps
        return Computation(lifted: lifted, report: report, times: base.times, endTime: endTime, source: base.source,
                           resampled: false, jitter: base.jitter, clock: base.clock, runs: runs, seen: seen, lifter: lifter, params: p,
                           agreement: agreement, points: pts)
    }

    // MARK: Result

    static func run(track: PoseTrack, params p: SideViewParams, overrides: [Int: String]) -> AnalysisResult {
        let c: Computation
        do {
            c = try compute(track: track, params: p, overrides: overrides)
        } catch let f as Failure {
            return failed(Note(.error, f.errorDescription ?? "", f.zh))
        } catch {
            return failed(Note(.error, error.localizedDescription, error.localizedDescription))
        }
        return result(c, overrides: overrides)
    }

    private static func failed(_ note: Note) -> AnalysisResult {
        AnalysisResult(metrics: metrics(nil, extras: nil, distance: nil, coverage: nil, edited: 0, window: nil),
                       notes: [note], tst: nil, cylinder: nil, gait: nil, analyzedAt: Date(), poseCoverage: 0)
    }

    static func time(_ c: Computation, _ i: Int) -> Double { i < c.times.count ? c.times[i] : c.endTime }
    /// Seconds from the start of frame a to the start of frame b (frame durations when the timing is variable).
    static func span(_ c: Computation, _ a: Int, _ b: Int) -> Double {
        SideViewReport.Timing(n: c.lifted.n, fps: c.lifted.fps, clock: c.clock).span(a, b)
    }

    static func result(_ c: Computation, overrides: [Int: String]) -> AnalysisResult {
        let lifted = c.lifted, rep = c.report, n = lifted.n, fps = lifted.fps
        let labels = rep.track.labels
        let window = Interval(start: time(c, rep.i0), end: time(c, rep.end))
        func inWindow(_ i: Int) -> Bool { i >= rep.i0 && i < rep.end }

        // Reviewable events: the automatic label runs.
        var events: [BehaviorEvent] = []
        events.reserveCapacity(c.runs.count)
        for r in c.runs {
            let auto = SideLabel(rawValue: r.l) ?? .sniffing
            var label = auto.key
            if let o = overrides[r.s], o == EventClass.ignore.key || SideLabel(key: o) != nil { label = o }
            var info = String(format: "%.2f s", span(c, r.s, r.e))
            if auto == .rearing, let pk = SideViewReport.peak(lifted.frames, SideViewReport.Bout(s: r.s, e: r.e, l: r.l, prev: nil, next: nil, startKnown: true, endKnown: true)) {
                info += String(format: " · neck %.2f BL", pk)
            }
            events.append(BehaviorEvent(id: r.s, onset: time(c, r.s), offset: time(c, r.e), auto: auto.key, label: label,
                                        edited: label != auto.key, counted: label != EventClass.ignore.key && inWindow(r.s), info: info))
        }
        let edited = events.filter(\.edited).count

        // Ethogram rows from the analysed labels (after review).
        var byLabel: [Int: [Interval]] = [:]
        for b in rep.track.bouts { byLabel[b.l, default: []].append(Interval(start: time(c, b.s), end: time(c, b.e))) }
        var rows = SideLabel.scored.map { l in
            BehaviorTrack(key: l.key, label: l.label, color: l.color, intervals: byLabel[l.rawValue] ?? [])
        }
        if let u = byLabel[SideLabel.unscored.rawValue], !u.isEmpty {
            rows.append(BehaviorTrack(key: SideLabel.unscored.key, label: SideLabel.unscored.label, color: SideLabel.unscored.color, intervals: u))
        }

        let session = rep.bins.filter { $0.phase != "pre" }
        let bins = [
            BinSeries(key: "rear_s", label: LText("Rearing time", "站立时间"), unit: "s", values: session.map(\.rear_s)),
            BinSeries(key: "rear_onsets", label: LText("Rear onsets", "站立起始次数"), unit: "n", values: session.map { Double($0.rear_onsets) }),
            BinSeries(key: "grooming_s", label: LText("Grooming time", "理毛时间"), unit: "s", values: session.map(\.grooming_s)),
            BinSeries(key: "walking_s", label: LText("Walking time", "行走时间"), unit: "s", values: session.map(\.walking_s)),
            BinSeries(key: "turning_s", label: LText("Turning time", "转向时间"), unit: "s", values: session.map(\.turning_s)),
        ]
        let neck = (0..<n).map { lifted.frames[$0].neck }
        var phases: [LabeledInterval] = []
        if rep.start < rep.i0 {
            phases.append(LabeledInterval(label: LText("Before the window", "窗口之前"), interval: Interval(start: time(c, rep.start), end: time(c, rep.i0))))
        }
        var classes = SideLabel.scored.map { EventClass(key: $0.key, label: $0.label, color: $0.color) }
        classes.append(EventClass.ignore)
        let behavior = BehaviorDetail(classes: classes, events: events, tracks: rows, binSize: c.params.binSize,
                                      bins: bins, signal: Signal.downsample(t: c.times, v: neck, maxPoints: 1500),
                                      signalLabel: LText("Neck height (body lengths)", "颈部高度（体长）"), signalUnit: "BL",
                                      signalThreshold: 0.45, window: window, origin: window.start, phases: phases)

        var quality = [0, 0, 0], longest = 0, run = 0, human = 0
        var longestSeconds = 0.0, longestFrame = 0.0
        var states = [Int](repeating: 0, count: 9), stateSeconds = [Double](repeating: 0, count: 9)
        for (i, f) in lifted.frames.enumerated() {
            quality[min(2, max(0, f.quality))] += 1
            if f.quality == 2 {
                run += 1; longest = max(longest, run)
                longestSeconds = max(longestSeconds, span(c, i + 1 - run, i + 1))
            } else { run = 0 }
            if f.human != nil { human += 1 }
            states[labels[i]] += 1
            stateSeconds[labels[i]] += span(c, i, i + 1)
            if i + 1 < n { longestFrame = max(longestFrame, span(c, i, i + 1)) }
        }
        let distance = SideViewReport.distance(lifted.frames, labels: labels, fps: fps, clock: c.clock, from: rep.i0, to: rep.end)
        var detail = SideViewDetail(ruleSource: ruleSource, lifter: c.lifter.name, lifterSHA256: c.lifter.sourceSHA256,
                                    frames: n, fps: fps, timingJitter: c.jitter, resampled: c.resampled,
                                    calibration: lifted.calibration, hfov: c.params.hfov, cameraHeight: c.params.cameraHeight,
                                    quality: quality, seen: c.seen, longestInterpolated: longest, humanFrames: human,
                                    states: states, window: rep.window, baseline: rep.baseline, bins: rep.bins,
                                    extras: rep.extras, transitions: rep.transitions,
                                    path: SideViewReport.path(lifted, labels: labels),
                                    distanceBL: distance.bl, distanceSeconds: distance.seconds, agreement: c.agreement,
                                    occupancy: SideOccupancy.make(c))
        detail.variableTiming = c.clock != nil
        detail.stateSeconds = stateSeconds
        detail.longestInterpolatedSeconds = longestSeconds
        detail.longestFrameSeconds = longestFrame
        let coverage = n > 0 ? Double(quality[0] + quality[1]) / Double(n) : 0
        return AnalysisResult(metrics: metrics(rep.window, extras: rep.extras, distance: distance, coverage: coverage, edited: edited,
                                               window: span(c, rep.i0, rep.end), agreement: c.agreement),
                              notes: notes(c, detail: detail, edited: edited, hasEvents: !events.isEmpty),
                              tst: nil, cylinder: nil, gait: nil, analyzedAt: Date(), poseCoverage: coverage,
                              behavior: behavior, side: detail)
    }

    // MARK: Measures

    static func metrics(_ w: SideViewReport.Stats?, extras x: SideViewReport.Extras?, distance: (bl: Double?, seconds: Double)?,
                        coverage: Double?, edited: Int, window: Double?, agreement: SideAgreement? = nil) -> [Metric] {
        func m(_ key: String, _ en: String, _ zh: String, _ v: Double?, _ unit: String, _ d: Int, _ hi: Bool = false) -> Metric {
            Metric(key: key, label: LText(en, zh), value: v, unit: unit, decimals: d, highlight: hi)
        }
        func i(_ v: Int?) -> Double? { v.map(Double.init) }
        let list: [Metric] = [
            m("rear_overlapping", "Rearing episodes", "站立次数", i(w?.rear_overlapping), "", 0, true),
            m("rear_s", "Rearing time", "站立时间", w?.rear_s, "s", 1, true),
            m("rear_pct", "Rearing (% of scored time)", "站立占评分时间", w?.rear_pct, "%", 1),
            m("rear_onsets", "Rear onsets seen", "可见的站立起始", i(w?.rear_onsets), "", 0),
            m("rear_onsets_min", "Rear onsets per minute", "每分钟站立起始", w?.rear_onsets_min, "/min", 2),
            m("complete_rears", "Complete rears (start and end seen)", "完整站立（起止可见）", i(x?.complete_rears), "", 0),
            m("median_complete_rear_s", "Median duration of complete rears", "完整站立时长中位数", x?.median_complete_rear_s, "s", 2),
            m("median_complete_peak_neck_BL", "Median peak neck height of complete rears", "完整站立颈高峰值中位数", x?.median_complete_peak_neck_BL, "BL", 2),
            m("high_neck_rear_s", "High rearing (neck > 0.8 BL)", "高位站立（颈高 > 0.8 体长）", w?.high_neck_rear_s, "s", 1),
            m("rear_latency_s", "Latency to first rear", "首次站立潜伏期", w?.rear_latency_s, "s", 1),
            m("turn_rear_turn", "Turn–rear–turn sequences", "转向–站立–转向序列", i(x?.turn_rear_turn), "", 0),
            m("grooming_s", "Grooming time", "理毛时间", w?.grooming_s, "s", 1, true),
            m("grooming_pct", "Grooming (% of scored time)", "理毛占评分时间", w?.grooming_pct, "%", 1),
            m("grooming_overlapping", "Grooming episodes", "理毛次数", i(w?.grooming_overlapping), "", 0),
            m("grooming_onsets", "Grooming onsets seen", "可见的理毛起始", i(w?.grooming_onsets), "", 0),
            m("grooming_latency_s", "Latency to first grooming", "首次理毛潜伏期", w?.grooming_latency_s, "s", 1),
            m("face_s", "Face grooming", "面部理毛", w?.face_s, "s", 1),
            m("body_s", "Body grooming", "躯干理毛", w?.body_s, "s", 1),
            m("face_to_body", "Face → body transitions", "面部 → 躯干转换", i(w?.face_to_body), "", 0),
            m("body_to_face", "Body → face transitions", "躯干 → 面部转换", i(w?.body_to_face), "", 0),
            m("walking_s", "Walking time", "行走时间", w?.walking_s, "s", 1),
            m("walking_pct", "Walking (% of scored time)", "行走占评分时间", w?.walking_pct, "%", 1),
            m("walking_onsets", "Walking onsets", "行走起始次数", i(w?.walking_onsets), "", 0),
            m("walking_speed_BLps", "Walking speed", "行走速度", w?.walking_speed_BLps, "BL/s", 2),
            m("turning_s", "Turning time", "转向时间", w?.turning_s, "s", 1),
            m("turning_pct", "Turning (% of scored time)", "转向占评分时间", w?.turning_pct, "%", 1),
            m("turning_onsets", "Turning onsets", "转向起始次数", i(w?.turning_onsets), "", 0),
            m("mean_abs_turn_degps", "Mean turning rate", "平均转向速度", w?.mean_abs_turn_degps, "°/s", 1),
            m("walk_or_turn_pct", "Walking or turning (%)", "行走或转向（%）", w?.walk_or_turn_pct, "%", 1),
            m("mean_trunk_speed_BLps", "Mean trunk speed", "平均躯干速度", w?.mean_trunk_speed_BLps, "BL/s", 2),
            m("distance_BL", "Distance travelled", "移动距离", distance?.bl, "BL", 1),
            m("distance_valid_s", "Time with measurable distance", "可计算距离的时间", distance?.seconds, "s", 1),
            m("sniffing_residual_s", "Sniffing / other (residual)", "嗅探 / 其余（剩余类）", w?.sniffing_residual_s, "s", 1),
            m("immobility_exploratory_s", "Immobility (exploratory)", "不动（探索性）", w?.immobility_exploratory_s, "s", 1),
            m("scored_s", "Scored time", "评分时间", w?.scored_s, "s", 1),
            m("unscored_s", "Unscored time", "未评分时间", w?.unscored_s, "s", 1),
            m("interpolated_s", "Interpolated skeleton", "插值骨架时间", w?.interpolated_s, "s", 1),
            m("window_s", "Analysis window", "分析窗口", window, "s", 0),
            m("edited_n", "Manually edited events", "人工修改事件", Double(edited), "", 0),
            m("pose_coverage_pct", "Frames with a measured skeleton", "有实测骨架的帧", coverage.map { $0 * 100 }, "%", 0),
        ]
        var groups: [(LText, [String])] = []
        var all = list
        if let a = agreement {
            all += [
                m("human_annotated_s", "Human-labelled time", "人工标注时间", a.annotatedSeconds, "s", 1),
                m("human_compared_s", "Time scored by both", "双方均评分的时间", a.comparedSeconds, "s", 1),
                m("agreement_pct", "Frame agreement with human labels", "与人工标签的逐帧一致率", a.accuracy.map { $0 * 100 }, "%", 1),
                m("agreement_kappa", "Cohen's κ (frames)", "Cohen κ（逐帧）", a.kappa, "", 2),
            ]
            for r in a.rows {
                let l = SideLabel(key: r.key)?.label ?? LText(r.key, r.key)
                all.append(m("f1_" + r.key, "F1 · " + l.en, "F1 · " + l.zh, r.f1, "", 2))
            }
            groups.append((LText("Agreement with human labels", "与人工标签的一致性"),
                           ["human_annotated_s", "human_compared_s", "agreement_pct", "agreement_kappa"] + a.rows.map { "f1_" + $0.key }))
        }
        return all.grouped([
            (LText("Rearing", "站立"), ["rear_overlapping", "rear_s", "rear_pct", "rear_onsets", "rear_onsets_min", "complete_rears",
                                         "median_complete_rear_s", "median_complete_peak_neck_BL", "high_neck_rear_s", "rear_latency_s", "turn_rear_turn"]),
            (LText("Grooming", "理毛"), ["grooming_s", "grooming_pct", "grooming_overlapping", "grooming_onsets", "grooming_latency_s",
                                         "face_s", "body_s", "face_to_body", "body_to_face"]),
            (LText("Locomotion", "运动"), ["walking_s", "walking_pct", "walking_onsets", "walking_speed_BLps", "turning_s", "turning_pct",
                                            "turning_onsets", "mean_abs_turn_degps", "walk_or_turn_pct", "mean_trunk_speed_BLps",
                                            "distance_BL", "distance_valid_s"]),
            (LText("Other states (exploratory)", "其他状态（探索性）"), ["sniffing_residual_s", "immobility_exploratory_s"]),
            (LText("Quality", "数据质量"), ["scored_s", "unscored_s", "interpolated_s", "window_s", "edited_n", "pose_coverage_pct"]),
        ] + groups)
    }

    /// Why a latency is missing, in words.
    static func latencyStatus(_ s: String) -> LText {
        switch s {
        case "observed": return LText("observed", "已观察到")
        case "ongoing": return LText("already under way when the window starts", "窗口开始时已在进行")
        case "onset_unknown": return LText("under way at the start of the video (onset not seen)", "视频开始时已在进行（未见起始）")
        case "gap_before_onset": return LText("unscored frames before the first onset", "首次起始之前有未评分帧")
        case "right_censored": return LText("no onset before the end of the window", "窗口结束前没有出现")
        case "no_scored_data": return LText("no scored frames", "没有评分帧")
        default: return LText(s, s)
        }
    }

    static func notes(_ c: Computation, detail d: SideViewDetail, edited: Int, hasEvents: Bool) -> [Note] {
        var notes: [Note] = []
        let n = max(1, d.frames)
        if d.variableTiming == true {
            notes.append(Note(.info,
                              String(format: "The frames are not evenly spaced (timestamps up to %.1f frames off a constant rate; mean %.2f fps, longest frame %.0f ms). Every decoded frame was kept with its own timestamp, and times, durations, time bins and speeds use each frame's actual duration. Only the automatic classification ran on a uniform time grid (labels mapped back to the nearest time): check brief events near timing jumps.", d.timingJitter, d.fps, (d.longestFrameSeconds ?? 0) * 1000),
                              String(format: "帧间隔不均匀（时间戳最多偏离恒定帧率 %.1f 帧；平均 %.2f fps，最长单帧 %.0f 毫秒）。已保留全部解码帧及其原始时间戳，时间、时长、时间分段和速度都按每帧实际时长计算。只有自动分类在等间隔时间网格上进行（标签按最近时刻映射回原帧）：请复核时间跳变附近的短事件。", d.timingJitter, d.fps, (d.longestFrameSeconds ?? 0) * 1000)))
        } else if d.resampled {
            notes.append(Note(.warning,
                              String(format: "The frame timestamps are irregular (up to %.1f frames off a constant rate). This result (made by 1.5.0) used a constant %.2f fps grid filled from the nearest decoded frame; analyze again to keep every frame with its own timestamp.", d.timingJitter, d.fps),
                              String(format: "帧时间戳不规则（最多偏离恒定帧率 %.1f 帧）。此结果（1.5.0 生成）使用了 %.2f fps 的恒定时间网格，每格取最近的解码帧；重新分析即可按原始时间戳保留每一帧。", d.timingJitter, d.fps)))
        }
        let interpolated = Double(d.quality[2]) / Double(n)
        if interpolated > 0.05 {
            notes.append(Note(.warning,
                              String(format: "The skeleton was interpolated in %.0f%% of frames (ears, hind paws or tail base not found; longest stretch %.1f s). Check the framing and the light; consider “Count interpolated frames as unscored”.", interpolated * 100, d.longestInterpolatedSeconds ?? Double(d.longestInterpolated) / d.fps),
                              String(format: "%.0f%% 的帧骨架为插值（未找到耳朵、后爪或尾根；最长连续 %.1f 秒）。请检查取景和光线；可考虑开启“插值帧计为未评分”。", interpolated * 100, d.longestInterpolatedSeconds ?? Double(d.longestInterpolated) / d.fps)))
        }
        if d.calibration.k <= 0.0501 || d.calibration.k >= 3.9999 {
            notes.append(Note(.warning,
                              "The floor fit reached the end of its range. Check that the camera is level, that its horizon is the middle of the image and that the floor is below it.",
                              "地面拟合到达范围边界。请确认相机水平、画面中线即地平线，且地面位于中线以下。"))
        }
        if d.calibration.nominalScale {
            notes.append(Note(.info,
                              "Camera height not set: millimetre values in the 3D export are nominal. Every measure here is in seconds, counts or body lengths (BL) and does not depend on it.",
                              "未设置相机高度：3D 导出中的毫米值为名义值。这里所有指标均以秒、次数或体长（BL）表示，不受其影响。"))
        }
        notes.append(Note(.info,
                          "Frame labels come from fixed rules (\(ruleSource)) applied to a 3D skeleton lifted from the 8 side-view keypoints (\(d.lifter)). Sniffing is the remaining class, not a breathing measure; immobility is exploratory; rearing is not split into wall-supported and unsupported rears (“high rearing” uses neck height only); centre and wall time cannot be measured from the side.",
                          "帧标签由固定规则（\(ruleSource)）在由 8 个侧视关键点重建的 3D 骨架（\(d.lifter)）上判定。嗅探为剩余类别，不代表呼吸；不动为探索性结果；站立未区分扶墙与不扶墙（“高位站立”仅依据颈部高度）；侧视无法测量中心区与贴壁时间。"))
        for (name, status) in [("rearing", d.window.rear_latency_status), ("grooming", d.window.grooming_latency_status)] where status != "observed" && status != "right_censored" {
            let s = latencyStatus(status)
            notes.append(Note(.info, "No latency to first \(name): \(s.en).", "没有首次\(name == "rearing" ? "站立" : "理毛")潜伏期：\(s.zh)。"))
        }
        if let a = d.agreement {
            if a.annotatedFrames == 0 {
                notes.append(Note(.warning,
                                  "The human labels (\(a.source)) do not cover any frame of this video. Check that the file belongs to this video and that its frames or times start at the video's start.",
                                  "人工标签（\(a.source)）未覆盖本视频的任何帧。请确认文件属于该视频，且帧号或时间从视频开头算起。"))
            } else {
                let both = a.comparedSeconds
                let acc = a.accuracy.map { String(format: "%.1f%%", $0 * 100) } ?? "—"
                let kappa = a.kappa.map { String(format: "%.2f", $0) } ?? "—"
                notes.append(Note(.info,
                                  String(format: "Human labels from %@: %.1f s of the video. They replace the automatic labels in every measure and in the ethogram (the event list still shows the automatic runs). Frame agreement with the rules over the %.1f s both scored: %@, Cohen's κ = %@.", a.source, a.annotatedSeconds, both, acc, kappa),
                                  String(format: "人工标签来自 %@：覆盖视频 %.1f 秒。在所有指标和行为谱中替代自动标签（事件列表仍显示自动片段）。在双方均评分的 %.1f 秒内，与规则的逐帧一致率 %@，Cohen κ = %@。", a.source, a.annotatedSeconds, both, acc, kappa)))
            }
            if a.conflicts > 0 || a.unmatched > 0 {
                notes.append(Note(.warning,
                                  "Human labels: \(a.conflicts) frames had two different labels and were left out; \(a.unmatched) labelled spans fell outside the video.",
                                  "人工标签：\(a.conflicts) 帧同时有两个不同标签，已排除；\(a.unmatched) 个标注区间不在视频范围内。"))
            }
        }
        if hasEvents { notes.append(BehaviorNotes.review(edited)) }
        return notes
    }
}
