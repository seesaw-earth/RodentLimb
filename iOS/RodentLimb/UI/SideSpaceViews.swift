// SideSpaceViews.swift — "3D & Space" of an open-field side-view session on iPhone / iPad (1.5):
// the reconstructed 3D skeleton (drag to rotate, pinch to zoom, double-tap to reset), the floor
// maps (path by behavior, dwell time, mean speed; tap a cell or the path to go there) with the
// heatmap styles, and the frame signals — one at a time, under the video, on the player's clock.
// One video only (group views are on the Mac). Drawing shared with the Mac: Views/SideSpaceShared.swift.

import SwiftUI
import Combine

enum SideSpacePane: String, CaseIterable, Identifiable {
    case skeleton, map, signals
    var id: String { rawValue }
    var title: String {
        switch self {
        case .skeleton: return L("3D", "三维")
        case .map: return L("Floor map", "空间分布")
        case .signals: return L("Signals", "运动曲线")
        }
    }
}

struct SideSpaceSection: View {
    let session: Session
    let result: AnalysisResult
    let track: PoseTrack
    let controller: PlayerController
    @ObservedObject var model: SideSpatialModel

    // Held without observing (the section must not redraw at the player's rate).
    @State private var clock = SideFrameClock()
    @State private var pane = SideSpacePane.skeleton
    @State private var orbit = SideOrbitSettings()
    @State private var bridges = true
    @AppStorage(HeatmapStyle.storageKey) private var styleText = ""

    private var style: Binding<HeatmapStyle> { Binding(get: { HeatmapStyle(stored: styleText) }, set: { styleText = $0.stored }) }

    var body: some View {
        Card(padding: 14) {
            HStack {
                Text(L("3D & Space", "三维与空间")).font(.headline)
                Spacer()
            }
            Picker(L("View", "视图"), selection: $pane) {
                ForEach(SideSpacePane.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            if let d = model.spatial {
                switch pane {
                case .skeleton: SideOrbitTouchPane(spatial: d, clock: clock, settings: $orbit, bridges: bridges)
                case .map: SideMapTouchPane(spatial: d, clock: clock, style: style, bridges: $bridges) { controller.seek(d.time(of: $0)) }
                case .signals: SideSignalsTouchPane(spatial: d, clock: clock) { controller.seek(d.time(of: $0)) }
                }
            } else if let f = model.failure {
                Text(f).font(.footnote).foregroundStyle(Palette.warning).fixedSize(horizontal: false, vertical: true)
            } else {
                ProgressView(L("Building the 3D frames…", "正在生成三维帧…")).frame(maxWidth: .infinity, minHeight: 160)
            }
        }
        .onReceive(controller.$time.throttle(for: .milliseconds(33), scheduler: RunLoop.main, latest: true)) { t in
            if let d = model.spatial { clock.set(d.frame(at: t)) }
        }
        .task(id: result.analyzedAt) {
            model.load(session: session, track: track, analyzedAt: result.analyzedAt)
        }
        .onChange(of: model.spatial == nil) { _, _ in
            if let d = model.spatial { clock.set(d.frame(at: controller.time)) }
        }
    }
}

// MARK: - 3D

private struct SideOrbitTouchPane: View {
    let spatial: SideSpatial
    let clock: SideFrameClock
    @Binding var settings: SideOrbitSettings
    let bridges: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Picker(L("Viewpoint", "视角"), selection: $settings.mode) {
                ForEach(SideOrbitMode.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            SideOrbitTouchCanvas(spatial: spatial, clock: clock, settings: $settings, bridges: bridges)
                .frame(height: 300)
            HStack(spacing: 14) {
                Toggle(L("Follow", "跟随"), isOn: $settings.follow).fixedSize()
                Spacer()
                Menu {
                    Toggle(L("Floor shadow", "地面投影"), isOn: $settings.shadow)
                    Toggle(L("Nose trail · 1.5 s", "鼻尖轨迹 · 1.5 秒"), isOn: $settings.trail)
                    Button(L("Reset view", "重置视角")) { settings = SideOrbitSettings() }
                } label: {
                    Text(L("Options", "选项"))
                }
            }
            .font(.subheadline)
            Text(L("Drag to rotate, pinch to zoom, double-tap to reset. Positions are estimated from one camera.",
                   "拖动旋转，双指缩放，双击重置。位置由单机位估计。"))
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}

private struct SideOrbitTouchCanvas: View {
    let spatial: SideSpatial
    @ObservedObject var clock: SideFrameClock
    @Binding var settings: SideOrbitSettings
    @State private var dragStart: (Double, Double)?
    @State private var zoomStart: Double?
    let bridges: Bool

    var body: some View {
        let frame = min(max(0, clock.frame), spatial.frames.count - 1)
        Canvas { ctx, size in
            guard spatial.xyz.indices.contains(frame), spatial.xyz[frame].count == 42 else { return }
            let q = spatial.xyz[frame]
            let p = SideFloorProjection(spatial: spatial, frame: q, settings: settings, size: size)
            SideWorldDrawing(p: p, spatial: spatial).draw(&ctx, frame: frame, q: q, settings: settings, bridges: bridges)
        }
        .background(LinearGradient(colors: [Color(red: 0.045, green: 0.095, blue: 0.16), Color(red: 0.075, green: 0.17, blue: 0.235)],
                                   startPoint: .top, endPoint: .bottom))
        .overlay(alignment: .topLeading) {
            HStack(spacing: 8) {
                Text(String(format: "%.1f×", settings.zoom))
                Spacer()
                Text(L("L paw", "左爪")).foregroundStyle(Color.mint)
                Text(L("R paw", "右爪")).foregroundStyle(Color.orange)
            }
            .font(.caption.bold())
            .foregroundStyle(.white)
            .padding(10)
            .allowsHitTesting(false)
        }
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 4)
            .onChanged { v in
                let start = dragStart ?? settings.angles(camera: spatial.cameraPitch)
                if dragStart == nil { dragStart = start }
                var s = settings
                s.mode = .free
                s.yaw = (start.0 + Double(v.translation.width) * 0.5).truncatingRemainder(dividingBy: 360)
                s.pitch = max(0, min(90, start.1 + Double(v.translation.height) * 0.45))
                settings = s
            }
            .onEnded { _ in dragStart = nil })
        .simultaneousGesture(MagnifyGesture()
            .onChanged { v in
                let z = zoomStart ?? settings.zoom
                if zoomStart == nil { zoomStart = z }
                settings.zoom = min(6, max(0.4, z * Double(v.magnification)))
            }
            .onEnded { _ in zoomStart = nil })
        .onTapGesture(count: 2) { settings = SideOrbitSettings() }
        .accessibilityLabel(L("3D skeleton of the current frame", "当前帧的三维骨架"))
    }
}

// MARK: - Floor map

private struct SideMapTouchPane: View {
    let spatial: SideSpatial
    let clock: SideFrameClock
    @Binding var style: HeatmapStyle
    @Binding var bridges: Bool
    let seek: (Int) -> Void

    @State private var metric = SideMapLayer.Metric.path
    @State private var filter = -1
    @State private var windowOnly = false
    @State private var selected: SideSpatial.Cell?
    @State private var showStyle = false
    @State private var cache = SideMapCache()

    private var cellSize: Double { metric == .path ? 0.25 : style.cellSize }

    var body: some View {
        let d = spatial
        let slice = cache.slice(d, filter: filter, cellSize: cellSize, windowOnly: windowOnly)
        let key = "\(metric.rawValue)|\(filter)|\(windowOnly)|\(style.stored)"
        let layer: (SideMapLayer, CGImage?)? = metric == .path ? nil : cache.layer(d, slice: slice, metric: metric, style: style, key: key)
        let extent = metric == .path ? cache.bounds(d, cellSize: 0.25).map { $0 * 0.25 } : cache.bounds(d, cellSize: style.cellSize).map { $0 * style.cellSize }
        VStack(alignment: .leading, spacing: 8) {
            Picker(L("Map", "图"), selection: $metric) {
                ForEach(SideMapLayer.Metric.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            HStack(spacing: 10) {
                Picker(L("Behavior", "行为"), selection: $filter) {
                    Text(L("All behaviors", "全部行为")).tag(-1)
                    ForEach(behaviors, id: \.self) { i in Text(SideLabel(rawValue: i)?.label.text ?? "").tag(i) }
                }
                .pickerStyle(.menu)
                Spacer()
                if metric != .path {
                    Button(L("Style", "样式")) { showStyle = true }
                }
            }
            .font(.subheadline)
            if slice.indices.isEmpty {
                Text(L("No valid position for this selection.", "当前选择没有有效位置。"))
                    .font(.footnote).foregroundStyle(.secondary).frame(maxWidth: .infinity, minHeight: 200)
            } else {
                GeometryReader { geo in
                    let t = SidePlanTransform(bl: extent, size: geo.size)
                    ZStack {
                        SideMapStatic(spatial: d, slice: slice, metric: metric, filter: filter, bridges: bridges, layer: layer,
                                      style: style, transform: t, key: key + "|\(bridges)|\(geo.size.width)x\(geo.size.height)")
                            .equatable()
                        SideMapPlayhead(spatial: d, clock: clock, slice: slice, metric: metric, filter: filter, bridges: bridges,
                                        hovered: selected, cellSize: cellSize, transform: t)
                    }
                    .contentShape(Rectangle())
                    .onTapGesture(coordinateSpace: .local) { pt in tap(pt, t, slice) }
                }
                .frame(height: 260)
                HStack(spacing: 8) {
                    if let l = layer?.0 { SideColorBar(style: style, layer: l) }
                    Spacer(minLength: 4)
                    Text(readout(slice)).monospacedDigit().foregroundStyle(.secondary)
                }
                .font(.caption)
            }
            Toggle(L("Analysis window only", "仅分析窗口"), isOn: $windowOnly).font(.subheadline)
            if metric == .path {
                Toggle(L("Bridge short gaps", "连接短缺口"), isOn: $bridges).font(.subheadline)
            }
            Text(L("Neck–tail-base midpoint seen from above: X right, Y away from the camera (estimated). Tap the path or a cell to go there. Unscored and interpolated frames are left out; the extent is the observed range, not the arena.",
                   "从上方看颈部与尾根中点：X 向右，Y 远离相机（估计）。点击轨迹或格子跳到该处。排除未评分和整帧插值；范围为观测范围，不代表场地边界。"))
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .sheet(isPresented: $showStyle) {
            NavigationStack {
                SideHeatmapStyleEditor(style: $style, metric: metric)
                    .navigationTitle(L("Map style", "热图样式"))
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar { ToolbarItem(placement: .confirmationAction) { Button(L("Done", "完成")) { showStyle = false } } }
            }
            .presentationDetents([.medium, .large])
        }
    }

    private var behaviors: [Int] { (0..<8).filter { l in spatial.frames.contains { $0.label == l } } }

    private func readout(_ slice: SideSpatial.Slice) -> String {
        if let c = selected, let v = slice.cells[c] {
            var s = String(format: L("%.2f s · %d frames", "%.2f 秒 · %d 帧"), v.seconds, v.count)
            if let m = v.mean { s += String(format: " · %.2f BL/s", m) }
            return s
        }
        return String(format: L("%.1f s mapped", "定位 %.1f 秒"), slice.seconds)
    }

    private func tap(_ pt: CGPoint, _ t: SidePlanTransform, _ slice: SideSpatial.Slice) {
        if metric == .path {
            var best: CGFloat = 24, target: Int?
            for i in slice.indices {
                let f = spatial.frames[i]
                let p = t.point(f.x, f.y)
                let dist = hypot(p.x - pt.x, p.y - pt.y)
                if dist < best { best = dist; target = i }
            }
            if let target { seek(target) }
        } else {
            let c = t.cell(pt, size: cellSize)
            selected = slice.cells[c] == nil ? nil : c
            if let v = slice.cells[c], metric == .dwell || v.speeds > 0 { seek(v.first) }
        }
    }
}

// MARK: - Signals

private struct SideSignalsTouchPane: View {
    let spatial: SideSpatial
    let clock: SideFrameClock
    let seek: (Int) -> Void
    @State private var mode = 1
    @State private var focus = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Picker(L("Show", "显示"), selection: $mode) {
                    Text(L("Tracking only", "仅检测支持")).tag(0)
                    Text(L("Short gaps", "短缺口补全")).tag(1)
                    Text(L("All estimates", "全部重建值")).tag(2)
                }
                .pickerStyle(.menu)
                Spacer()
                Button(L("Next gap", "下一个缺口")) {
                    let next = spatial.gapStarts.first { $0 > clock.frame } ?? spatial.gapStarts.first
                    if let next { focus = true; seek(next) }
                }
                .disabled(spatial.gapStarts.isEmpty)
            }
            .font(.subheadline)
            SideSignalReadout(spatial: spatial, clock: clock, mode: mode)
            SideSignalPlot(spatial: spatial, clock: clock, mode: mode, focus: focus, seek: seek)
                .frame(height: 300)
            Toggle(L("6-second detail around the playhead", "播放位置附近 6 秒细节"), isOn: $focus).font(.subheadline)
            Text(L("Tap to go there. Dashes and * mark estimates without tracking support; amber bars are interpolated frames. Heights are relative to the median hind-paw height (BL).",
                   "点击跳转。虚线和 * 表示缺少检测支持的重建值；琥珀色竖条为整帧插值。高度以后爪高度中位数为基准（BL）。"))
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
}
