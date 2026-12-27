// PoseTypes.swift — keypoint definition of CylinderMousePoseV2 and the stored pose track.
//
// Every model's keypoints are stored in the same seven series (Kp). Keypoints that only one model
// has and that an analysis needs are kept as named "extra" series beside them: the side-view model's
// two ears (`ear_left`, `ear_right`), which the open-field side-view analysis uses for its floor fit
// and head angle. Tracks of the other models have no extras.

import Foundation
import CoreGraphics

/// Output order of CylinderMousePoseV2 (matches cylinder_DLC/config.yaml exactly).
enum Kp: Int, CaseIterable, Codable, Identifiable {
    case lf = 0      // left fore paw
    case lh = 1      // left hind paw
    case rf = 2      // right fore paw
    case rh = 3      // right hind paw
    case tail = 4    // tail base
    case nose = 5
    case mouth = 6

    var id: Int { rawValue }

    /// Column name used in exports (English, matches the DLC config).
    var exportName: String {
        switch self {
        case .lf: return "L_fore_paw"
        case .lh: return "L_hind_paw"
        case .rf: return "R_fore_paw"
        case .rh: return "R_hind_paw"
        case .tail: return "tail_base"
        case .nose: return "nose"
        case .mouth: return "mouth"
        }
    }

    var label: LText {
        switch self {
        case .lf: return LText("Left forepaw", "左前爪")
        case .lh: return LText("Left hind paw", "左后爪")
        case .rf: return LText("Right forepaw", "右前爪")
        case .rh: return LText("Right hind paw", "右后爪")
        case .tail: return LText("Tail base", "尾根")
        case .nose: return LText("Nose", "鼻尖")
        case .mouth: return LText("Mouth", "嘴")
        }
    }

    /// Short code used in gait tables and exports.
    var code: String {
        switch self {
        case .lf: return "LF"
        case .lh: return "LH"
        case .rf: return "RF"
        case .rh: return "RH"
        case .tail: return "TB"
        case .nose: return "N"
        case .mouth: return "M"
        }
    }

    static let paws: [Kp] = [.lf, .rf, .lh, .rh]

    /// Left/right counterpart (used when the user swaps L/R labels).
    var mirrored: Kp {
        switch self {
        case .lf: return .rf
        case .rf: return .lf
        case .lh: return .rh
        case .rh: return .lh
        default: return self
        }
    }

    /// Skeleton used for overlays: limb girdles, ipsilateral limbs to the tail base, nose–mouth.
    static let bones: [(Kp, Kp)] = [(.lf, .rf), (.lh, .rh), (.nose, .mouth), (.lf, .lh), (.rf, .rh), (.lh, .tail), (.rh, .tail)]
}

/// Whole-video pose result, stored once per session (binary plist) and re-analyzed as often as
/// needed. Coordinates are in the *displayed* (orientation-corrected) video frame, top-left
/// origin, pixels. A missing keypoint has x = y = -1 and confidence 0.
struct PoseTrack: Codable {
    var width: Int
    var height: Int
    var fps: Double
    var duration: Double
    var modelName: String
    var modelVersion: String
    var times: [Double]
    var boxConfidence: [Float]
    var x: [[Float]]   // [keypoint][frame]
    var y: [[Float]]
    var c: [[Float]]
    /// Presentation time of the first frame in the video's own timeline. `times` start at 0;
    /// AVPlayer reports the video timeline, so player time − timeOffset = track time.
    /// Missing in tracks made by 1.0–1.1 (filled in on open).
    var timeOffset: Double?
    /// Keypoints beyond the stored seven, by name (side-view model: "ear_left", "ear_right"); nil for
    /// the other models. `ex` / `ey` / `ec` are laid out like x / y / c: [extra][frame].
    var extraNames: [String]?
    var ex: [[Float]]?
    var ey: [[Float]]?
    var ec: [[Float]]?

    var frameCount: Int { times.count }

    /// Frame on screen at a given *player* time.
    func frameIndex(atPlayerTime t: Double) -> Int? {
        frameIndex(at: t - (timeOffset ?? 0))
    }

    init(width: Int, height: Int, fps: Double, duration: Double, modelName: String, modelVersion: String) {
        self.width = width
        self.height = height
        self.fps = fps
        self.duration = duration
        self.modelName = modelName
        self.modelVersion = modelVersion
        times = []
        boxConfidence = []
        x = Array(repeating: [], count: Kp.allCases.count)
        y = Array(repeating: [], count: Kp.allCases.count)
        c = Array(repeating: [], count: Kp.allCases.count)
    }

    mutating func reserve(_ n: Int) {
        times.reserveCapacity(n)
        boxConfidence.reserveCapacity(n)
        for k in 0..<x.count {
            x[k].reserveCapacity(n); y[k].reserveCapacity(n); c[k].reserveCapacity(n)
        }
        for e in 0..<(extraNames?.count ?? 0) {
            ex?[e].reserveCapacity(n); ey?[e].reserveCapacity(n); ec?[e].reserveCapacity(n)
        }
    }

    /// Starts empty extra series with these names (before the first frame is appended).
    mutating func setExtras(_ names: [String]) {
        guard !names.isEmpty else { extraNames = nil; ex = nil; ey = nil; ec = nil; return }
        extraNames = names
        ex = Array(repeating: [], count: names.count)
        ey = Array(repeating: [], count: names.count)
        ec = Array(repeating: [], count: names.count)
    }

    /// Appends one frame of extra keypoints (−1 / −1 / 0 when missing), in `extraNames` order.
    mutating func appendExtras(x xs: [Float], y ys: [Float], c cs: [Float]) {
        let e = extraNames?.count ?? 0
        for i in 0..<e {
            ex?[i].append(i < xs.count ? xs[i] : -1)
            ey?[i].append(i < ys.count ? ys[i] : -1)
            ec?[i].append(i < cs.count ? cs[i] : 0)
        }
    }

    var hasExtras: Bool { !(extraNames ?? []).isEmpty }

    func extraIndex(_ name: String) -> Int? { extraNames?.firstIndex(of: name) }

    /// An extra keypoint (by index in `extraNames`) at frame i, nil when missing or below `threshold`.
    func extraPoint(_ e: Int, _ i: Int, threshold: Double) -> CGPoint? {
        guard let ex, let ey, let ec, e >= 0, e < ex.count, e < ey.count, e < ec.count,
              i >= 0, i < ex[e].count, i < ey[e].count, i < ec[e].count else { return nil }
        let conf = Double(ec[e][i]), px = ex[e][i], py = ey[e][i]
        guard conf >= threshold, px >= 0, py >= 0 else { return nil }
        return CGPoint(x: Double(px), y: Double(py))
    }

    /// Index of the frame shown at time `t` (last frame whose timestamp ≤ t).
    func frameIndex(at t0: Double) -> Int? {
        guard !times.isEmpty else { return nil }
        let t = t0 + 0.001   // tolerate rounding so an exact frame time selects that frame
        var lo = 0, hi = times.count - 1
        if t <= times[0] { return 0 }
        if t >= times[hi] { return hi }
        while lo < hi {
            let mid = (lo + hi + 1) / 2
            if times[mid] <= t { lo = mid } else { hi = mid - 1 }
        }
        return lo
    }

    func point(_ k: Kp, _ i: Int, threshold: Double) -> CGPoint? {
        guard i >= 0, i < times.count else { return nil }
        let conf = Double(c[k.rawValue][i])
        let px = x[k.rawValue][i], py = y[k.rawValue][i]
        guard conf >= threshold, px >= 0, py >= 0 else { return nil }
        return CGPoint(x: Double(px), y: Double(py))
    }

    /// Repairs a track read from disk so that analysis can never index past the end of an array:
    /// one series per keypoint and every per-frame array of the same length (a file written
    /// while the app was being terminated, or edited by hand, could otherwise crash the app).
    mutating func sanitize() {
        let k = Kp.allCases.count
        func fix(_ a: [[Float]]) -> [[Float]] {
            a.count == k ? a : (0..<k).map { $0 < a.count ? a[$0] : [] }
        }
        x = fix(x); y = fix(y); c = fix(c)
        var n = min(times.count, boxConfidence.count)
        for i in 0..<k { n = min(n, x[i].count, y[i].count, c[i].count) }
        if times.count != n { times = Array(times.prefix(n)) }
        if boxConfidence.count != n { boxConfidence = Array(boxConfidence.prefix(n)) }
        for i in 0..<k {
            if x[i].count != n { x[i] = Array(x[i].prefix(n)) }
            if y[i].count != n { y[i] = Array(y[i].prefix(n)) }
            if c[i].count != n { c[i] = Array(c[i].prefix(n)) }
        }
        // Extra series: dropped if inconsistent, else padded / cut to the frame count (they never
        // shorten the main track).
        if let names = extraNames, !names.isEmpty {
            if ex?.count == names.count, ey?.count == names.count, ec?.count == names.count {
                func fit(_ a: [Float], _ fill: Float) -> [Float] {
                    a.count == n ? a : (a.count > n ? Array(a.prefix(n)) : a + Array(repeating: fill, count: n - a.count))
                }
                ex = ex!.map { fit($0, -1) }
                ey = ey!.map { fit($0, -1) }
                ec = ec!.map { fit($0, 0) }
            } else {
                extraNames = nil; ex = nil; ey = nil; ec = nil
            }
        } else {
            extraNames = nil; ex = nil; ey = nil; ec = nil
        }
        if !fps.isFinite || fps <= 0 { fps = 30 }
        if !duration.isFinite || duration < 0 { duration = max(0, (times.last ?? 0).finiteOr(0)) }
        if let o = timeOffset, !o.isFinite { timeOffset = 0 }
        width = max(1, width)
        height = max(1, height)
    }

    var detectedFraction: Double {
        guard !boxConfidence.isEmpty else { return 0 }
        return Double(boxConfidence.filter { $0 > 0 }.count) / Double(boxConfidence.count)
    }
}

struct InferenceSettings: Codable, Equatable {
    var boxThreshold: Double = 0.25
    var renderSkeletonVideo: Bool = false
}
