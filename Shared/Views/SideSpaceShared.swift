// SideSpaceShared.swift — the drawing of the open-field side view's spatial views, shared by the
// Mac and the iPhone apps (1.5): the per-frame model and frame clock, the orthographic 3D floor
// scene, the floor-map layers (path, cached heatmap image, playhead), the colour bar and the map
// style editor, and the frame-signal curves. Each app adds its own layout and input (mouse or touch).
// Compiled only where SwiftUI exists (the Linux core tests leave it out).

#if canImport(SwiftUI)
import SwiftUI

// MARK: - Model and clock

/// The per-frame spatial data of one analysis, built in the background.
@MainActor
final class SideSpatialModel: ObservableObject {
    @Published private(set) var spatial: SideSpatial?
    @Published private(set) var failure: String?
    @Published private(set) var loading = false
    private var key: String?
    private var task: Task<Void, Never>?

    /// (Re)builds when the analysis changed (parameters, review edits, human labels).
    func load(session s: Session, track: PoseTrack, analyzedAt: Date?) {
        let k = "\(s.id)|\(analyzedAt?.timeIntervalSince1970 ?? 0)|\(track.safeFrameCount)"
        guard k != key else { return }
        key = k
        task?.cancel()
        loading = true
        failure = nil
        let params = s.params.side, overrides = s.eventOverrides ?? [:]
        task = Task { [weak self] in
            let out = await Task.detached(priority: .userInitiated) { () -> (SideSpatial?, String?) in
                do {
                    let c = try SideViewAnalyzer.compute(track: track, params: params, overrides: overrides)
                    return (try SideSpatial.make(c), nil)
                } catch let f as SideViewAnalyzer.Failure {
                    return (nil, L(f.errorDescription ?? "", f.zh))
                } catch {
                    return (nil, error.localizedDescription)
                }
            }.value
            guard let self, !Task.isCancelled else { return }
            self.loading = false
            self.spatial = out.0
            self.failure = out.1
        }
    }

    func release() {
        task?.cancel()
        task = nil
        key = nil
        spatial = nil
        loading = false
    }
}

/// The analysed frame under the playhead, published only when it changes.
@MainActor
final class SideFrameClock: ObservableObject {
    @Published private(set) var frame = 0
    func set(_ f: Int) { if f != frame { frame = f } }
}


enum SideOrbitMode: Int, CaseIterable, Identifiable {
    case camera, side, top, iso, free
    var id: Int { rawValue }
    var title: String {
        switch self {
        case .camera: return L("Camera", "相机")
        case .side: return L("Side", "侧面")
        case .top: return L("Top", "俯视")
        case .iso: return "3D"
        case .free: return L("Free", "自由")
        }
    }
}

struct SideOrbitSettings: Equatable {
    var mode = SideOrbitMode.iso
    var follow = true
    var zoom = 1.0
    var yaw = -35.0
    var pitch = 28.0
    var shadow = true
    var trail = true

    func angles(camera: Double) -> (Double, Double) {
        switch mode {
        case .camera: return (0, camera)
        case .side: return (-90, 0)
        case .top: return (0, 90)
        case .iso: return (-35, 28)
        case .free: return (yaw, pitch)
        }
    }

    mutating func scale(_ factor: Double) { zoom = min(6, max(0.4, zoom * factor)) }
}


/// Orthographic projection of the floor scene (port of the original FloorProjection).
struct SideFloorProjection {
    let cx: Double, cy: Double, cz: Double
    let ca: Double, sa: Double, ce: Double, se: Double
    let width: Double, height: Double, gain: Double

    init(spatial d: SideSpatial, frame q: [Float], settings: SideOrbitSettings, size: CGSize) {
        let b = d.bounds
        let (a, e) = settings.angles(camera: d.cameraPitch)
        let co = cos(a * .pi / 180), si = sin(a * .pi / 180)
        let up = sin(e * .pi / 180), face = cos(e * .pi / 180)
        ca = co; sa = si; ce = face; se = up
        width = Double(size.width); height = Double(size.height)
        cx = settings.follow ? (Double(q[9]) + Double(q[27])) / 2 : (b[0] + b[1]) / 2
        cy = settings.follow ? (Double(q[10]) + Double(q[28])) / 2 : (b[2] + b[3]) / 2
        cz = settings.follow ? 0.64 * d.bl : (d.top + d.bottom) / 2
        let dx = b[1] - b[0], dy = b[3] - b[2]
        let spanX = settings.follow ? 3.15 * d.bl : abs(co) * dx + abs(si) * dy
        let spanY = settings.follow ? 2.65 * d.bl : (abs(si) * dx + abs(co) * dy) * up + (d.top - d.bottom) * face
        gain = max(0.001, min((Double(size.width) - 26) / max(spanX, 1e-6), (Double(size.height) - 58) / max(spanY, 1e-6))) * settings.zoom
    }

    func project(_ x: Double, _ y: Double, _ z: Double) -> CGPoint {
        let u = (x - cx) * ca - (y - cy) * sa
        let v = ((x - cx) * sa + (y - cy) * ca) * se + (z - cz) * ce
        return CGPoint(x: width / 2 + u * gain, y: height / 2 - v * gain)
    }
}

/// Skeleton edges of the 14 joints (nose, ears, neck, spine, tail base, paws).
let sideSkeletonEdges = [(0, 1), (0, 2), (1, 2), (1, 3), (2, 3), (3, 4), (4, 5), (5, 6), (6, 7), (7, 8), (8, 9), (4, 10), (4, 11), (7, 12), (7, 13)]


struct SideWorldDrawing {
    let p: SideFloorProjection
    let spatial: SideSpatial

    private func line(_ a: CGPoint, _ b: CGPoint) -> Path {
        var path = Path(); path.move(to: a); path.addLine(to: b); return path
    }

    func draw(_ ctx: inout GraphicsContext, frame: Int, q: [Float], settings: SideOrbitSettings, bridges: Bool) {
        floor(&ctx)
        mouse(&ctx, q: q, frame: frame, settings: settings, bridges: bridges)
        axes(&ctx)
    }

    func floor(_ ctx: inout GraphicsContext) {
        let b = spatial.bounds
        var plate = Path()
        plate.move(to: p.project(b[0], b[2], 0))
        plate.addLine(to: p.project(b[1], b[2], 0))
        plate.addLine(to: p.project(b[1], b[3], 0))
        plate.addLine(to: p.project(b[0], b[3], 0))
        plate.closeSubpath()
        ctx.fill(plate, with: .color(.cyan.opacity(0.06)))
        var grid = Path()
        let step = spatial.grid * max(1, (max(b[1] - b[0], b[3] - b[2]) / (spatial.grid * 200)).rounded(.up))
        if p.se > 0.001 {
            for x in stride(from: b[0], through: b[1], by: step) { grid.addPath(line(p.project(x, b[2], 0), p.project(x, b[3], 0))) }
            for y in stride(from: b[2], through: b[3], by: step) { grid.addPath(line(p.project(b[0], y, 0), p.project(b[1], y, 0))) }
        } else {
            grid.addPath(plate)
        }
        ctx.stroke(grid, with: .color(.cyan.opacity(0.23)), lineWidth: 0.8)
    }

    func axes(_ ctx: inout GraphicsContext) {
        for (name, dx, dy, color) in [("X", p.ca, -p.sa * p.se, Color.cyan), ("Y", -p.sa, -p.ca * p.se, Color.mint), ("Z", 0.0, -p.ce, Color.orange)] {
            guard hypot(dx, dy) > 0.12 else { continue }
            let o = CGPoint(x: 36, y: p.height - 36)
            ctx.stroke(line(o, CGPoint(x: 36 + dx * 21, y: p.height - 36 + dy * 21)), with: .color(color), lineWidth: 1.7)
            ctx.draw(Text(name).font(.system(size: 10, weight: .bold)).foregroundColor(color), at: CGPoint(x: 36 + dx * 30, y: p.height - 36 + dy * 30))
        }
        let bar: Double = 20 * p.gain <= p.width * 0.38 ? 20 : 5
        let x = p.width - 12, y = p.height - 12
        ctx.stroke(line(CGPoint(x: x - bar * p.gain, y: y), CGPoint(x: x, y: y)), with: .color(.white), lineWidth: 2)
        let label = "\(Int(bar)) mm" + (spatial.nominal ? L(" · nominal", " · 名义尺度") : "")
        ctx.draw(Text(label).font(.caption2).foregroundColor(.white), at: CGPoint(x: x, y: y - 6), anchor: .bottomTrailing)
    }

    func mouse(_ ctx: inout GraphicsContext, q: [Float], frame: Int, settings: SideOrbitSettings, bridges: Bool) {
        func joint(_ i: Int) -> (Double, Double, Double) { (Double(q[3 * i]), Double(q[3 * i + 1]), Double(q[3 * i + 2])) }
        let xy = (0..<14).map { i -> CGPoint in let j = joint(i); return p.project(j.0, j.1, j.2) }
        if settings.shadow && p.se < 0.99 {
            let flat = (0..<14).map { i -> CGPoint in let j = joint(i); return p.project(j.0, j.1, 0) }
            var cast = Path()
            for (i, j) in sideSkeletonEdges { cast.addPath(line(flat[i], flat[j])) }
            ctx.stroke(cast, with: .color(.black.opacity(0.55)), style: StrokeStyle(lineWidth: 5, lineCap: .round))
            for j in [0, 3, 10, 11] {
                ctx.stroke(line(xy[j], flat[j]), with: .color(.white.opacity(0.32)), style: StrokeStyle(lineWidth: 0.8, dash: [2, 3]))
            }
        }
        if settings.trail {
            let first = min(frame, spatial.frame(at: spatial.time(of: frame) - 1.5))
            var trace = Path()
            var previous = false
            if first <= frame {
                for i in first...frame {
                    let r = spatial.frames[i]
                    guard r.noseSeen, r.usable else { previous = false; continue }
                    let t = p.project(r.nose.x, r.nose.y, r.nose.z)
                    if previous { trace.addLine(to: t) } else { trace.move(to: t) }
                    previous = true
                }
            }
            ctx.stroke(trace, with: .color(.yellow.opacity(0.7)), lineWidth: 1.5)
            if bridges {
                for gap in spatial.gaps where gap.before >= first && gap.after <= frame {
                    guard spatial.frames[gap.before].noseSeen && spatial.frames[gap.after].noseSeen else { continue }
                    var patch = Path()
                    for i in gap.before...gap.after {
                        let n = spatial.frames[i].nose
                        let t = p.project(n.x, n.y, n.z)
                        if i == gap.before { patch.move(to: t) } else { patch.addLine(to: t) }
                    }
                    ctx.stroke(patch, with: .color(.yellow), style: StrokeStyle(lineWidth: 1.6, dash: [3, 2]))
                }
            }
        }
        let interpolated = spatial.frames[frame].quality == 2
        let width = CGFloat(min(3.4, max(1.6, spatial.bl * p.gain / 23)))
        func tint(_ i: Int) -> Color { i < 10 ? .white : (i % 2 == 0 ? .mint : .orange) }
        for (i, j) in sideSkeletonEdges {
            let segment = line(xy[i], xy[j])
            ctx.stroke(segment, with: .color(.black.opacity(0.38)), lineWidth: width + 2)
            ctx.stroke(segment, with: .color(tint(j)), style: StrokeStyle(lineWidth: width, lineCap: .round, dash: interpolated ? [3, 3] : []))
        }
        for (i, point) in xy.enumerated() {
            let r = width * (i == 0 ? 1.9 : 1.45)
            let dot = Path(ellipseIn: CGRect(x: point.x - r, y: point.y - r, width: 2 * r, height: 2 * r))
            ctx.fill(dot, with: .color(i == 0 ? .yellow : tint(i)))
            ctx.stroke(dot, with: .color(.black.opacity(0.7)), lineWidth: 1)
        }
    }
}

// MARK: - Floor maps

/// Cached slices, layers and images of the floor map (rebuilt only when a setting changes).
@MainActor
final class SideMapCache {
    private var slices: [String: SideSpatial.Slice] = [:]
    private var layers: [String: (SideMapLayer, CGImage?)] = [:]
    private var bounds: [Double: [Double]] = [:]

    func slice(_ d: SideSpatial, filter: Int, cellSize: Double, windowOnly: Bool) -> SideSpatial.Slice {
        let key = "\(filter)|\(cellSize)|\(windowOnly)"
        if let s = slices[key] { return s }
        let s = SideSpatial.Slice(d.frames, filter: filter, cellSize: cellSize, frames: windowOnly ? d.window : nil)
        if slices.count > 24 { slices.removeAll() }
        slices[key] = s
        return s
    }

    func bounds(_ d: SideSpatial, cellSize: Double) -> [Double] {
        if let b = bounds[cellSize] { return b }
        let b = d.mapBounds(cellSize: cellSize)
        bounds[cellSize] = b
        return b
    }

    func layer(_ d: SideSpatial, slice: SideSpatial.Slice, metric: SideMapLayer.Metric, style: HeatmapStyle, key: String) -> (SideMapLayer, CGImage?) {
        if let l = layers[key] { return l }
        let layer = SideMapLayer.make(slice, metric: metric, style: style, fps: d.fps, bounds: bounds(d, cellSize: style.cellSize))
        let out = (layer, SideHeatImage.make(layer, style: style))
        if layers.count > 16 { layers.removeAll() }
        layers[key] = out
        return out
    }
}

enum SideHeatImage {
    /// RGBA pixels of a layer as an image (premultiplied sRGB).
    static func make(_ layer: SideMapLayer, style: HeatmapStyle, pixelsPerCell: Int = 8) -> CGImage? {
        let px = layer.pixels(style: style, pixelsPerCell: pixelsPerCell)
        guard px.width > 0, px.height > 0, let provider = CGDataProvider(data: Data(px.bytes) as CFData),
              let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        return CGImage(width: px.width, height: px.height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: px.width * 4,
                       space: space, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: layer.smoothed, intent: .defaultIntent)
    }
}

/// Floor coordinates (body lengths) → view points; y grows away from the camera (up).
struct SidePlanTransform: Equatable {
    let scale: Double, x: Double, y: Double

    /// `b`: x0, x1, y0, y1 in body lengths.
    init(bl b: [Double], size: CGSize) {
        let w = Double(size.width), h = Double(size.height)
        scale = max(0.0001, min((w - 40) / max(1e-6, b[1] - b[0]), (h - 30) / max(1e-6, b[3] - b[2])))
        x = (w - (b[1] + b[0]) * scale) / 2
        y = (h + (b[3] + b[2]) * scale) / 2
    }

    func point(_ bx: Double, _ by: Double) -> CGPoint { CGPoint(x: x + bx * scale, y: y - by * scale) }
    func rect(_ c: SideSpatial.Cell, size s: Double) -> CGRect {
        CGRect(x: x + Double(c.x) * s * scale, y: y - Double(c.y + 1) * s * scale, width: s * scale, height: s * scale)
    }
    func cell(_ pt: CGPoint, size s: Double) -> SideSpatial.Cell {
        SideSpatial.Cell(x: Int(((Double(pt.x) - x) / (s * scale)).rounded(.down)), y: Int(((y - Double(pt.y)) / (s * scale)).rounded(.down)))
    }
    func floor(_ pt: CGPoint) -> (Double, Double) { ((Double(pt.x) - x) / scale, (y - Double(pt.y)) / scale) }
}


/// Everything of the map that does not move with the playhead (redrawn only when `key` changes).
struct SideMapStatic: View, Equatable {
    let spatial: SideSpatial
    let slice: SideSpatial.Slice
    let metric: SideMapLayer.Metric
    let filter: Int
    let bridges: Bool
    let layer: (SideMapLayer, CGImage?)?
    let style: HeatmapStyle
    let transform: SidePlanTransform
    let key: String

    static func == (a: SideMapStatic, b: SideMapStatic) -> Bool { a.key == b.key && a.transform == b.transform }

    var body: some View {
        Canvas { ctx, size in
            let t = transform
            let (x0, y0) = t.floor(CGPoint(x: 0, y: size.height)), (x1, y1) = t.floor(CGPoint(x: size.width, y: 0))
            // Grid: 0.25 BL, every body length stronger.
            if (x1 - x0) < 120 && (y1 - y0) < 120 && (metric == .path || style.showGrid) {
                let step = metric == .path ? 0.25 : style.cellSize
                var minor = Path(), major = Path()
                var gx = (x0 / step).rounded(.down) * step
                while gx <= x1 {
                    let p = t.point(gx, 0)
                    if abs(gx - gx.rounded()) < 1e-6 {
                        major.move(to: CGPoint(x: p.x, y: 0)); major.addLine(to: CGPoint(x: p.x, y: size.height))
                    } else {
                        minor.move(to: CGPoint(x: p.x, y: 0)); minor.addLine(to: CGPoint(x: p.x, y: size.height))
                    }
                    gx += step
                }
                var gy = (y0 / step).rounded(.down) * step
                while gy <= y1 {
                    let p = t.point(0, gy)
                    if abs(gy - gy.rounded()) < 1e-6 {
                        major.move(to: CGPoint(x: 0, y: p.y)); major.addLine(to: CGPoint(x: size.width, y: p.y))
                    } else {
                        minor.move(to: CGPoint(x: 0, y: p.y)); minor.addLine(to: CGPoint(x: size.width, y: p.y))
                    }
                    gy += step
                }
                ctx.stroke(minor, with: .color(.white.opacity(0.06)), lineWidth: 0.6)
                ctx.stroke(major, with: .color(.white.opacity(0.18)), lineWidth: 0.7)
            }
            if metric == .path {
                drawPath(&ctx)
            } else if let pair = layer, let image = pair.1 {
                let l = pair.0
                let s = l.cellSize
                let origin = t.point(Double(l.x0) * s, Double(l.y0 + l.height) * s)
                let rect = CGRect(x: origin.x, y: origin.y, width: Double(l.width) * s * t.scale, height: Double(l.height) * s * t.scale)
                let img = Image(decorative: image, scale: 1).interpolation(l.smoothed ? .high : .none)
                ctx.draw(img, in: rect)
            }
            ctx.draw(Text("Y ↑   X →").font(.caption2.bold()).foregroundColor(.white), at: CGPoint(x: 12, y: 12), anchor: .topLeading)
            ctx.fill(Path(CGRect(x: 12, y: size.height - 11, width: t.scale, height: 2)), with: .color(.white))
            ctx.draw(Text("1 BL").font(.caption2).foregroundColor(.white), at: CGPoint(x: 12, y: size.height - 15), anchor: .bottomLeading)
        }
        .background(Color(red: 0.045, green: 0.11, blue: 0.17), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
    }

    private func drawPath(_ ctx: inout GraphicsContext) {
        let t = transform
        var lines = [Path](repeating: Path(), count: 8)
        var dots = [Path](repeating: Path(), count: 8)
        var last = -2
        for i in slice.indices {
            let f = spatial.frames[i]
            let p = t.point(f.x, f.y)
            if last == i - 1 {
                let q = spatial.frames[last]
                lines[f.label].move(to: t.point(q.x, q.y))
                lines[f.label].addLine(to: p)
            } else {
                dots[f.label].addEllipse(in: CGRect(x: p.x - 1, y: p.y - 1, width: 2, height: 2))
            }
            last = i
        }
        for j in 0..<8 {
            let c = Palette.event(SideLabel(rawValue: j)?.color ?? 0)
            ctx.fill(dots[j], with: .color(c))
            ctx.stroke(lines[j], with: .color(c.opacity(0.93)), style: StrokeStyle(lineWidth: 1.8, lineCap: .round))
        }
        if bridges {
            for gap in spatial.gaps where gap.matches(spatial.frames, filter: filter) {
                guard slice.indices.contains(gap.before) || slice.indices.contains(gap.after) else { continue }
                var line = Path()
                let a = spatial.frames[gap.before]
                line.move(to: t.point(a.x, a.y))
                for i in (gap.before + 1)...gap.after { let f = spatial.frames[i]; line.addLine(to: t.point(f.x, f.y)) }
                ctx.stroke(line, with: .color(.yellow), style: StrokeStyle(lineWidth: 2, dash: [2, 1.4]))
            }
        }
        for (index, color) in [(slice.indices.first, Color.green), (slice.indices.last, Color.red)] {
            guard let index else { continue }
            let f = spatial.frames[index]
            let p = t.point(f.x, f.y)
            let dot = Path(ellipseIn: CGRect(x: p.x - 4, y: p.y - 4, width: 8, height: 8))
            ctx.fill(dot, with: .color(color))
            ctx.stroke(dot, with: .color(.white), lineWidth: 1)
        }
    }
}

/// The current position (and the hovered cell) on top of the static map.
struct SideMapPlayhead: View {
    let spatial: SideSpatial
    @ObservedObject var clock: SideFrameClock
    let slice: SideSpatial.Slice
    let metric: SideMapLayer.Metric
    let filter: Int
    let bridges: Bool
    let hovered: SideSpatial.Cell?
    let cellSize: Double
    let transform: SidePlanTransform

    var body: some View {
        let frame = clock.frame
        Canvas { ctx, _ in
            guard spatial.frames.indices.contains(frame) else { return }
            let f = spatial.frames[frame]
            let cell = SideSpatial.cell(f, size: cellSize)
            let active = f.usable && (filter < 0 || f.label == filter) && (metric != .speed || (slice.cells[cell]?.speeds ?? 0) > 0)
                && (slice.cells[cell] != nil)
            let estimate = metric == .path && bridges && f.quality == 2 && spatial.gaps.contains {
                $0.before < frame && $0.after > frame && $0.matches(spatial.frames, filter: filter)
            }
            if active || estimate {
                let p = transform.point(f.x, f.y)
                let ring = Path(ellipseIn: CGRect(x: p.x - 6, y: p.y - 6, width: 12, height: 12))
                ctx.stroke(ring, with: .color(.black), lineWidth: 4)
                ctx.stroke(ring, with: .color(estimate ? .yellow : .white), lineWidth: 2.4)
            }
            if let h = hovered, slice.cells[h] != nil {
                ctx.stroke(Path(transform.rect(h, size: cellSize)), with: .color(.white.opacity(0.85)), lineWidth: 1)
            }
        }
        .allowsHitTesting(false)
    }
}

/// Colour bar with the range's ends (≥ when values lie above the top).
struct SideColorBar: View {
    let style: HeatmapStyle
    let layer: SideMapLayer

    var body: some View {
        let colors = HeatmapRenderer.bar(style: style, divergingMap: layer.diverging, samples: 24).map { Color(red: $0.r, green: $0.g, blue: $0.b) }
        let r = layer.range
        HStack(spacing: 6) {
            Text(HeatmapRenderer.label(r.lo))
            LinearGradient(colors: colors, startPoint: .leading, endPoint: .trailing)
                .frame(width: 110, height: 8)
                .clipShape(Capsule())
            Text((r.clipped ? "≥ " : "") + HeatmapRenderer.label(r.hi) + " " + layer.unit)
            if style.scale != .linear { Text("(" + style.scale.title + ")").foregroundStyle(.secondary) }
        }
        .monospacedDigit()
        .accessibilityElement(children: .combine)
    }
}

/// Map style: palette, cells or smoothed, scale, colour range, unit, cell size.
struct SideHeatmapStyleEditor: View {
    @Binding var style: HeatmapStyle
    let metric: SideMapLayer.Metric

    var body: some View {
        Form {
            Section(L("Colours", "颜色")) {
                Picker(L("Palette", "配色"), selection: $style.palette) {
                    ForEach(HeatmapStyle.Palette.allCases) { p in Text(p.title).tag(p) }
                }
                SidePaletteSwatch(style: style).frame(height: 10)
                Toggle(L("Reverse", "反转"), isOn: $style.reversed)
                Picker(L("Scale", "色标"), selection: $style.scale) {
                    ForEach(HeatmapStyle.Scale.allCases) { Text($0.title).tag($0) }
                }
            }
            Section(L("Colour range", "颜色范围")) {
                Picker(L("Range", "范围"), selection: $style.range) {
                    ForEach(HeatmapStyle.RangeMode.allCases) { Text($0.title).tag($0) }
                }
                if style.range == .manual {
                    if metric == .speed {
                        rangeFields(min: $style.speedRange.min, max: $style.speedRange.max, unit: "BL/s")
                    } else {
                        rangeFields(min: $style.dwellRange.min, max: $style.dwellRange.max, unit: style.dwellUnit.unit)
                    }
                    Text(L("The same fixed range on every video makes maps comparable.", "所有视频使用同一固定范围，热图之间才可比较。"))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Section(L("Cells", "网格")) {
                Picker(L("Drawing", "绘制"), selection: $style.render) {
                    ForEach(HeatmapStyle.Render.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                if style.render == .smooth {
                    LabeledContent(L("Smoothing", "平滑")) {
                        Slider(value: $style.smoothing, in: 0.5...2.5, step: 0.25) { Text("") }
                            .frame(width: 140)
                        Text(String(format: L("σ %.2f cells", "σ %.2f 格"), style.smoothing)).monospacedDigit().frame(width: 80, alignment: .trailing)
                    }
                }
                Picker(L("Cell size", "格子大小"), selection: $style.cellSize) {
                    ForEach(HeatmapStyle.cellSizes, id: \.self) { Text(String(format: "%.2g BL", $0)).tag($0) }
                }
                if metric == .dwell {
                    Picker(L("Dwell as", "停留表示为"), selection: $style.dwellUnit) {
                        ForEach(HeatmapStyle.DwellUnit.allCases) { Text($0.title).tag($0) }
                    }
                }
                Toggle(L("Grid lines", "网格线"), isOn: $style.showGrid)
                Toggle(L("Gaps between cells", "格子间留缝"), isOn: $style.tileGaps).disabled(style.render == .smooth)
            }
            HStack {
                Button(L("Reset Style", "恢复默认样式")) { style = HeatmapStyle() }
                Spacer()
            }
            Text(L("Display only: the numbers and the exports do not change. Exported spatial_cells.csv always uses 0.25-BL cells.",
                   "仅影响显示：数值和导出不变。导出的 spatial_cells.csv 始终使用 0.25 BL 格子。"))
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .formStyle(.grouped)
    }

    private func rangeFields(min lo: Binding<Double>, max hi: Binding<Double>, unit: String) -> some View {
        HStack(spacing: 6) {
            TextField(L("From", "从"), value: lo, format: .number.precision(.fractionLength(0...3)))
                .frame(width: 70)
            Text("–")
            TextField(L("To", "到"), value: hi, format: .number.precision(.fractionLength(0...3)))
                .frame(width: 70)
            Text(unit).foregroundStyle(.secondary)
        }
        .textFieldStyle(.roundedBorder)
    }
}

struct SidePaletteSwatch: View {
    let style: HeatmapStyle
    var body: some View {
        let c = HeatmapRenderer.bar(style: style, divergingMap: false, samples: 24).map { Color(red: $0.r, green: $0.g, blue: $0.b) }
        LinearGradient(colors: c, startPoint: .leading, endPoint: .trailing).clipShape(Capsule())
    }
}


struct SideSignalReadout: View {
    let spatial: SideSpatial
    @ObservedObject var clock: SideFrameClock
    let mode: Int

    var body: some View {
        let f = min(max(0, clock.frame), spatial.frames.count - 1)
        HStack(spacing: 10) {
            Text(L("L ", "左 ") + paw(1, f)).foregroundStyle(Color(red: 0.03, green: 0.55, blue: 0.46))
            Text(L("R ", "右 ") + paw(4, f)).foregroundStyle(Color(red: 0.87, green: 0.5, blue: 0.2))
            if let l = SideLabel(rawValue: spatial.frames[f].label) {
                Text(l.label.text).foregroundStyle(Palette.event(l.color))
            }
        }
        .font(.caption.monospacedDigit())
    }

    private func paw(_ j: Int, _ f: Int) -> String {
        let s = spatial.signals[j]
        let kind = Int(s.kind[f])
        guard mode >= kind, let v = s.values[f], v.isFinite else { return "—" }
        return String(format: "%.2f", v) + (kind > 0 ? "* BL" : " BL")
    }
}

struct SideSignalPlot: View {
    let spatial: SideSpatial
    @ObservedObject var clock: SideFrameClock
    let mode: Int
    let focus: Bool
    let seek: (Int) -> Void

    /// The whole video, or 6 s of it around the frame (by time: frames may be unevenly spaced).
    private func interval(_ frame: Int) -> Range<Int> {
        let n = spatial.frames.count
        if !focus || n < 3 { return 0..<n }
        let t0 = spatial.time(of: 0), t1 = spatial.time(of: n - 1)
        let start = max(t0, min(spatial.time(of: frame) - 3, max(t0, t1 - 6)))
        let a = min(n - 2, spatial.frame(at: start))
        let b = min(n, max(a + 2, spatial.frame(at: start + 6) + 1))
        return a..<b
    }

    var body: some View {
        let frame = min(max(0, clock.frame), spatial.frames.count - 1)
        let range = interval(frame)
        let begin = spatial.time(of: range.lowerBound)
        let span = max(1e-9, spatial.time(of: range.upperBound - 1) - begin)
        GeometryReader { geo in
            let width = max(1, geo.size.width - 128)
            ZStack(alignment: .topLeading) {
                SideSignalLines(spatial: spatial, mode: mode, range: range, width: geo.size.width).equatable()
                Rectangle().fill(Color.white.opacity(0.9))
                    .frame(width: 1.5, height: 268)
                    .offset(x: 112 + width * CGFloat((spatial.time(of: frame) - begin) / span), y: 10)
                    .allowsHitTesting(false)
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onEnded { v in
                let f = min(1, max(0, Double((v.location.x - 112) / width)))
                seek(spatial.frame(at: begin + f * span))
            })
        }
    }
}

/// The curves (static: redrawn when the range, the mode or the width changes). Long ranges are
/// thinned to about two samples per pixel.
struct SideSignalLines: View, Equatable {
    let spatial: SideSpatial
    let mode: Int
    let range: Range<Int>
    let width: CGFloat

    static func == (a: SideSignalLines, b: SideSignalLines) -> Bool { a.mode == b.mode && a.range == b.range && a.width == b.width }

    var body: some View {
        Canvas { ctx, size in
            let w = max(1, Double(size.width) - 128)
            // x by time (frames may be unevenly spaced).
            let begin = spatial.time(of: range.lowerBound)
            let span = max(1e-9, spatial.time(of: range.upperBound - 1) - begin)
            func xAt(_ i: Int) -> Double { 112 + w * (spatial.time(of: i) - begin) / span }
            let dx = w / Double(max(1, range.count - 1))
            let step = max(1, range.count / max(1, Int(w * 2)))
            let names = [L("Neck  BL", "颈高  BL"), L("Forepaws  BL", "前爪  BL"), L("Speed  BL/s", "速度  BL/s"), L("Head–spine  °", "头脊角  °")]
            let colors: [Color] = [.cyan, Color(red: 0.2, green: 0.8, blue: 0.62), .blue, .pink, .orange]
            func caption(_ s: String) -> Text { Text(s).font(.system(size: 10, weight: .medium)).foregroundColor(.white.opacity(0.85)) }
            for tick in 0...5 {
                let x = 112 + w * Double(tick) / 5
                ctx.fill(Path(CGRect(x: x, y: 10, width: 0.7, height: 267)), with: .color(.white.opacity(0.18)))
                ctx.draw(caption(String(format: "%.1f", begin + span * Double(tick) / 5)), at: CGPoint(x: x, y: 288))
            }
            ctx.draw(caption(L("Time  s", "时间  s")), at: CGPoint(x: 12, y: 288), anchor: .leading)
            ctx.draw(caption(L("Behavior", "行为")), at: CGPoint(x: 12, y: 16), anchor: .leading)
            // Behavior strip and interpolated frames, as runs.
            var i = range.lowerBound
            while i < range.upperBound {
                let f = spatial.frames[i]
                var j = i + 1
                while j < range.upperBound && spatial.frames[j].label == f.label && (spatial.frames[j].quality == 2) == (f.quality == 2) { j += 1 }
                let x = xAt(i), xe = j < range.upperBound ? xAt(j) : xAt(j - 1) + max(0.5, dx)
                let color = f.quality == 2 ? Color.yellow : Palette.event(SideLabel(rawValue: f.label)?.color ?? 0)
                ctx.fill(Path(CGRect(x: x, y: 10, width: max(0.5, min(xe, 112 + w) - x), height: 12)), with: .color(color))
                if f.quality == 2 {
                    ctx.fill(Path(CGRect(x: x, y: 24, width: max(1, xe - x), height: 250)), with: .color(.yellow.opacity(0.38)))
                }
                i = j
            }
            for j in spatial.signals.indices {
                let row = j == 4 ? 1 : j
                let y = 32 + 64 * Double(row)
                let hi = spatial.scales[row]
                let lo = row == 1 ? -0.2 : 0.0
                if j < 4 {
                    ctx.draw(caption(names[row]), at: CGPoint(x: 12, y: y + 23), anchor: .leading)
                    ctx.draw(caption(String(format: "%.1f", hi)), at: CGPoint(x: 106, y: y), anchor: .trailing)
                    ctx.draw(caption(String(format: "%.1f", lo)), at: CGPoint(x: 106, y: y + 48), anchor: .trailing)
                    ctx.fill(Path(CGRect(x: 112, y: y + 48, width: w, height: 0.7)), with: .color(.white.opacity(0.22)))
                }
                let trace = spatial.signals[j]
                var path = Path(), estimate = Path()
                var prior: CGPoint?, priorIndex = range.lowerBound
                var wasEstimate = false
                var k = range.lowerBound
                while k < range.upperBound {
                    defer { k += step }
                    guard let value = trace.values[k], value.isFinite, Int(trace.kind[k]) <= mode else {
                        prior = nil; wasEstimate = false; continue
                    }
                    let u = max(0, min(1, (value - lo) / (hi - lo)))
                    let pt = CGPoint(x: xAt(k), y: y + 48 * (1 - u))
                    if let prev = prior {
                        if trace.kind[k] != 0 || trace.kind[priorIndex] != 0 {
                            if !wasEstimate { estimate.move(to: prev) }
                            wasEstimate = true
                            estimate.addLine(to: pt)
                        } else {
                            wasEstimate = false
                            path.move(to: prev)
                            path.addLine(to: pt)
                        }
                    }
                    prior = pt
                    priorIndex = k
                }
                ctx.stroke(path, with: .color(colors[j]), lineWidth: 1.35)
                ctx.stroke(estimate, with: .color(colors[j]), style: StrokeStyle(lineWidth: 1.65, dash: [2.5, 1.6]))
            }
        }
        .background(Color(red: 0.045, green: 0.11, blue: 0.17), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
    }
}

#endif
