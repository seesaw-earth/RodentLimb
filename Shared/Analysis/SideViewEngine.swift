// SideViewEngine.swift — open field, side view: 8 image keypoints → 3D skeleton → frame labels.
//
// A line-by-line port of the Side8 research engine that the stand-alone "RodentLimb · Open Field ·
// Side View" app (1.4.2, build 3) ran in JavaScriptCore: the lifter `side8_lifter_v0`
// (im_side8_lift_v0.py) and the rules "Side8 V1.3.1, no-edge preset". The arithmetic follows the
// JavaScript exactly — Float32 rounding where the original used Float32Array or Math.fround,
// JavaScript's Math.round / Math.max / Math.hypot, the same order of every sum — so a video gives the
// same labels as the validated original; tools/tests/side_parity compares the two on the reference
// recording and on perturbed copies of it.
//
// Coordinates: image pixels with the origin at the top left (2D). The 3D frame has X to the right of
// the image, Y away from the camera (depth) and Z up, in millimetres (nominal unless the camera
// height is known); behavior thresholds are in body lengths (BL, the median neck → tail-base length
// along the spine), so they do not depend on the scale.
//
// Assumptions of the original (shown to the user in the assay's notes): one mouse, a level camera
// whose horizon is the image's middle row, a known horizontal field of view, an unmirrored image and
// a constant frame rate.

import Foundation

// MARK: - JavaScript-compatible arithmetic

enum JS {
    /// Math.round: the nearest integer, halves toward +∞.
    @inline(__always) static func round(_ x: Double) -> Double {
        guard x.isFinite else { return x }
        let f = x.rounded(.down)
        return x - f >= 0.5 ? f + 1 : f
    }

    /// The original's rint: halves to even, otherwise Math.round.
    @inline(__always) static func rint(_ n: Double) -> Int {
        let low = n.rounded(.down)
        if n - low == 0.5 {
            let l = Int(low)
            return l + (l % 2)
        }
        return Int(round(n))
    }

    /// Math.max of two numbers (NaN if either is NaN).
    @inline(__always) static func max(_ a: Double, _ b: Double) -> Double {
        if a.isNaN || b.isNaN { return .nan }
        return a > b ? a : (b > a ? b : (a == 0 && b == 0 ? (a.sign == .minus ? b : a) : a))
    }

    /// Math.min of two numbers (NaN if either is NaN).
    @inline(__always) static func min(_ a: Double, _ b: Double) -> Double {
        if a.isNaN || b.isNaN { return .nan }
        return a < b ? a : (b < a ? b : (a == 0 && b == 0 ? (a.sign == .minus ? a : b) : a))
    }

    /// `x || 0` for a number: NaN and ±0 become 0.
    @inline(__always) static func orZero(_ x: Double) -> Double { x.isNaN ? 0 : x }

    /// Math.hypot (V8 and JavaScriptCore: scaled, Kahan-compensated sum).
    static func hypot(_ v: [Double]) -> Double {
        var mx = 0.0
        var nan = false
        for x in v {
            if x.isNaN { nan = true } else if Swift.abs(x) > mx { mx = Swift.abs(x) }
        }
        if mx == .infinity { return .infinity }
        if nan { return .nan }
        if mx == 0 { return 0 }
        var sum = 0.0, comp = 0.0
        for x in v {
            let n = Swift.abs(x) / mx
            let summand = n * n - comp
            let prelim = sum + summand
            comp = (prelim - sum) - summand
            sum = prelim
        }
        return sum.squareRoot() * mx
    }

    /// The original's median: finite values only; NaN when there are none.
    static func median(_ a: [Double]) -> Double {
        var v = a.filter { $0.isFinite }
        guard !v.isEmpty else { return .nan }
        v.sort()
        let m = v.count >> 1
        return v.count % 2 == 1 ? v[m] : (v[m - 1] + v[m]) / 2
    }
}

/// A 3D point (x right, y depth, z up).
struct V3: Equatable {
    var x: Double, y: Double, z: Double
    init(_ x: Double, _ y: Double, _ z: Double) { self.x = x; self.y = y; self.z = z }
    static func - (a: V3, b: V3) -> V3 { V3(a.x - b.x, a.y - b.y, a.z - b.z) }
    var mag: Double { JS.hypot([x, y, z]) }
    func dist(_ o: V3) -> Double { (self - o).mag }
    func mid(_ o: V3) -> V3 { V3((x + o.x) / 2, (y + o.y) / 2, (z + o.z) / 2) }
}

/// An image point (pixels, top-left origin).
struct P2: Equatable {
    var x: Double, y: Double
    init(_ x: Double, _ y: Double) { self.x = x; self.y = y }
}

// MARK: - Labels

enum SideLabel: Int, CaseIterable, Codable {
    case rearing = 0, bodyGrooming, faceGrooming, turning, walking, edgeSniffing, immobility, sniffing, unscored

    /// Names exactly as the original exports them.
    static let names = ["Rearing", "Body grooming", "Face grooming", "Turning", "Walking", "Edge sniffing", "Immobility", "Sniffing", "Unscored"]
    var name: String { Self.names[rawValue] }

    /// Keys used for reviewer edits and exports.
    var key: String {
        switch self {
        case .rearing: return "rearing"
        case .bodyGrooming: return "body_grooming"
        case .faceGrooming: return "face_grooming"
        case .turning: return "turning"
        case .walking: return "walking"
        case .edgeSniffing: return "edge_sniffing"
        case .immobility: return "immobility"
        case .sniffing: return "sniffing"
        case .unscored: return "unscored"
        }
    }

    init?(key: String) {
        guard let l = SideLabel.allCases.first(where: { $0.key == key }) else { return nil }
        self = l
    }

    init?(name: String) {
        let n = name.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "*", with: "")
        guard let i = Self.names.firstIndex(of: n) else { return nil }
        self.init(rawValue: i)
    }

    var isGrooming: Bool { self == .bodyGrooming || self == .faceGrooming }
}

// MARK: - Lifter

/// The 2D → 3D lifter (side8_lifter_v0): a 17 → 256 → 256 → 256 → 42 ReLU network.
final class SideLifter {
    static let resourceName = "SideLifterV0"
    let name: String
    let keys: [String]
    let mx: [Double], sx: [Double], mt: [Double], st: [Double]
    let nominal: Double
    /// SHA-256 of the original weights, as recorded by the training code.
    let sourceSHA256: String
    private let layers: [(w: [Float], b: [Float], nin: Int, nout: Int)]

    enum LoadError: LocalizedError {
        case missing, malformed(String)
        var errorDescription: String? {
            switch self {
            case .missing: return "SideLifterV0.bin is missing from the app."
            case .malformed(let s): return "SideLifterV0.bin is damaged (\(s))."
            }
        }
    }

    private struct Header: Decodable {
        var name: String
        var keys: [String]
        var mx: [Double], sx: [Double], mt: [Double], st: [Double]
        var nominal: Double
        var sha256: String
        var layers: [[Int]]
    }

    /// The lifter shipped in the app (loaded once).
    static func bundled() throws -> SideLifter {
        lock.lock()
        defer { lock.unlock() }
        if let l = cached { return l }
        var url = Bundle.main.url(forResource: resourceName, withExtension: "bin")
        if url == nil, let p = ProcessInfo.processInfo.environment["RL_SIDE_LIFTER"] { url = URL(fileURLWithPath: p) }
        guard let url, let data = try? Data(contentsOf: url) else { throw LoadError.missing }
        let l = try SideLifter(data: data)
        cached = l
        return l
    }
    private static var cached: SideLifter?
    private static let lock = NSLock()

    init(data: Data) throws {
        let bytes = [UInt8](data)
        guard bytes.count > 12, Array(bytes[0..<4]) == Array("RLSL".utf8) else { throw LoadError.malformed("magic") }
        func u32(_ o: Int) -> Int { Int(bytes[o]) | Int(bytes[o + 1]) << 8 | Int(bytes[o + 2]) << 16 | Int(bytes[o + 3]) << 24 }
        guard u32(4) == 1 else { throw LoadError.malformed("version") }
        let hl = u32(8)
        guard hl > 0, 12 + hl <= bytes.count else { throw LoadError.malformed("header") }
        let h = try JSONDecoder().decode(Header.self, from: Data(bytes[12..<(12 + hl)]))
        guard h.keys.count == 14, h.mx.count == 17, h.sx.count == 17, h.mt.count == 42, h.st.count == 42,
              h.layers.first?.first == 17, h.layers.last?.last == 42 else { throw LoadError.malformed("shape") }
        var o = 12 + hl
        var ls: [(w: [Float], b: [Float], nin: Int, nout: Int)] = []
        var prev = 17
        for l in h.layers {
            guard l.count == 2, l[0] == prev, l[1] > 0 else { throw LoadError.malformed("layers") }
            let nw = l[0] * l[1], nb = l[1]
            guard o + 4 * (nw + nb) <= bytes.count else { throw LoadError.malformed("truncated") }
            func floats(_ n: Int) -> [Float] {
                var out = [Float](repeating: 0, count: n)
                for i in 0..<n {
                    let b = o + 4 * i
                    out[i] = Float(bitPattern: UInt32(bytes[b]) | UInt32(bytes[b + 1]) << 8 | UInt32(bytes[b + 2]) << 16 | UInt32(bytes[b + 3]) << 24)
                }
                o += 4 * n
                return out
            }
            let w = floats(nw)
            let b = floats(nb)
            ls.append((w, b, l[0], l[1]))
            prev = l[1]
        }
        guard o == bytes.count else { throw LoadError.malformed("size") }
        name = h.name
        keys = h.keys
        mx = h.mx; sx = h.sx; mt = h.mt; st = h.st
        nominal = h.nominal
        sourceSHA256 = h.sha256
        layers = ls
    }

    /// 14 joints × (x, depth, height) in the body frame, scaled to `scale`.
    func predict(_ x: [Double], scale: Double) -> [V3] {
        var a = [Float](repeating: 0, count: x.count)
        for i in 0..<x.count { a[i] = Float((x[i] - mx[i]) / sx[i]) }
        for (k, l) in layers.enumerated() {
            var out = [Float](repeating: 0, count: l.nout)
            l.w.withUnsafeBufferPointer { w in
                out.withUnsafeMutableBufferPointer { out in
                    for i in 0..<l.nin {
                        let v = a[i]
                        if v == 0 { continue }
                        let vd = Double(v)
                        var o = i * l.nout
                        for j in 0..<l.nout {
                            out[j] = Float(Double(out[j]) + vd * Double(w[o]))
                            o += 1
                        }
                    }
                }
            }
            let last = k == layers.count - 1
            for j in 0..<l.nout {
                let s = Double(out[j]) + Double(l.b[j])
                out[j] = Float(last ? s : JS.max(0, s))
            }
            a = out
        }
        return (0..<14).map { j in
            let c = (0..<3).map { d -> Double in
                let i = j * 3 + d
                return (Double(a[i]) * st[i] + mt[i]) * scale
            }
            return V3(c[0], c[1], c[2])
        }
    }
}

// MARK: - Engine

enum SideViewEngine {
    /// Side8 keypoints, in the model's output order.
    static let keypoints = ["nose", "ear_left", "ear_right", "front_paw_left", "front_paw_right", "back_paw_left", "back_paw_right", "tail_base"]
    /// Side8 keypoint → joint of the 14-point skeleton.
    static let map = [0, 1, 2, 10, 11, 12, 13, 9]
    /// Points used only when present (nose, forepaws); the others are needed for the floor fit.
    static let optional: Set<Int> = [0, 3, 4]

    struct Options: Equatable {
        var width: Int
        var height: Int
        /// Horizontal field of view of the camera (degrees).
        var hfov: Double = 65
        /// Camera height above the floor (mm); 0 = nominal scale.
        var cameraHeight: Double = 0
    }

    struct Frame {
        var neck: Double
        var speed: Double
        var turn: Double
        var angle: Double
        var auto: SideLabel
        var human: SideLabel? = nil
        /// 0 all eight points, 1 an optional point missing, 2 the whole frame interpolated.
        var quality: Int = 0
    }

    struct Calibration: Codable, Equatable {
        var k: Double
        var scale: Double
        var bl: Double
        var z0: Double
        var focal: Double
        var nominalScale: Bool
    }

    struct Lifted {
        var fps: Double
        var frames: [Frame]
        /// Source time axis when the frames are not evenly spaced (1.5.1): the start of every frame
        /// from the first one (s) plus the end of the last; nil for constant-rate recordings.
        var clock: [Double]? = nil
        /// Smoothed skeleton per frame: 14 joints × (x, y, z) as Float32 (mm).
        var xyz: [[Float]]
        var calibration: Calibration
        var n: Int { frames.count }
        func joint(_ i: Int, _ j: Int) -> V3 { V3(Double(xyz[i][3 * j]), Double(xyz[i][3 * j + 1]), Double(xyz[i][3 * j + 2])) }
    }

    enum EngineError: LocalizedError {
        case settings, noFloor, noGeometry, invalid3D, trunk, tooFew
        var errorDescription: String? {
            switch self {
            case .settings: return "Check image size, field of view and camera height."
            case .noFloor: return "No reliable floor fit. Check framing, ears, hind paws, tail base and horizon."
            case .noGeometry: return "No valid geometry. Check the camera and tracking."
            case .invalid3D: return "Invalid 3D estimate."
            case .trunk: return "Could not estimate trunk length."
            case .tooFew: return "Too few frames."
            }
        }
    }

    /// Linear interpolation of the gaps (ends held), then a Gaussian of `sigma` frames (edges clamped).
    static func gaussFill(_ input: [Double], sigma: Int) throws -> [Double] {
        var a = input
        let n = a.count
        let radius = sigma * 3
        let w = (0..<(radius * 2 + 1)).map { j -> Double in
            let z = Double(j - radius) / Double(sigma)
            return Foundation.exp(-0.5 * (z * z))
        }
        let sum = w.reduce(0, +)
        var prior = -1
        for i in 0..<n where a[i].isFinite {
            if prior < 0 {
                for j in 0..<i { a[j] = a[i] }
            } else {
                var j = prior + 1
                while j < i {
                    a[j] = a[prior] + (a[i] - a[prior]) * (Double(j - prior) / Double(i - prior))
                    j += 1
                }
            }
            prior = i
        }
        if prior < 0 { throw EngineError.noGeometry }
        if prior + 1 < n { for j in (prior + 1)..<n { a[j] = a[prior] } }
        return (0..<n).map { i in
            var v = 0.0
            for j in 0..<w.count {
                let idx = Swift.min(Swift.max(i + j - radius, 0), n - 1)
                v = v + w[j] * a[idx]
            }
            return v / sum
        }
    }

    /// 8 points per frame (nil = missing or confidence < 0.5) → 3D skeleton, then frame labels.
    static func lift(points p: [[P2?]], fps: Double, options opt: Options, lifter net: SideLifter,
                     clock: [Double]? = nil, progress: ((Double) -> Void)? = nil) throws -> Lifted {
        let n = p.count
        guard n >= 3 else { throw EngineError.tooFew }
        let W = opt.width, H = opt.height, hfov = opt.hfov, cam = opt.cameraHeight
        guard W > 0, H > 0, hfov > 0, hfov < 180, cam.isFinite, cam >= 0 else { throw EngineError.settings }
        let cx = Double(W) / 2, cy = Double(H) / 2
        let f = cx / Foundation.tan(hfov * Double.pi / 360)
        func d2(_ a: P2, _ b: P2) -> Double { JS.hypot([a.x - b.x, a.y - b.y]) }
        func m2(_ a: P2, _ b: P2) -> P2 { P2((a.x + b.x) / 2, (a.y + b.y) / 2) }

        let raw: [Double] = p.map { a in
            guard [1, 2, 5, 6, 7].allSatisfy({ a[$0] != nil }), let l = a[5], let r = a[6] else { return .nan }
            return JS.max(l.y, r.y)
        }
        let dy: [Double] = (0..<n).map { i in
            JS.median((0..<5).map { j in raw[Swift.min(Swift.max(i + j - 2, 0), n - 1)] }) - cy
        }
        var pairs: [(Double, Double)] = []
        for i in 0..<n where raw[i].isFinite && dy[i].isFinite {
            let a = p[i]
            pairs.append((dy[i], d2(m2(a[1]!, a[2]!), a[7]!)))
        }
        let nonPositive = pairs.filter { $0.0 <= 0 }.count
        if pairs.isEmpty || Double(nonPositive) > Double(pairs.count) * 0.01 { throw EngineError.noFloor }
        var best = Double.infinity, k = 0.0
        for j in 0...790 {
            let c = 0.05 + Double(j) * 0.005
            var loss = 0.0
            for (d, b) in pairs {
                let r = b - c * d
                loss += r > 0 ? 0.95 * r : -0.05 * r
            }
            if loss < best { k = c; best = loss }
        }
        let scale = cam != 0 ? k * cam : net.nominal
        let hc = scale / k

        var rel: [[V3]?] = []
        var roots: [Double] = []
        var quality: [Int] = []
        rel.reserveCapacity(n); roots.reserveCapacity(n); quality.reserveCapacity(n)
        for i in 0..<n {
            if i % 1200 == 0 { progress?(Double(i) / Double(n)) }
            let a = p[i]
            let s = dy[i] * k
            if !raw[i].isFinite || !(s > 0) {
                quality.append(2); roots.append(.nan); rel.append(nil)
                continue
            }
            quality.append(a.allSatisfy { $0 != nil } ? 0 : 1)
            let tb = a[7]!
            var x: [Double] = []
            x.reserveCapacity(17)
            for j in 0..<7 {
                if let v = a[j] { x.append((v.x - tb.x) / s); x.append((tb.y - v.y) / s) } else { x.append(0); x.append(0) }
            }
            for j in [0, 3, 4] { x.append(a[j] != nil ? 1 : 0) }
            let angle = Foundation.atan((tb.x - cx) / f)
            let cs = Foundation.cos(angle), sn = Foundation.sin(angle)
            let q = net.predict(x, scale: scale).map { u in V3(u.x * cs + u.y * sn, -u.x * sn + u.y * cs, u.z) }
            rel.append(q)
            roots.append(JS.median([5, 6, 7].map { j -> Double in
                let pt = a[j]!
                let m = map[j]
                return f * (hc - q[m].z) / (pt.y - cy) - q[m].y
            }))
        }
        let root = try gaussFill(roots, sigma: 4)
        var xyz: [[V3]?] = []
        xyz.reserveCapacity(n)
        for i in 0..<n {
            guard let q = rel[i] else { xyz.append(nil); continue }
            let a = p[i]
            let x0 = (a[7]!.x - cx) * root[i] / f
            var world = q.map { V3($0.x + x0, $0.y + root[i], $0.z) }
            for (j, m) in map.enumerated() {
                guard let pt = a[j] else { continue }
                let z = world[m].y
                world[m] = V3((pt.x - cx) * z / f, z, hc - (pt.y - cy) * z / f)
            }
            xyz.append(world)
        }
        var sm = [[Float]](repeating: [Float](repeating: 0, count: 42), count: n)
        for j in 0..<14 {
            for d in 0..<3 {
                let v = try gaussFill(xyz.map { q -> Double in
                    guard let q else { return .nan }
                    return d == 0 ? q[j].x : (d == 1 ? q[j].y : q[j].z)
                }, sigma: 1)
                for i in 0..<n { sm[i][3 * j + d] = Float(v[i]) }
            }
        }
        for row in sm {
            for j in 0..<14 {
                let y = Double(row[3 * j + 1])
                if !(y > 0) || !row[3 * j].isFinite || !row[3 * j + 1].isFinite || !row[3 * j + 2].isFinite { throw EngineError.invalid3D }
            }
        }
        progress?(1)
        let q = sm.map { r in (0..<14).map { j in V3(Double(r[3 * j]), Double(r[3 * j + 1]), Double(r[3 * j + 2])) } }
        var (frames, bl, z0) = try clock.map { try classifyTimed(q, fps: fps, clock: $0) } ?? classify(q, fps: fps)
        for i in 0..<n { frames[i].quality = quality[i] }
        return Lifted(fps: fps, frames: frames, clock: clock, xyz: sm,
                      calibration: Calibration(k: k, scale: scale, bl: bl, z0: z0, focal: f, nominalScale: cam == 0))
    }

    /// Frames that are not evenly spaced (1.5.1, classifyTimed): only the classifier sees a uniform
    /// grid. The smoothed skeleton is interpolated linearly in time onto n samples from the first to
    /// the last frame time; labels come back from the nearest grid sample, speed, turn and angle
    /// by linear interpolation, the neck height from the frame's own skeleton. `clock` has n + 1
    /// entries (frame starts from 0, then the end of the last frame); `fps` = (n − 1) / clock[n − 1].
    static func classifyTimed(_ q: [[V3]], fps: Double, clock: [Double]) throws -> (frames: [Frame], bl: Double, z0: Double) {
        let n = q.count
        guard n >= 3, clock.count == n + 1 else { throw EngineError.tooFew }
        var k = 0
        var grid: [[V3]] = []
        grid.reserveCapacity(n)
        for i in 0..<n {
            let t = Double(i) / fps
            while k < n - 2 && clock[k + 1] < t { k += 1 }
            let w = Swift.min(1, Swift.max(0, (t - clock[k]) / (clock[k + 1] - clock[k])))
            let a = q[k], b = q[k + 1]
            grid.append((0..<a.count).map { j in
                V3(a[j].x + (b[j].x - a[j].x) * w, a[j].y + (b[j].y - a[j].y) * w, a[j].z + (b[j].z - a[j].z) * w)
            })
        }
        let (uniform, bl, z0) = try classify(grid, fps: fps)
        var frames: [Frame] = []
        frames.reserveCapacity(n)
        for i in 0..<n {
            let x = Swift.min(Double(n - 1), Swift.max(0, clock[i] * fps))
            let j = Int(x.rounded(.down)), w = x - Double(j)
            let near = uniform[Int(JS.round(x))]
            let b = Swift.min(n - 1, j + 1)
            func mix(_ a: Double, _ c: Double, _ fallback: Double) -> Double {
                a.isFinite && c.isFinite ? a + (c - a) * w : fallback
            }
            frames.append(Frame(neck: (q[i][3].z - z0) / bl,
                                speed: mix(uniform[j].speed, uniform[b].speed, near.speed),
                                turn: mix(uniform[j].turn, uniform[b].turn, near.turn),
                                angle: mix(uniform[j].angle, uniform[b].angle, near.angle),
                                auto: near.auto))
        }
        return (frames, bl, z0)
    }

    // MARK: Rules (Side8 V1.3.1, no-edge preset)

    struct Run { var s: Int; var e: Int; var l: Int }

    static func runs(_ a: [Int]) -> [Run] {
        var out: [Run] = []
        var i = 0
        while i < a.count {
            var j = i + 1
            while j < a.count && a[i] == a[j] { j += 1 }
            out.append(Run(s: i, e: j, l: a[i]))
            i = j
        }
        return out
    }

    /// Runs where `f` holds.
    static func regions(_ a: [Int], _ f: (Int) -> Bool) -> [Run] {
        runs(a.map { f($0) ? 1 : 0 }).filter { $0.l != 0 }
    }

    private static func groom(_ l: Int) -> Bool { l == 1 || l == 2 }

    static func classify(_ q: [[V3]], fps: Double) throws -> (frames: [Frame], bl: Double, z0: Double) {
        let n = q.count
        let w = JS.rint(0.5 * fps) | 1, h = w >> 1
        let k1 = Swift.max(1, JS.rint(0.1 * fps)), k2 = Swift.max(1, JS.rint(0.2 * fps))
        let z0 = JS.median(q.flatMap { [$0[12].z, $0[13].z] })
        let bl = JS.median(q.map { a in (0..<6).reduce(0.0) { $0 + a[$1 + 3].dist(a[$1 + 4]) } })
        guard bl > 0 else { throw EngineError.trunk }
        let axis = q.map { $0[3] - $0[9] }
        let head = axis.map { Foundation.atan2($0.y, $0.x) * 180 / Double.pi }
        let handMedian = JS.median((0..<n).map { i -> Double in
            let u = q[i][1] - q[i][2]
            return -u.x * axis[i].y + u.y * axis[i].x
        })
        let hand: Double = {
            guard handMedian.isFinite, handMedian != 0 else { return 1 }
            return handMedian > 0 ? 1 : -1
        }()
        func roll(_ v: [Double]) -> [Double] {
            (0..<n).map { i in JS.median(Array(v[Swift.max(0, i - h)..<Swift.min(n, i + h + 1)])) }
        }
        let hs = roll(q.map { a -> Double in
            let em = a[1].mid(a[2])
            let u = a[0] - em, v = em - a[9]
            let dot = u.x * v.x + u.y * v.y + u.z * v.z
            let c = Swift.min(Swift.max(dot / JS.max(1e-9, u.mag * v.mag), -1), 1)
            return Foundation.acos(c) * 180 / Double.pi
        })
        func osc(_ j: Int, _ ref: Int) -> [Double] {
            var v = [Double](repeating: .nan, count: n)
            for i in 1..<Swift.max(1, n) {
                let now: V3 = q[i][j] - q[i][ref]
                let before: V3 = q[i - 1][j] - q[i - 1][ref]
                let d: Double = now.dist(before)
                v[i] = d * fps / bl
            }
            return roll(v)
        }
        let lh = osc(12, 9), rh = osc(13, 9), lf = osc(10, 3), rf = osc(11, 3)
        let motion = roll((0..<n).map { i -> Double in
            guard i >= k1 && i < n - k1 else { return .nan }
            return JS.median((0..<14).map { j in q[i + k1][j].dist(q[i - k1][j]) * fps / (Double(2 * k1) * bl) })
        })
        var plain: [Int] = [], raw: [Int] = []
        plain.reserveCapacity(n); raw.reserveCapacity(n)
        var frames: [Frame] = []
        frames.reserveCapacity(n)
        func trunk(_ b: [V3]) -> V3 { let m = b[3].mid(b[9]); return V3(m.x, m.y, 0) }
        func trunkDist(_ a: [V3], _ b: [V3]) -> Double {
            let p = trunk(a), r = trunk(b)
            return JS.hypot([p.x - r.x, p.y - r.y])
        }
        for i in 0..<n {
            let a = q[i]
            var speed = Double.nan, turn = Double.nan, noseSpeed = Double.nan
            let dt = Double(2 * k2) / fps
            if i >= k2 && i < n - k2 {
                let next = q[i + k2], prev = q[i - k2]
                speed = trunkDist(next, prev) / (bl * dt)
                noseSpeed = next[0].dist(prev[0]) / (bl * dt)
                let d = (head[i + k2] - head[i - k2] + 540).truncatingRemainder(dividingBy: 360) - 180
                turn = d * hand / dt
            }
            let neck = (a[3].z - z0) / bl, nt = a[0].dist(a[9]) / bl, angle = hs[i]
            let rear = (JS.min(a[10].z, a[11].z) - z0) / bl > 0.05 && neck > 0.45 && nt > 1
            let still = JS.orZero(speed) < 0.30
            let nearest = [8, 9, 12, 13].map { a[$0].dist(a[0]) }.reduce(Double.infinity) { JS.min($0, $1) }
            let body = still && (nt < 0.60 || nearest / bl < 0.25 || angle > 110)
            let face = still && JS.max(a[10].dist(a[0]), a[11].dist(a[0])) / bl < 0.30 && angle > 80 && nt < 99
                && JS.orZero(JS.max(lf[i], rf[i])) > -1
            let base: Int = rear ? 0 : (Swift.abs(turn) > 45 ? 3 : (speed > 0.25 && JS.max(lh[i], rh[i]) > 0.45 ? 4 : (motion[i] < 0.07 && noseSpeed < 0.2 ? 6 : 7)))
            plain.append(base)
            raw.append(rear ? 0 : (body ? 1 : (face ? 2 : base)))
            frames.append(Frame(neck: neck, speed: speed, turn: turn, angle: angle, auto: SideLabel(rawValue: base)!))
        }

        func smooth(_ x: [Int]) -> [Int] {
            let half = (Swift.max(1, JS.rint(0.6 * fps)) | 1) >> 1
            var result = (0..<n).map { i -> Int in
                var c = [Double](repeating: 0, count: 8)
                c[x[i]] = 0.5
                for j in Swift.max(0, i - half)..<Swift.min(n, i + half + 1) { c[x[j]] += 1 }
                var best = 0
                for k in 1..<8 where c[k] > c[best] { best = k }
                return best
            }
            let minRun = JS.rint(0.5 * fps)
            for r in runs(result) where r.s > 0 && r.e - r.s < minRun {
                let v = result[r.s - 1]
                for k in r.s..<r.e { result[k] = v }
            }
            return result
        }
        func extendRears(_ x: inout [Int]) {
            let m = JS.rint(0.25 * fps)
            for r in regions(x, { $0 == 0 }) {
                var a = r.s, b = r.e
                while a > 0 && r.s - a < m && frames[a - 1].neck > 0.4 { a -= 1 }
                while b < n && b - r.e < m && frames[b].neck > 0.4 { b += 1 }
                for k in a..<b { x[k] = 0 }
            }
        }
        var alt = smooth(plain)
        extendRears(&alt)
        var lab = smooth(raw)
        let rr = regions(lab, groom)
        if rr.count > 1 {
            let bridge = JS.rint(fps)
            for i in 1..<rr.count {
                let a = rr[i - 1].e, b = rr[i].s
                if b - a <= bridge && lab[a..<b].allSatisfy({ $0 == 6 || $0 == 7 }) {
                    let v = lab[a - 1]
                    for k in a..<b { lab[k] = v }
                }
            }
        }
        func restore(_ a: Int, _ b: Int) { if a < b { for i in a..<b { lab[i] = alt[i] } } }
        let shortGroom = JS.rint(1.5 * fps)
        for r in regions(lab, groom) where r.e - r.s < shortGroom { restore(r.s, r.e) }
        extendRears(&lab)
        let src = lab
        func ok(_ i: Int) -> Bool { hs[i] > 80 && JS.orZero(frames[i].speed) < 0.60 && src[i] > 2 }
        let reach = JS.rint(fps), minCore = JS.rint(0.5 * fps)
        for r in regions(src, groom) {
            var a = r.s, b = r.e
            while a > 0 && r.s - a < reach && ok(a - 1) { a -= 1 }
            while b < n && b - r.e < reach && ok(b) { b += 1 }
            if a < r.s { for k in a..<r.s { lab[k] = src[r.s] } }
            if r.e < b { for k in r.e..<b { lab[k] = src[r.e - 1] } }
            var u = a, v = b
            while u < v && hs[u] <= 80 { u += 1 }
            while v > u && hs[v - 1] <= 80 { v -= 1 }
            if v - u >= minCore { restore(a, u); restore(v, b) }
        }
        for i in 0..<n { frames[i].auto = SideLabel(rawValue: groom(lab[i]) ? lab[i] : alt[i])! }
        return (frames, bl, z0)
    }
}
