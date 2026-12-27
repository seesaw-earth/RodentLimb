// SideSpaceViews.swift — the "3D & Space" tab of an open-field side-view analysis (1.5).
//
// Arrangement (the same at every window size, with or without the inspector — only the sizes change):
//   ┌ stage (fixed) ───────────────────────────────────────────────────────┐
//   │ Video ……………………………………… Keypoints │ 3D skeleton ………… view controls │
//   │ ┌──────── video ────────┐       │ ┌───────── 3D ──────────┐        │
//   │ └───────────────────────┘       │ └───────────────────────┘        │
//   │ 0:12.34 │▓▓▒▒▓▓ behaviors, analysis window ▓▒▓▓│ 5:00             │
//   │ chip · frame        ⇤  −1 s  ◀︎|  ▶︎  |▶︎  +1 s  ⇥            1×   │
//   └──────────────────────────────────────────────────────────────────────┘
//   ┌ curves (scrolls) ── same time axis as the timeline above ───────────┐
//   ┌ floor maps ─────────────── map │ settings, legend, readout ─────────┐
// The video and the 3D view are always side by side, equal in size and of the video's shape: a Mac
// screen is wide, and stacked they would both be small (or one would scroll out of view). The
// stage takes at most 60 % of the height so the curves stay in view under it; the timeline and the
// curves share their left and right columns, so their playheads line up.
//
// Smoothness: the per-frame data are built once off the main thread (the 3D lift is reused from the
// analysis). The tab never redraws at the player's rate: a frame clock (≈ 30 Hz, only when the
// frame changes) drives the 3D canvas and the small playhead layers; maps and curves are static
// layers that redraw only when their settings change, and heatmaps are drawn from one cached image.

import SwiftUI
import AppKit

// MARK: - Choices kept from video to video

/// The last choices of the tab (view angle, curves, maps), carried to the next video opened in this
/// run of the app: switching to the next animal keeps the same view.
enum SideSpaceMemory {
    static var orbit = SideOrbitSettings()
    static var bridges = true
    static var metric = SideMapLayer.Metric.path
    static var filter = -1
    static var windowOnly = false
    static var curveMode = 1
    static var curveFocus = false
}

// MARK: - Layout

/// Sizes of the tab, from the space it is given (see the drawing at the top of the file).
struct SideStageGeometry {
    static let margin: CGFloat = 16
    static let padding: CGFloat = 12
    static let gap: CGFloat = 12
    static let header: CGFloat = 24
    /// Left column of the timeline and of the curves (current time; curve names).
    static let gutter: CGFloat = 104
    /// Right column of the timeline and of the curves (duration; values at the playhead).
    static let trailing: CGFloat = 64
    static let timeline: CGFloat = 16
    static let buttons: CGFloat = 26
    /// Height of the stage besides the panes: margins, card padding, headers, timeline, buttons.
    static let chrome: CGFloat = 12 + padding + header + 8 + 12 + timeline + 8 + buttons + padding + 12

    /// Size of each pane (video, 3D).
    let pane: CGSize
    /// Width of the stage card and of the cards under it.
    let width: CGFloat
    let stageHeight: CGFloat
    let lowerHeight: CGFloat

    init(size: CGSize, aspect: CGFloat) {
        let a = aspect.isFinite ? max(0.6, min(2.6, aspect)) : 16.0 / 9
        let available = max(300, size.width - 2 * Self.margin)
        let byWidth = max(60, (available - 2 * Self.padding - Self.gap) / 2)
        let byHeight = max(110, size.height * 0.6 - Self.chrome)
        let h = min(byWidth / a, byHeight).rounded(.down)
        let w = (h * a).rounded(.down)
        pane = CGSize(width: w, height: h)
        width = max(2 * w + Self.gap + 2 * Self.padding, min(available, 720))
        stageHeight = h + Self.chrome
        lowerHeight = max(0, size.height - stageHeight)
    }

    /// The curves fill what is left under the stage (200–320 points; the maps follow by scrolling).
    var curvesHeight: CGFloat { min(320, max(200, lowerHeight - 118)) }
    var mapHeight: CGFloat { min(340, max(240, (width - 300) * 0.45)) }
}

// MARK: - Tab

struct SideSpaceTab: View {
    let session: Session
    let result: AnalysisResult
    let track: PoseTrack?
    let controller: PlayerController?
    let poseUnreadable: Bool
    @ObservedObject var model: SideSpatialModel

    // Held without observing (the tab must not redraw on every frame); its readers observe it.
    @State private var clock = SideFrameClock()
    @State private var orbit = SideSpaceMemory.orbit
    @State private var bridges = SideSpaceMemory.bridges
    @AppStorage(HeatmapStyle.storageKey) private var styleText = ""
    @AppStorage(SettingsKey.showSkeleton) private var showSkeleton = true

    private var style: Binding<HeatmapStyle> {
        Binding(get: { HeatmapStyle(stored: styleText) }, set: { styleText = $0.stored })
    }

    var body: some View {
        if let c = controller, let t = track {
            let deco = ReviewOverlay.decorations(session: session, result: result)
            let aspect = CGFloat(max(1, t.width)) / CGFloat(max(1, t.height))
            GeometryReader { geo in
                let g = SideStageGeometry(size: geo.size, aspect: aspect)
                VStack(spacing: 0) {
                    stage(c, t, deco, g)
                    ScrollView {
                        lower(c, t, g)
                            .frame(width: g.width)
                            .padding(.bottom, 16)
                            .frame(maxWidth: .infinity)
                    }
                    .scrollBounceBehavior(.basedOnSize)
                }
                .frame(width: geo.size.width, height: geo.size.height, alignment: .top)
            }
            .background(Palette.canvas)
            .onReceive(c.$time.throttle(for: .milliseconds(33), scheduler: RunLoop.main, latest: true)) { time in
                if let d = model.spatial { clock.set(d.frame(at: time)) }
            }
            .task(id: result.analyzedAt) {
                model.load(session: session, track: t, analyzedAt: result.analyzedAt)
            }
            .onChange(of: model.spatial == nil) { _, _ in
                if let d = model.spatial { clock.set(d.frame(at: c.time)) }
            }
            .onChange(of: orbit) { _, v in SideSpaceMemory.orbit = v }
            .onChange(of: bridges) { _, v in SideSpaceMemory.bridges = v }
        } else if poseUnreadable {
            EmptyState(title: L("Pose data could not be read", "无法读取姿态数据"),
                       message: L("The tracking file of this video is damaged or missing. Run tracking again from the video's page.",
                                  "该视频的识别文件已损坏或丢失。请在视频页面重新运行识别。"),
                       symbol: "exclamationmark.triangle")
        } else {
            ProgressView(L("Loading video and pose…", "正在加载视频和姿态…"))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    // MARK: Stage

    private func stage(_ c: PlayerController, _ t: PoseTrack, _ deco: PlayerDecorations, _ g: SideStageGeometry) -> some View {
        VStack(spacing: 12) {
            HStack(alignment: .top, spacing: SideStageGeometry.gap) {
                VStack(alignment: .leading, spacing: 8) {
                    SidePaneHeader(title: L("Video", "视频"), detail: "\(t.width) × \(t.height) · " + Fmt.fps(t.fps)) {
                        Toggle(L("Keypoints", "关键点"), isOn: $showSkeleton)
                            .toggleStyle(.checkbox)
                            .fixedSize()
                            .help(L("Show the tracked keypoints on the video", "在视频上显示识别的关键点"))
                    }
                    .frame(width: g.pane.width, height: SideStageGeometry.header)
                    ReviewPlayer(controller: c, track: t, threshold: session.params.common.keypointThreshold,
                                 decorations: deco, showsControls: false)
                        .frame(width: g.pane.width, height: g.pane.height)
                }
                VStack(alignment: .leading, spacing: 8) {
                    SidePaneHeader(title: L("3D skeleton", "三维骨架"), detail: nil) {
                        SideOrbitControls(settings: $orbit)
                            .disabled(model.spatial == nil)
                    }
                    .frame(width: g.pane.width, height: SideStageGeometry.header)
                    orbitPane
                        .frame(width: g.pane.width, height: g.pane.height)
                }
            }
            .frame(maxWidth: .infinity)
            SideTransport(controller: c, track: t, decorations: deco, window: windowTimes,
                          stamp: result.analyzedAt.timeIntervalSince1970)
        }
        .padding(SideStageGeometry.padding)
        .frame(width: g.width)
        .background(Palette.card, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Palette.hairline.opacity(0.6), lineWidth: 0.5) }
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity)
    }

    /// The analysis window on the track's clock (shaded on the timeline).
    private var windowTimes: ClosedRange<Double>? {
        guard let d = model.spatial, !d.window.isEmpty, d.window.count < d.frames.count else { return nil }
        let a = d.time(of: d.window.lowerBound), b = d.time(of: d.window.upperBound - 1)
        return a < b ? a...b : nil
    }

    @ViewBuilder
    private var orbitPane: some View {
        if let d = model.spatial {
            SideOrbitCanvas(spatial: d, clock: clock, settings: $orbit, bridges: bridges)
        } else {
            SideDarkPlaceholder(failure: model.failure)
        }
    }

    // MARK: Curves and maps

    @ViewBuilder
    private func lower(_ c: PlayerController, _ t: PoseTrack, _ g: SideStageGeometry) -> some View {
        if let d = model.spatial {
            VStack(spacing: 12) {
                SideCurvesCard(spatial: d, clock: clock, duration: t.duration, plotHeight: g.curvesHeight) { c.seek($0) }
                SideFloorMapCard(spatial: d, clock: clock, style: style, bridges: $bridges, mapHeight: g.mapHeight) { c.seek(d.time(of: $0)) }
            }
        } else if let f = model.failure {
            Card(padding: SideStageGeometry.padding) {
                Text(f).font(.callout).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
        } else {
            Card(padding: SideStageGeometry.padding) {
                ProgressView(L("Building the 3D frames…", "正在生成三维帧…"))
                    .frame(maxWidth: .infinity, minHeight: 120)
            }
        }
    }
}

// MARK: - Pieces of the stage

/// Title row above a pane: the title on one line, an optional detail that gives way first, the
/// controls on the right. Nothing in it wraps.
private struct SidePaneHeader<Trailing: View>: View {
    let title: String
    let detail: String?
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(alignment: .center, spacing: 8) {
            Text(title).font(.headline).lineLimit(1).fixedSize()
            Text(detail ?? "")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
            trailing.layoutPriority(1)
        }
        .controlSize(.small)
    }
}

/// View angle, following and the view menu of the 3D pane — as much as fits on the title row (the
/// rest moves into the menu), never wrapped.
private struct SideOrbitControls: View {
    @Binding var settings: SideOrbitSettings

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                modePicker.pickerStyle(.segmented).fixedSize()
                follow
                viewMenu(full: false)
            }
            HStack(spacing: 8) {
                modePicker.pickerStyle(.menu).fixedSize()
                follow
                viewMenu(full: false)
            }
            HStack(spacing: 8) {
                modePicker.pickerStyle(.menu).fixedSize()
                viewMenu(full: true)
            }
            viewMenu(full: true)
        }
    }

    private var modePicker: some View {
        Picker(L("Angle", "视角"), selection: $settings.mode) {
            ForEach(SideOrbitMode.allCases) { Text($0.title).tag($0) }
        }
        .labelsHidden()
        .help(L("View angle (drag the 3D view to turn it freely)", "视角（拖动三维视图可自由旋转）"))
    }

    private var follow: some View {
        Toggle(L("Follow", "跟随"), isOn: $settings.follow)
            .toggleStyle(.checkbox)
            .fixedSize()
            .help(L("Keep the mouse in the middle of the view", "让小鼠保持在视图中央"))
    }

    private func viewMenu(full: Bool) -> some View {
        Menu {
            if full {
                Picker(L("Angle", "视角"), selection: $settings.mode) {
                    ForEach(SideOrbitMode.allCases) { Text($0.title).tag($0) }
                }
                Toggle(L("Follow the Mouse", "跟随小鼠"), isOn: $settings.follow)
                Divider()
            }
            Toggle(L("Floor Shadow", "地面投影"), isOn: $settings.shadow)
            Toggle(L("Nose Trail · 1.5 s", "鼻尖轨迹 · 1.5 秒"), isOn: $settings.trail)
            Divider()
            Button(L("Zoom In", "放大")) { settings.scale(1.25) }
            Button(L("Zoom Out", "缩小")) { settings.scale(0.8) }
            Button(L("Reset View", "重置视角")) { settings = SideOrbitSettings() }
        } label: {
            Text(L("View", "视图"))
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
    }
}

/// The 3D pane while its frames are being built (or could not be): same size and colour as the 3D
/// view, so nothing moves when it appears.
private struct SideDarkPlaceholder: View {
    let failure: String?

    var body: some View {
        RoundedRectangle(cornerRadius: 10, style: .continuous)
            .fill(LinearGradient(colors: [Color(red: 0.045, green: 0.095, blue: 0.16), Color(red: 0.075, green: 0.17, blue: 0.235)],
                                 startPoint: .top, endPoint: .bottom))
            .overlay {
                if let failure {
                    Text(failure)
                        .font(.callout)
                        .foregroundStyle(.orange)
                        .multilineTextAlignment(.center)
                        .padding(18)
                } else {
                    VStack(spacing: 10) {
                        ProgressView().controlSize(.small)
                        Text(L("Building the 3D frames…", "正在生成三维帧…"))
                            .font(.callout)
                            .foregroundStyle(.white.opacity(0.85))
                    }
                    .environment(\.colorScheme, .dark)
                }
            }
    }
}

/// Playback for both panes: the behaviors along the whole video (analysis window marked) on the
/// same x-axis as the curves below, the time, and the buttons centred under the two panes.
private struct SideTransport: View {
    @ObservedObject var controller: PlayerController
    let track: PoseTrack
    let decorations: PlayerDecorations
    let window: ClosedRange<Double>?
    /// Changes when the analysis changes (the timeline's marks are redrawn then only).
    let stamp: Double

    var body: some View {
        let duration = max(0.1, track.duration)
        let time = controller.time
        VStack(spacing: 8) {
            HStack(spacing: 0) {
                Text(Fmt.clockPrecise(time))
                    .font(.system(.callout, design: .rounded).weight(.semibold).monospacedDigit())
                    .lineLimit(1)
                    .frame(width: SideStageGeometry.gutter, alignment: .leading)
                SideScrubTrack(controller: controller, time: time, duration: duration, marks: decorations.marks,
                               window: window, stamp: stamp)
                    .frame(height: SideStageGeometry.timeline)
                Text(Fmt.clock(duration))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .frame(width: SideStageGeometry.trailing, alignment: .trailing)
            }
            HStack(spacing: 8) {
                status.frame(maxWidth: .infinity, alignment: .leading)
                buttons.fixedSize()
                rate.frame(maxWidth: .infinity, alignment: .trailing)
            }
            .frame(height: SideStageGeometry.buttons)
        }
    }

    private var status: some View {
        let shown = controller.isPlaying ? controller.time : controller.frameTime
        let chip = decorations.chips?(shown).first
        return HStack(spacing: 8) {
            if let chip {
                Text(chip.text)
                    .font(.caption.weight(.semibold))
                    .lineLimit(1)
                    .foregroundStyle(.white)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 2)
                    .background(chip.color, in: Capsule())
                    .layoutPriority(1)
            }
            Text(String(format: L("Frame %d", "第 %d 帧"), track.frameIndex(at: controller.frameTime) ?? 0))
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
    }

    private var buttons: some View {
        HStack(spacing: 6) {
            button("backward.end.fill", L("Previous behavior bout", "上一段行为")) { bout(-1) }
            button("gobackward", L("Back 1 s (⇧←)", "后退 1 秒（⇧←）")) { controller.jump(-1) }
            button("backward.frame.fill", L("Previous frame (←)", "上一帧（←）")) { controller.step(-1) }
            Button {
                controller.toggle()
            } label: {
                Image(systemName: controller.isPlaying ? "pause.fill" : "play.fill")
                    .font(.title2)
                    .frame(width: 30)
            }
            .help(L("Play / pause (Space, after clicking the video)", "播放 / 暂停（点击视频后可按空格）"))
            button("forward.frame.fill", L("Next frame (→)", "下一帧（→）")) { controller.step(1) }
            button("goforward", L("Forward 1 s (⇧→)", "前进 1 秒（⇧→）")) { controller.jump(1) }
            button("forward.end.fill", L("Next behavior bout", "下一段行为")) { bout(1) }
        }
        .buttonStyle(.borderless)
        .imageScale(.large)
    }

    private func button(_ symbol: String, _ help: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: symbol).frame(width: 22) }
            .help(help)
            .accessibilityLabel(help)
    }

    private var rate: some View {
        Menu {
            ForEach([Float(0.1), 0.25, 0.5, 1, 2, 4, 8], id: \.self) { r in
                Button { controller.setRate(r) } label: {
                    if controller.rate == r { Label(String(format: "%g×", r), systemImage: "checkmark") } else { Text(String(format: "%g×", r)) }
                }
            }
        } label: {
            Text(String(format: "%g×", controller.rate)).font(.caption.weight(.semibold).monospacedDigit())
        }
        .menuStyle(.button)
        .controlSize(.small)
        .fixedSize()
        .help(L("Playback speed", "播放速度"))
    }

    /// Start of the previous (a moment back, so repeated presses keep going back) or next bout.
    private func bout(_ direction: Int) {
        if controller.isPlaying { controller.pause() }
        let t = controller.time
        let starts = Set(decorations.marks.map(\.start)).sorted()
        if direction > 0 {
            if let s = starts.first(where: { $0 > t + 0.05 }) { controller.seek(s) }
        } else {
            controller.seek(starts.last(where: { $0 < t - 0.3 }) ?? 0)
        }
    }
}

/// The timeline: behaviors in their colours, the analysis window, the playhead. Click or drag to go
/// to a moment (chase seeking: the picture follows the pointer smoothly).
private struct SideScrubTrack: View {
    let controller: PlayerController
    let time: Double
    let duration: Double
    let marks: [TimelineMark]
    let window: ClosedRange<Double>?
    let stamp: Double
    @State private var dragging = false

    var body: some View {
        GeometryReader { geo in
            let w = max(1, geo.size.width), h = geo.size.height
            let x = CGFloat(min(max(0, time / duration), 1)) * w
            ZStack(alignment: .topLeading) {
                SideTrackMarks(duration: duration, marks: marks, window: window, stamp: stamp).equatable()
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(Color.primary)
                    .frame(width: 3, height: h + 8)
                    .shadow(color: .black.opacity(0.25), radius: 1)
                    .offset(x: x - 1.5, y: -4)
                    .allowsHitTesting(false)
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { g in
                    if !dragging {
                        dragging = true
                        controller.beginScrub()
                    }
                    controller.scrub(to: Double(min(max(0, g.location.x / w), 1)) * duration)
                }
                .onEnded { _ in
                    dragging = false
                    controller.endScrub()
                })
        }
        .accessibilityElement()
        .accessibilityLabel(L("Position", "播放位置"))
        .accessibilityValue(Fmt.clockPrecise(time))
        .accessibilityAdjustableAction { d in controller.jump(d == .increment ? 1 : -1) }
    }
}

private struct SideTrackMarks: View, Equatable {
    let duration: Double
    let marks: [TimelineMark]
    let window: ClosedRange<Double>?
    let stamp: Double

    static func == (a: SideTrackMarks, b: SideTrackMarks) -> Bool {
        a.stamp == b.stamp && a.duration == b.duration && a.window == b.window && a.marks.count == b.marks.count
    }

    var body: some View {
        Canvas { ctx, size in
            let shape = Path(roundedRect: CGRect(origin: .zero, size: size), cornerRadius: 4)
            ctx.fill(shape, with: .color(Palette.inset))
            ctx.clip(to: shape)
            for m in marks {
                let x0 = CGFloat(max(0, m.start) / duration) * size.width
                let x1 = CGFloat(min(duration, max(m.end, m.start + duration / 4000)) / duration) * size.width
                ctx.fill(Path(CGRect(x: x0, y: 0, width: max(0.75, x1 - x0), height: size.height)), with: .color(m.color))
            }
            if let w = window {
                let a = CGFloat(max(0, w.lowerBound) / duration) * size.width
                let b = CGFloat(min(duration, w.upperBound) / duration) * size.width
                let wash = Color(nsColor: .controlBackgroundColor).opacity(0.62)
                ctx.fill(Path(CGRect(x: 0, y: 0, width: max(0, a), height: size.height)), with: .color(wash))
                ctx.fill(Path(CGRect(x: b, y: 0, width: max(0, size.width - b), height: size.height)), with: .color(wash))
                for x in [a, b] {
                    ctx.fill(Path(CGRect(x: x - 0.5, y: 0, width: 1, height: size.height)), with: .color(.primary.opacity(0.55)))
                }
            }
        }
        .help(L("Behaviors along the whole video; outside the analysis window it is paler. Click or drag to go there.",
                "整段视频的行为；分析窗口之外颜色较淡。点击或拖动可跳到该处。"))
    }
}

/// An ⓘ button that shows what a card shows (instead of a paragraph under it).
private struct SideInfoButton: View {
    let text: String
    @State private var shown = false

    var body: some View {
        Button {
            shown.toggle()
        } label: {
            Image(systemName: "info.circle")
        }
        .buttonStyle(.borderless)
        .foregroundStyle(.secondary)
        .help(L("What this shows", "说明"))
        .popover(isPresented: $shown, arrowEdge: .bottom) {
            Text(text)
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
                .frame(width: 340, alignment: .leading)
                .padding(14)
        }
    }
}

// MARK: - 3D skeleton

/// Mouse input over the 3D canvas only: drag rotates, scroll or pinch zooms, double-click resets.
private struct SideOrbitInput: NSViewRepresentable {
    @Binding var settings: SideOrbitSettings
    let camera: Double

    final class Surface: NSView {
        var onOrbit: ((Double, Double) -> Void)?
        var onZoom: ((Double) -> Void)?
        var onReset: (() -> Void)?
        override var acceptsFirstResponder: Bool { false }
        override func mouseDown(with event: NSEvent) { if event.clickCount == 2 { onReset?() } }
        override func mouseDragged(with event: NSEvent) { onOrbit?(Double(event.deltaX), Double(event.deltaY)) }
        override func scrollWheel(with event: NSEvent) {
            // Vertical scrolling zooms only while the pointer is on the 3D view; a mostly horizontal
            // or momentum scroll goes to the page.
            guard abs(event.scrollingDeltaY) > abs(event.scrollingDeltaX), event.momentumPhase == [] else {
                super.scrollWheel(with: event); return
            }
            let k = event.hasPreciseScrollingDeltas ? 0.009 : 0.09
            onZoom?(exp(Double(event.scrollingDeltaY) * k))
        }
        override func magnify(with event: NSEvent) { onZoom?(1 + Double(event.magnification)) }
    }

    func makeNSView(context: Context) -> Surface { Surface(frame: .zero) }

    func updateNSView(_ surface: Surface, context: Context) {
        let binding = $settings, camera = camera
        surface.onOrbit = { dx, dy in
            var v = binding.wrappedValue
            let (a, e) = v.angles(camera: camera)
            v.mode = .free
            v.yaw = (a + dx * 0.5).truncatingRemainder(dividingBy: 360)
            v.pitch = max(0, min(90, e + dy * 0.45))
            binding.wrappedValue = v
        }
        surface.onZoom = { f in binding.wrappedValue.scale(f) }
        surface.onReset = { binding.wrappedValue = SideOrbitSettings() }
    }
}

struct SideOrbitCanvas: View {
    let spatial: SideSpatial
    @ObservedObject var clock: SideFrameClock
    @Binding var settings: SideOrbitSettings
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
                Text(settings.follow ? L("Following the mouse", "跟随小鼠") : L("Fixed floor", "固定地面")).lineLimit(1)
                Text(String(format: "%.1f×", settings.zoom)).monospacedDigit()
                Spacer(minLength: 6)
                Text(L("L paw", "左爪")).foregroundStyle(Color.mint).lineLimit(1)
                Text(L("R paw", "右爪")).foregroundStyle(Color.orange).lineLimit(1)
            }
            .font(.caption.bold())
            .foregroundStyle(.white)
            .padding(10)
            .allowsHitTesting(false)
        }
        .overlay { SideOrbitInput(settings: $settings, camera: spatial.cameraPitch) }
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .help(L("Drag to rotate. Scroll or pinch to zoom. Double-click to reset. Positions are estimated from one camera.",
                "拖动旋转，滚轮或捏合缩放，双击重置。位置由单机位估计。"))
        .accessibilityLabel(L("3D skeleton of the current frame", "当前帧的三维骨架"))
    }
}

// MARK: - Frame signals

/// Neck height, forepaw heights, trunk speed and head–spine angle over the whole video (or 6 s around
/// the playhead), on the same x-axis as the timeline above; the values at the playhead on the right.
struct SideCurvesCard: View {
    let spatial: SideSpatial
    let clock: SideFrameClock
    let duration: Double
    let plotHeight: CGFloat
    let seek: (Double) -> Void

    @State private var mode = SideSpaceMemory.curveMode
    @State private var focus = SideSpaceMemory.curveFocus

    var body: some View {
        Card(padding: SideStageGeometry.padding) {
            HStack(spacing: 8) {
                Text(L("Frame signals", "运动曲线")).font(.headline).lineLimit(1).fixedSize()
                SideInfoButton(text: L("Click or drag on the curves to go to that moment. Dashed lines and * mark estimates without tracking support; amber bands are interpolated frames. Heights are relative to the median hind-paw height, in body lengths (BL). Whole-video view uses the same time axis as the timeline above.",
                                       "在曲线上点击或拖动可跳到该时刻。虚线和 * 表示缺少检测支持的重建值；琥珀色竖条为整帧插值。高度以后爪高度中位数为基准，单位为体长（BL）。全程视图与上方时间轴使用同一时间刻度。"))
                Spacer(minLength: 8)
                controls.layoutPriority(1)
            }
            .controlSize(.small)
            SideCurvesPlot(spatial: spatial, clock: clock, mode: mode, focus: focus, duration: duration, seek: seek)
                .frame(height: plotHeight)
            legend
        }
        .onChange(of: mode) { _, v in SideSpaceMemory.curveMode = v }
        .onChange(of: focus) { _, v in SideSpaceMemory.curveFocus = v }
    }

    private var controls: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                modePicker
                range.pickerStyle(.segmented).fixedSize()
                nextGap
            }
            HStack(spacing: 8) {
                modePicker
                range.pickerStyle(.segmented).fixedSize()
            }
            menu
        }
    }

    private var modePicker: some View {
        Picker(L("Show", "显示"), selection: $mode) {
            Text(L("Tracking only", "仅检测支持")).tag(0)
            Text(L("Short gaps filled", "短缺口补全")).tag(1)
            Text(L("All estimates", "全部重建值")).tag(2)
        }
        .pickerStyle(.menu)
        .fixedSize()
        .help(L("Which values to draw: only frames with tracking support, short gaps filled from the 3D skeleton, or every estimate",
                "绘制哪些数值：仅有检测支持的帧、用三维骨架补全短缺口、或全部重建值"))
    }

    private var range: some View {
        Picker(L("Range", "范围"), selection: $focus) {
            Text(L("Whole video", "全程")).tag(false)
            Text(L("6 s", "6 秒")).tag(true)
        }
        .labelsHidden()
        .help(L("The whole video, or 6 s around the playhead", "整段视频，或播放位置前后 6 秒"))
    }

    private var nextGap: some View {
        Button(L("Next Gap", "下一个缺口")) { goToNextGap() }
            .disabled(spatial.gapStarts.isEmpty)
            .fixedSize()
            .help(L("Go to the next stretch filled from the 3D skeleton (shown 6 s around it)", "跳到下一段由三维骨架补全的缺口（显示其前后 6 秒）"))
    }

    private var menu: some View {
        Menu {
            Picker(L("Show", "显示"), selection: $mode) {
                Text(L("Tracking only", "仅检测支持")).tag(0)
                Text(L("Short gaps filled", "短缺口补全")).tag(1)
                Text(L("All estimates", "全部重建值")).tag(2)
            }
            Picker(L("Range", "范围"), selection: $focus) {
                Text(L("Whole video", "全程")).tag(false)
                Text(L("6 s around the playhead", "播放位置前后 6 秒")).tag(true)
            }
            Divider()
            Button(L("Next Gap", "下一个缺口")) { goToNextGap() }
                .disabled(spatial.gapStarts.isEmpty)
        } label: {
            Text(L("Options", "选项"))
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
    }

    private func goToNextGap() {
        let next = spatial.gapStarts.first { $0 > clock.frame } ?? spatial.gapStarts.first
        if let next {
            focus = true
            seek(spatial.time(of: next))
        }
    }

    private var behaviors: [Int] {
        (0..<8).filter { l in spatial.frames.contains { $0.label == l } }
    }

    /// What the line styles and colours mean; items wrap as a whole, never inside.
    private var legend: some View {
        FlowLayout(spacing: 14, lineSpacing: 4) {
            SideLegendItem(text: L("Tracked", "检测支持")) {
                Capsule().fill(Color.secondary).frame(width: 16, height: 2)
            }
            SideLegendItem(text: L("Estimate *", "重建值 *")) {
                HStack(spacing: 2) { ForEach(0..<4, id: \.self) { _ in Capsule().fill(Color.secondary).frame(width: 3, height: 2) } }
            }
            SideLegendItem(text: L("Interpolated frame", "整帧插值")) {
                RoundedRectangle(cornerRadius: 2).fill(Color.yellow.opacity(0.55)).frame(width: 10, height: 10)
            }
            ForEach(behaviors, id: \.self) { i in
                SideLegendItem(text: SideLabel(rawValue: i)?.label.text ?? "") {
                    RoundedRectangle(cornerRadius: 2).fill(Palette.event(SideLabel(rawValue: i)?.color ?? 0)).frame(width: 10, height: 10)
                }
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
    }
}

/// A swatch and its name, kept on one line.
private struct SideLegendItem<Swatch: View>: View {
    let text: String
    @ViewBuilder var swatch: Swatch

    var body: some View {
        HStack(spacing: 5) {
            swatch
            Text(text).lineLimit(1)
        }
        .fixedSize()
    }
}

/// Positions inside the curves plot. The plotted area starts and ends where the timeline of the
/// stage does (same card width, same padding, same columns).
private struct SideCurveGeometry {
    let size: CGSize
    var x0: CGFloat { SideStageGeometry.gutter }
    var x1: CGFloat { max(x0 + 1, size.width - SideStageGeometry.trailing) }
    var width: CGFloat { x1 - x0 }
    let stripTop: CGFloat = 6
    let stripHeight: CGFloat = 12
    var rowsTop: CGFloat { 28 }
    var rowsBottom: CGFloat { max(rowsTop + 40, size.height - 22) }
    var rowHeight: CGFloat { (rowsBottom - rowsTop) / 4 }
    /// Top and height of the plotted band of a row.
    func band(_ row: Int) -> (top: CGFloat, height: CGFloat) {
        (rowsTop + CGFloat(row) * rowHeight + 4, max(8, rowHeight - 12))
    }
    func x(_ t: Double, begin: Double, span: Double) -> CGFloat { x0 + width * CGFloat((t - begin) / span) }
}

/// Row of each of the five traces (left and right forepaw share a row) and how it is drawn.
private enum SideCurveStyle {
    static let names = [LText("Neck height", "颈高"), LText("Forepaws", "前爪"), LText("Speed", "速度"), LText("Head–spine", "头脊角")]
    static let units = ["BL", "BL", "BL/s", "°"]
    static let colors: [Color] = [.cyan, Color(red: 0.2, green: 0.8, blue: 0.62), Color(red: 0.42, green: 0.7, blue: 1.0), .pink, .orange]
    static func row(_ trace: Int) -> Int { trace == 4 ? 1 : trace }
    static let background = Color(red: 0.045, green: 0.11, blue: 0.17)
}

struct SideCurvesPlot: View {
    let spatial: SideSpatial
    @ObservedObject var clock: SideFrameClock
    let mode: Int
    let focus: Bool
    let duration: Double
    let seek: (Double) -> Void

    /// Frames drawn and the time span shown: the whole video from 0 (as the timeline), or 6 s.
    private func interval(_ frame: Int) -> (range: Range<Int>, begin: Double, span: Double) {
        let n = spatial.frames.count
        guard n > 0 else { return (0..<0, 0, 1) }
        let last = spatial.time(of: n - 1)
        if !focus || n < 3 { return (0..<n, 0, max(1e-6, max(duration, last))) }
        let t0 = spatial.time(of: 0)
        let start = max(t0, min(spatial.time(of: frame) - 3, max(t0, last - 6)))
        let a = min(n - 2, spatial.frame(at: start))
        let b = min(n, max(a + 2, spatial.frame(at: start + 6) + 1))
        return (a..<b, start, max(1e-6, min(6, last - start)))
    }

    var body: some View {
        let n = spatial.frames.count
        let frame = min(max(0, clock.frame), max(0, n - 1))
        let w = interval(frame)
        GeometryReader { geo in
            let size = geo.size
            ZStack(alignment: .topLeading) {
                SideCurvesCanvas(spatial: spatial, mode: mode, range: w.range, begin: w.begin, span: w.span, size: size)
                    .equatable()
                SideCurvesCursor(spatial: spatial, mode: mode, frame: frame, begin: w.begin, span: w.span, size: size)
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { v in if !focus { go(v.location, size, w.begin, w.span) } }
                .onEnded { v in go(v.location, size, w.begin, w.span) })
        }
        .accessibilityElement()
        .accessibilityLabel(L("Frame signals", "运动曲线"))
    }

    private func go(_ p: CGPoint, _ size: CGSize, _ begin: Double, _ span: Double) {
        let g = SideCurveGeometry(size: size)
        guard p.x >= g.x0 - 8 else { return }
        let f = min(1, max(0, Double((p.x - g.x0) / g.width)))
        seek(begin + f * span)
    }
}

/// Everything of the curves that does not move with the playhead.
private struct SideCurvesCanvas: View, Equatable {
    let spatial: SideSpatial
    let mode: Int
    let range: Range<Int>
    let begin: Double
    let span: Double
    let size: CGSize

    static func == (a: SideCurvesCanvas, b: SideCurvesCanvas) -> Bool {
        a.mode == b.mode && a.range == b.range && a.begin == b.begin && a.span == b.span && a.size == b.size
    }

    var body: some View {
        Canvas { ctx, size in
            let g = SideCurveGeometry(size: size)
            func caption(_ s: String, _ opacity: Double = 0.85, weight: Font.Weight = .medium) -> Text {
                Text(s).font(.system(size: 10.5, weight: weight)).foregroundColor(.white.opacity(opacity))
            }
            func xAt(_ i: Int) -> CGFloat { g.x(spatial.time(of: i), begin: begin, span: span) }
            // Time grid and ticks (m:ss for a minute or more, else seconds).
            let clockTicks = span >= 60
            for tick in 0...5 {
                let x = g.x0 + g.width * CGFloat(tick) / 5
                ctx.fill(Path(CGRect(x: x, y: g.stripTop, width: 0.7, height: g.rowsBottom - g.stripTop)), with: .color(.white.opacity(0.14)))
                let t = begin + span * Double(tick) / 5
                ctx.draw(caption(clockTicks ? Fmt.clock(t) : String(format: "%.1f", t), 0.75), at: CGPoint(x: x, y: size.height - 10),
                         anchor: tick == 0 ? .leading : tick == 5 ? .trailing : .center)
            }
            ctx.draw(caption(clockTicks ? L("Time", "时间") : L("Time  s", "时间  s"), 0.75), at: CGPoint(x: 10, y: size.height - 10), anchor: .leading)
            ctx.draw(caption(L("Behavior", "行为")), at: CGPoint(x: 10, y: g.stripTop + g.stripHeight / 2), anchor: .leading)
            // Behavior strip and interpolated frames, as runs.
            if !range.isEmpty {
                let dx = g.width / CGFloat(max(1, range.count - 1))
                var i = range.lowerBound
                while i < range.upperBound {
                    let f = spatial.frames[i]
                    var j = i + 1
                    while j < range.upperBound && spatial.frames[j].label == f.label && (spatial.frames[j].quality == 2) == (f.quality == 2) { j += 1 }
                    let x = max(g.x0, xAt(i))
                    let xe = min(g.x1, j < range.upperBound ? xAt(j) : xAt(j - 1) + max(0.5, dx))
                    let color = f.quality == 2 ? Color.yellow : Palette.event(SideLabel(rawValue: f.label)?.color ?? 0)
                    ctx.fill(Path(CGRect(x: x, y: g.stripTop, width: max(0.5, xe - x), height: g.stripHeight)), with: .color(color))
                    if f.quality == 2 {
                        ctx.fill(Path(CGRect(x: x, y: g.rowsTop, width: max(1, xe - x), height: g.rowsBottom - g.rowsTop)),
                                 with: .color(.yellow.opacity(0.3)))
                    }
                    i = j
                }
            }
            // Rows: name and unit on the left, scale next to the axis.
            for row in 0..<4 {
                let b = g.band(row)
                let hi = spatial.scales[row], lo = row == 1 ? -0.2 : 0.0
                let mid = g.rowsTop + (CGFloat(row) + 0.5) * g.rowHeight
                ctx.draw(caption(SideCurveStyle.names[row].text, 0.92, weight: .semibold), at: CGPoint(x: 10, y: mid - 6), anchor: .leading)
                ctx.draw(caption(SideCurveStyle.units[row], 0.6), at: CGPoint(x: 10, y: mid + 8), anchor: .leading)
                ctx.draw(caption(String(format: "%.1f", hi), 0.7), at: CGPoint(x: g.x0 - 6, y: b.top), anchor: .trailing)
                ctx.draw(caption(String(format: "%.1f", lo), 0.7), at: CGPoint(x: g.x0 - 6, y: b.top + b.height), anchor: .trailing)
                ctx.fill(Path(CGRect(x: g.x0, y: b.top + b.height, width: g.width, height: 0.7)), with: .color(.white.opacity(0.22)))
            }
            // Traces; long ranges thinned to about two samples per point.
            guard !range.isEmpty else { return }
            let step = max(1, range.count / max(1, Int(g.width * 2)))
            for j in spatial.signals.indices {
                let row = SideCurveStyle.row(j)
                guard row < 4 else { continue }
                let b = g.band(row)
                let hi = spatial.scales[row], lo = row == 1 ? -0.2 : 0.0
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
                    let u = max(0, min(1, (value - lo) / max(1e-9, hi - lo)))
                    let pt = CGPoint(x: xAt(k), y: b.top + b.height * CGFloat(1 - u))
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
                let color = SideCurveStyle.colors[j % SideCurveStyle.colors.count]
                ctx.stroke(path, with: .color(color), lineWidth: 1.35)
                ctx.stroke(estimate, with: .color(color), style: StrokeStyle(lineWidth: 1.65, dash: [2.5, 1.6]))
            }
        }
        .background(SideCurveStyle.background, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
    }
}

/// The playhead and the values under it (right column), redrawn with the frame.
private struct SideCurvesCursor: View {
    let spatial: SideSpatial
    let mode: Int
    let frame: Int
    let begin: Double
    let span: Double
    let size: CGSize

    var body: some View {
        Canvas { ctx, size in
            let g = SideCurveGeometry(size: size)
            guard spatial.frames.indices.contains(frame) else { return }
            let t = spatial.time(of: frame)
            if t >= begin - 1e-9 && t <= begin + span + 1e-9 {
                let x = g.x(t, begin: begin, span: span)
                ctx.fill(Path(CGRect(x: x - 0.75, y: 2, width: 1.5, height: g.rowsBottom - 2)), with: .color(.white.opacity(0.92)))
            }
            let vx = g.x1 + 8
            for row in 0..<4 {
                let mid = g.rowsTop + (CGFloat(row) + 0.5) * g.rowHeight
                if row == 1 {
                    ctx.draw(value(1, row), at: CGPoint(x: vx, y: mid - 7), anchor: .leading)
                    ctx.draw(value(4, row), at: CGPoint(x: vx, y: mid + 7), anchor: .leading)
                } else {
                    ctx.draw(value(row, row), at: CGPoint(x: vx, y: mid), anchor: .leading)
                }
            }
        }
        .allowsHitTesting(false)
    }

    private func value(_ trace: Int, _ row: Int) -> Text {
        let color = SideCurveStyle.colors[trace]
        guard spatial.signals.indices.contains(trace) else { return Text("") }
        let s = spatial.signals[trace]
        let kind = Int(s.kind[frame])
        guard mode >= kind, let v = s.values[frame], v.isFinite else {
            return Text("—").font(.system(size: 11, weight: .semibold).monospacedDigit()).foregroundColor(color.opacity(0.6))
        }
        let text = row == 3 ? String(format: "%.0f°", v) : String(format: "%.2f", v)
        return Text(text + (kind > 0 ? "*" : "")).font(.system(size: 11, weight: .semibold).monospacedDigit()).foregroundColor(color)
    }
}

// MARK: - Floor maps

/// The trunk's position on the floor seen from above: the path in behavior colours, the dwell time
/// or the mean speed per cell. Map on the left, its settings and readout in a column on the right.
struct SideFloorMapCard: View {
    let spatial: SideSpatial
    let clock: SideFrameClock
    @Binding var style: HeatmapStyle
    @Binding var bridges: Bool
    let mapHeight: CGFloat
    let seek: (Int) -> Void

    @State private var metric = SideSpaceMemory.metric
    @State private var filter = SideSpaceMemory.filter
    @State private var windowOnly = SideSpaceMemory.windowOnly
    @State private var hovered: SideSpatial.Cell?
    @State private var showStyle = false
    @State private var cache = SideMapCache()

    private static let panelWidth: CGFloat = 250
    private var cellSize: Double { metric == .path ? 0.25 : style.cellSize }

    var body: some View {
        let d = spatial
        let slice = cache.slice(d, filter: filter, cellSize: cellSize, windowOnly: windowOnly)
        let key = "\(metric.rawValue)|\(filter)|\(windowOnly)|\(style.stored)"
        let layer: (SideMapLayer, CGImage?)? = metric == .path ? nil : cache.layer(d, slice: slice, metric: metric, style: style, key: key)
        Card(padding: SideStageGeometry.padding) {
            HStack(spacing: 8) {
                Text(L("Floor maps", "空间分布")).font(.headline).lineLimit(1).fixedSize()
                SideInfoButton(text: L("The midpoint of the neck and the tail base seen from above: X to the right, Y away from the camera (estimated depth). Click the path or a cell to go to that moment. Maps leave out unscored and interpolated frames; the extent is the range the mouse covered, not the arena.",
                                       "从上方看颈部与尾根中点：X 向右，Y 远离相机（估计深度）。点击轨迹或格子可跳到该时刻。统计排除未评分及整帧插值；范围为小鼠实际到过的区域，不代表场地边界。"))
                Spacer(minLength: 8)
                Text(String(format: L("%.2f s mapped", "已定位 %.2f 秒"), slice.seconds))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            // Map and settings column of equal height: the map takes at least `mapHeight`, and grows
            // with the column when its legend is long.
            HStack(alignment: .top, spacing: 16) {
                map(slice, layer, key: key)
                    .frame(maxWidth: .infinity)
                    .frame(minHeight: mapHeight, maxHeight: .infinity)
                panel(slice, layer?.0)
                    .frame(width: Self.panelWidth)
                    .frame(maxHeight: .infinity, alignment: .top)
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .onChange(of: metric) { _, v in SideSpaceMemory.metric = v; hovered = nil }
        .onChange(of: filter) { _, v in SideSpaceMemory.filter = v }
        .onChange(of: windowOnly) { _, v in SideSpaceMemory.windowOnly = v }
    }

    @ViewBuilder
    private func map(_ slice: SideSpatial.Slice, _ layer: (SideMapLayer, CGImage?)?, key: String) -> some View {
        let d = spatial
        if slice.indices.isEmpty {
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(Color(red: 0.045, green: 0.11, blue: 0.17))
                .overlay {
                    Text(L("No valid position for this selection.", "当前选择没有有效位置。"))
                        .font(.callout)
                        .foregroundStyle(.white.opacity(0.8))
                }
        } else {
            let b4 = cache.bounds(d, cellSize: 0.25)
            let extent = metric == .path ? b4.map { $0 * 0.25 } : cache.bounds(d, cellSize: style.cellSize).map { $0 * style.cellSize }
            GeometryReader { geo in
                let t = SidePlanTransform(bl: extent, size: geo.size)
                ZStack {
                    SideMapStatic(spatial: d, slice: slice, metric: metric, filter: filter, bridges: bridges, layer: layer,
                                  style: style, transform: t, key: key + "|\(bridges)|\(geo.size.width)x\(geo.size.height)")
                        .equatable()
                    SideMapPlayhead(spatial: d, clock: clock, slice: slice, metric: metric, filter: filter, bridges: bridges,
                                    hovered: hovered, cellSize: cellSize, transform: t)
                }
                .contentShape(Rectangle())
                .onContinuousHover { phase in
                    switch phase {
                    case .active(let pt): hovered = metric == .path ? nil : t.cell(pt, size: cellSize)
                    case .ended: hovered = nil
                    }
                }
                .gesture(DragGesture(minimumDistance: 0).onEnded { g in tap(g.location, t, slice) })
            }
        }
    }

    private func panel(_ slice: SideSpatial.Slice, _ layer: SideMapLayer?) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Picker(L("Map", "图层"), selection: $metric) {
                ForEach(SideMapLayer.Metric.allCases) { Text($0.title).tag($0) }
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            Picker(L("Behavior", "行为"), selection: $filter) {
                Text(L("All behaviors", "全部行为")).tag(-1)
                ForEach(behaviors, id: \.self) { i in Text(SideLabel(rawValue: i)?.label.text ?? "").tag(i) }
            }
            .pickerStyle(.menu)
            Toggle(L("Analysis window only", "仅分析窗口"), isOn: $windowOnly)
                .toggleStyle(.checkbox)
            if metric == .path {
                Toggle(L("Bridge short gaps", "连接短缺口"), isOn: $bridges)
                    .toggleStyle(.checkbox)
                    .help(L("Display only. At most 100 ms missing, 0.5 BL travel and 6 BL/s per step.",
                            "仅影响显示。缺失不超过 100 毫秒，累计移动不超过 0.5 BL，逐帧速度不超过 6 BL/s。"))
            } else {
                Button(L("Map Style…", "热图样式…")) { showStyle = true }
                    .popover(isPresented: $showStyle, arrowEdge: .trailing) {
                        SideHeatmapStyleEditor(style: $style, metric: metric).frame(width: 380).frame(maxHeight: 560)
                    }
                    .help(L("Palette, colour range, scale and cells (display only)", "配色、颜色范围、色标与格子（仅影响显示）"))
            }
            Divider()
            if let layer {
                SideColorScale(style: style, layer: layer)
            } else {
                pathLegend(slice)
            }
            Spacer(minLength: 0)
            Text(readout(slice, layer))
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(8)
                .background(Palette.inset, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
        }
        .controlSize(.small)
    }

    private var behaviors: [Int] {
        (0..<8).filter { l in spatial.frames.contains { $0.label == l } }
    }

    private func pathLegend(_ slice: SideSpatial.Slice) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            FlowLayout(spacing: 10, lineSpacing: 4) {
                ForEach(behaviors, id: \.self) { i in
                    SideLegendItem(text: SideLabel(rawValue: i)?.label.text ?? "") {
                        Circle().fill(Palette.event(SideLabel(rawValue: i)?.color ?? 0)).frame(width: 7, height: 7)
                    }
                }
            }
            HStack(spacing: 12) {
                SideLegendItem(text: L("Start", "起点")) { Circle().fill(Color.green).frame(width: 7, height: 7) }
                SideLegendItem(text: L("End", "终点")) { Circle().fill(Color.red).frame(width: 7, height: 7) }
                if bridges {
                    let n = spatial.gaps.filter { g in g.matches(spatial.frames, filter: filter) && (!windowOnly || spatial.window.contains(g.before)) }.count
                    SideLegendItem(text: String(format: L("%d bridged", "%d 段补连"), n)) {
                        HStack(spacing: 1.5) { ForEach(0..<3, id: \.self) { _ in Capsule().fill(Color.yellow).frame(width: 3, height: 2) } }
                    }
                }
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
    }

    private func readout(_ slice: SideSpatial.Slice, _ layer: SideMapLayer?) -> String {
        if let c = hovered, let v = slice.cells[c] {
            var s = String(format: L("%.2f s · %d frames", "%.2f 秒 · %d 帧"), v.seconds, v.count)
            if let m = v.mean { s += String(format: " · %.2f BL/s", m) }
            if let layer, let shown = layer.value(at: c), layer.smoothed { s += String(format: L(" · smoothed %@", " · 平滑后 %@"), HeatmapRenderer.label(shown) + " " + layer.unit) }
            return s
        }
        return metric == .path ? L("Click the path to go to that moment.", "点击轨迹可跳到该时刻。")
                               : L("Point at a cell to read it; click to go to its first moment.", "指向格子可读数，点击跳到其首次出现的时刻。")
    }

    private func tap(_ pt: CGPoint, _ t: SidePlanTransform, _ slice: SideSpatial.Slice) {
        if metric == .path {
            var best: CGFloat = 18, target: Int?
            for i in slice.indices {
                let f = spatial.frames[i]
                let p = t.point(f.x, f.y)
                let dist = hypot(p.x - pt.x, p.y - pt.y)
                if dist < best { best = dist; target = i }
            }
            if let target { seek(target) }
        } else if let v = slice.cells[t.cell(pt, size: cellSize)], metric == .dwell || v.speeds > 0 {
            seek(v.first)
        }
    }
}

/// The heatmap's colour scale for a narrow column: the bar, then its two ends, then the scale.
struct SideColorScale: View {
    let style: HeatmapStyle
    let layer: SideMapLayer

    var body: some View {
        let colors = HeatmapRenderer.bar(style: style, divergingMap: layer.diverging, samples: 24).map { Color(red: $0.r, green: $0.g, blue: $0.b) }
        let r = layer.range
        VStack(alignment: .leading, spacing: 4) {
            LinearGradient(colors: colors, startPoint: .leading, endPoint: .trailing)
                .frame(height: 9)
                .clipShape(Capsule())
            HStack {
                Text(HeatmapRenderer.label(r.lo))
                Spacer(minLength: 6)
                Text((r.clipped ? "≥ " : "") + HeatmapRenderer.label(r.hi))
            }
            .font(.caption.monospacedDigit())
            Text(layer.unit + (style.scale != .linear ? " · " + style.scale.title : ""))
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .accessibilityElement(children: .combine)
    }
}
