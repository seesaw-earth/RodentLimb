// SideViewCards.swift — result cards of the open-field side-view task (1.5): the trunk's path on the
// floor estimated from the 3D skeleton, the transitions between behaviors, rearing in numbers, and
// what the camera and the tracking were like. The shared behavior cards (ethogram, time course,
// composition, neck-height signal) cover the rest.

import SwiftUI

/// Short label of a side-view behavior index (0–7).
private func sideName(_ i: Int) -> String { SideLabel(rawValue: i)?.label.text ?? "—" }

// MARK: - Floor trajectory

@MainActor
struct SideTrajectoryCard: View {
    let detail: SideViewDetail
    let seek: (Double) -> Void

    var body: some View {
        Card {
            CardHeader(L("Path on the floor", "地面轨迹"), symbol: "point.topleft.down.to.point.bottomright.curvepath",
                       subtitle: L("Midpoint of the neck and the tail base seen from above, in body lengths; up = away from the camera. Depth comes from one camera, so it is less certain than the left–right position. Click to go to that moment.",
                                   "从上方看颈部与尾根中点的位置，单位为体长；向上 = 远离相机。深度来自单个相机，不如左右位置确定。点击可跳到该时刻。"))
            let dots = detail.path
            if dots.count < 2 {
                Text(L("Not enough measured frames.", "实测帧不足。")).font(.callout).foregroundStyle(.secondary)
            } else {
                GeometryReader { geo in
                    let fit = Fit(dots, size: geo.size)
                    Canvas { ctx, _ in
                        var path = Path()
                        for (k, d) in dots.enumerated() {
                            let p = fit.point(d)
                            if d.broken || k == 0 { path.move(to: p) } else { path.addLine(to: p) }
                        }
                        ctx.stroke(path, with: .color(Palette.assay(.openFieldSide).opacity(0.75)), lineWidth: 1.2)
                        if let a = dots.first { ctx.fill(Path(ellipseIn: CGRect(origin: fit.point(a), size: .zero).insetBy(dx: -4, dy: -4)), with: .color(.green)) }
                        if let b = dots.last { ctx.fill(Path(ellipseIn: CGRect(origin: fit.point(b), size: .zero).insetBy(dx: -4, dy: -4)), with: .color(.red)) }
                    }
                    .contentShape(Rectangle())
                    .onTapGesture { loc in
                        if let d = fit.nearest(to: loc, in: dots) { seek(d.t ?? Double(d.i) / max(1, detail.fps)) }
                    }
                    .overlay(alignment: .bottomLeading) {
                        Text(String(format: L("%.1f × %.1f BL · start green, end red", "%.1f × %.1f 体长 · 绿色起点，红色终点"), fit.spanX, fit.spanY))
                            .font(.caption2).foregroundStyle(.secondary).padding(4)
                    }
                }
                .frame(height: 240)
                .accessibilityLabel(L("Path on the floor", "地面轨迹"))
            }
            HStack(spacing: 16) {
                stat(L("Distance", "距离"), detail.distanceBL.map { String(format: "%.1f BL", $0) } ?? "—")
                stat(L("Measured over", "计算时长"), String(format: "%.0f s", detail.distanceSeconds))
            }
        }
    }

    private func stat(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.callout.monospacedDigit())
        }
    }

    /// Equal-scale fit of the path into the canvas (y up = away from the camera).
    private struct Fit {
        let minX: Double, minY: Double, scale: Double, offX: Double, offY: Double, height: Double
        let spanX: Double, spanY: Double

        init(_ dots: [SideViewReport.PathDot], size: CGSize) {
            let xs = dots.map(\.x), ys = dots.map(\.y)
            let x0 = xs.min() ?? 0, x1 = xs.max() ?? 1, y0 = ys.min() ?? 0, y1 = ys.max() ?? 1
            spanX = x1 - x0; spanY = y1 - y0
            let w = Double(size.width) - 16, h = Double(size.height) - 16
            scale = min(w / max(spanX, 1e-6), h / max(spanY, 1e-6))
            minX = x0; minY = y0
            offX = 8 + (w - spanX * scale) / 2
            offY = 8 + (h - spanY * scale) / 2
            height = Double(size.height)
        }

        func point(_ d: SideViewReport.PathDot) -> CGPoint {
            CGPoint(x: offX + (d.x - minX) * scale, y: height - (offY + (d.y - minY) * scale))
        }

        func nearest(to p: CGPoint, in dots: [SideViewReport.PathDot]) -> SideViewReport.PathDot? {
            dots.min { a, b in
                let pa = point(a), pb = point(b)
                return hypot(pa.x - p.x, pa.y - p.y) < hypot(pb.x - p.x, pb.y - p.y)
            }
        }
    }
}

// MARK: - Transitions

@MainActor
struct SideTransitionsCard: View {
    let detail: SideViewDetail

    /// Behaviors that occur (rows / columns of the matrix), in the app's order.
    private var states: [Int] {
        SideLabel.scored.map(\.rawValue).filter { i in
            i < detail.states.count && detail.states[i] > 0
        }
    }

    var body: some View {
        let s = states
        Card {
            CardHeader(L("Transitions between behaviors", "行为之间的转换"), symbol: "arrow.triangle.swap",
                       subtitle: L("Share of the transitions out of each behavior (row) that went to each other behavior (column), with the counts. Unscored frames are left out.",
                                   "每一行行为转出时，转到各列行为的比例（及次数）。未评分帧不计入。"))
            if s.count < 2 {
                Text(L("Fewer than two behaviors occurred.", "出现的行为少于两种。")).font(.callout).foregroundStyle(.secondary)
            } else {
                // Cells as wide as the card allows (narrower on a narrow card), scrolling sideways
                // only when even the narrowest do not fit — names are never squeezed.
                ViewThatFits(in: .horizontal) {
                    matrix(s, cell: 62, name: 96)
                    matrix(s, cell: 50, name: 84)
                    matrix(s, cell: 44, name: 72)
                    ScrollView(.horizontal) { matrix(s, cell: 44, name: 72).padding(.bottom, 4) }
                }
            }
        }
    }

    private func matrix(_ s: [Int], cell w: CGFloat, name: CGFloat) -> some View {
        Grid(alignment: .center, horizontalSpacing: 3, verticalSpacing: 3) {
            GridRow {
                Text(L("from \\ to", "从 \\ 到")).font(.caption2).foregroundStyle(.secondary).lineLimit(1).frame(width: name, alignment: .trailing)
                ForEach(s, id: \.self) { j in
                    Text(sideName(j)).font(.caption2).lineLimit(2).multilineTextAlignment(.center).frame(width: w)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            ForEach(s, id: \.self) { i in
                GridRow {
                    Text(sideName(i)).font(.caption2).lineLimit(1).truncationMode(.tail).frame(width: name, alignment: .trailing)
                    ForEach(s, id: \.self) { j in cell(i, j, width: w) }
                }
            }
        }
        .fixedSize()
    }

    @ViewBuilder
    private func cell(_ i: Int, _ j: Int, width w: CGFloat) -> some View {
        if i == j {
            Rectangle().fill(Color.secondary.opacity(0.08)).frame(width: w, height: 30)
        } else {
            let p = detail.probability(i, j) ?? 0
            let n = detail.transitions[i][j]
            ZStack {
                Rectangle().fill(Palette.assay(.openFieldSide).opacity(0.08 + 0.8 * p))
                VStack(spacing: 0) {
                    Text(n > 0 ? String(format: "%.0f%%", p * 100) : "·").font(.caption.monospacedDigit())
                    if n > 0 { Text("\(n)").font(.caption2.monospacedDigit()).foregroundStyle(.secondary) }
                }
                .foregroundStyle(p > 0.55 ? Color.white : Color.primary)
            }
            .frame(width: w, height: 30)
            .help(String(format: L("%@ → %@: %d of %d transitions", "%@ → %@：%d / %d 次转换"), sideName(i), sideName(j), n,
                         detail.transitions[i].reduce(0, +)))
        }
    }
}

// MARK: - Agreement with human labels

/// Frame-by-frame agreement of the rules with imported human labels: accuracy and Cohen's κ, per
/// behavior time, precision, recall and F1, and the confusion matrix (rows = person, columns = rules).
@MainActor
struct SideAgreementCard: View {
    let agreement: SideAgreement

    private func pct(_ v: Double?) -> String { v.map { String(format: "%.0f%%", $0 * 100) } ?? "—" }

    var body: some View {
        let a = agreement
        let fps = max(a.fps, 1e-9)
        Card {
            CardHeader(L("Agreement with human labels", "与人工标签的一致性"), symbol: "person.2.badge.gearshape",
                       subtitle: String(format: L("%@ · %.1f s labelled by a person; %.1f s scored by both. Measures use the person's labels where there are any.",
                                                  "%@ · 人工标注 %.1f 秒；双方均评分 %.1f 秒。有人工标签处，指标采用人工标签。"),
                                        a.source, a.annotatedSeconds, a.comparedSeconds))
            FlowLayout(spacing: 22, lineSpacing: 8) {
                stat(L("Frame agreement", "逐帧一致率"), pct(a.accuracy))
                stat(L("Cohen's κ", "Cohen κ"), a.kappa.map { String(format: "%.2f", $0) } ?? "—")
                if a.conflicts > 0 { stat(L("Conflicting frames", "冲突帧"), "\(a.conflicts)") }
            }
            if !a.rows.isEmpty {
                ViewThatFits(in: .horizontal) {
                    table(a, fps: fps).fixedSize()
                    ScrollView(.horizontal) { table(a, fps: fps).fixedSize().padding(.bottom, 4) }
                }
                Text(L("Precision: share of the rules' frames of a behavior that the person also gave it. Recall: share of the person's frames that the rules found. Episodes: rules / person, inside the labelled stretches.",
                       "精确率：规则判为该行为的帧中，人工也如此标注的比例。召回率：人工标注的帧中被规则找到的比例。次数：规则 / 人工，仅在标注区间内。"))
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                ViewThatFits(in: .horizontal) {
                    confusion(a).fixedSize()
                    ScrollView(.horizontal) { confusion(a).fixedSize().padding(.bottom, 4) }
                }
            }
        }
    }

    private func table(_ a: SideAgreement, fps: Double) -> some View {
                Grid(alignment: .trailing, horizontalSpacing: 14, verticalSpacing: 4) {
                    GridRow {
                        Text(L("Behavior", "行为")).gridColumnAlignment(.leading)
                        Text(L("Rules (s)", "规则（秒）"))
                        Text(L("Person (s)", "人工（秒）"))
                        Text(L("Precision", "精确率"))
                        Text(L("Recall", "召回率"))
                        Text("F1")
                        Text(L("Episodes", "次数"))
                    }
                    .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    Divider().gridCellUnsizedAxes(.horizontal)
                    ForEach(a.rows, id: \.key) { r in
                        GridRow {
                            HStack(spacing: 6) {
                                Circle().fill(Palette.event(SideLabel(key: r.key)?.color ?? 0x999999)).frame(width: 8, height: 8)
                                Text(SideLabel(key: r.key)?.label.text ?? r.key).lineLimit(1)
                            }
                            Text(String(format: "%.1f", r.autoSeconds(fps)))
                            Text(String(format: "%.1f", r.humanSeconds(fps)))
                            Text(pct(r.precision))
                            Text(pct(r.recall))
                            Text(r.f1.map { String(format: "%.2f", $0) } ?? "—").fontWeight(.semibold)
                            Text("\(r.autoRuns) / \(r.humanRuns)")
                        }
                        .font(.callout.monospacedDigit())
                    }
                }
    }

    private func stat(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(value).font(.title2.weight(.semibold).monospacedDigit())
            Text(title).font(.caption).foregroundStyle(.secondary)
        }
    }

    /// Rows = the person's label, columns = the rules' label; each row shaded by its share.
    @ViewBuilder
    private func confusion(_ a: SideAgreement) -> some View {
        let used = (0..<SideLabel.allCases.count).filter { i in
            a.confusion[i].reduce(0, +) > 0 || a.confusion.reduce(0) { $0 + $1[i] } > 0
        }
        if used.count >= 2 {
            Grid(alignment: .center, horizontalSpacing: 3, verticalSpacing: 3) {
                GridRow {
                    Text(L("person \\ rules", "人工 \\ 规则")).font(.caption2).foregroundStyle(.secondary)
                    ForEach(used, id: \.self) { j in
                        Text(sideName(j)).font(.caption2).lineLimit(2).multilineTextAlignment(.center).frame(width: 62)
                    }
                }
                ForEach(used, id: \.self) { i in
                    let total = max(1, a.confusion[i].reduce(0, +))
                    GridRow {
                        Text(sideName(i)).font(.caption2).lineLimit(1).frame(width: 96, alignment: .trailing)
                        ForEach(used, id: \.self) { j in
                            let n = a.confusion[i][j]
                            let share = Double(n) / Double(total)
                            ZStack {
                                Rectangle().fill((i == j ? Color.green : Palette.assay(.openFieldSide)).opacity(0.06 + 0.8 * share))
                                Text(n > 0 ? String(format: "%.0f%%", share * 100) : "·").font(.caption.monospacedDigit())
                                    .foregroundStyle(share > 0.55 ? Color.white : Color.primary)
                            }
                            .frame(width: 62, height: 26)
                            .help(String(format: L("Person: %@, rules: %@ — %d frames", "人工：%@，规则：%@ —— %d 帧"), sideName(i), sideName(j), n))
                        }
                    }
                }
            }
        }
    }
}

// MARK: - Tracking and camera

@MainActor
struct SideQualityCard: View {
    let detail: SideViewDetail

    private static let points = [LText("Nose", "鼻尖"), LText("Left ear", "左耳"), LText("Right ear", "右耳"), LText("Left forepaw", "左前爪"),
                                 LText("Right forepaw", "右前爪"), LText("Left hind paw", "左后爪"), LText("Right hind paw", "右后爪"),
                                 LText("Tail base", "尾根")]

    private var timing: String {
        if detail.variableTiming == true {
            return String(format: L("mean rate; variable timing (timestamps up to %.1f frames off, longest frame %.0f ms): source timestamps kept",
                                    "平均帧率；帧间隔不均匀（时间戳最多偏离 %.1f 帧，最长单帧 %.0f 毫秒）：已保留原始时间戳"),
                          detail.timingJitter, (detail.longestFrameSeconds ?? 0) * 1000)
        }
        if detail.resampled { return L("resampled (irregular timestamps)", "已重采样（时间戳不规则）") }
        return String(format: L("timestamps within %.2f frame", "时间戳偏差 ≤ %.2f 帧"), detail.timingJitter)
    }

    var body: some View {
        let n = Double(max(1, detail.frames))
        Card {
            CardHeader(L("Tracking and camera", "识别与相机"), symbol: "camera.viewfinder",
                       subtitle: L("Frames in which each keypoint was found (confidence ≥ 0.5), the skeleton's quality and the floor fit.",
                                   "各关键点被找到（置信度 ≥ 0.5）的帧比例、骨架质量与地面拟合。"))
            VStack(alignment: .leading, spacing: 4) {
                ForEach(0..<min(8, detail.seen.count), id: \.self) { j in
                    let f = Double(detail.seen[j]) / n
                    HStack(spacing: 8) {
                        Text(Self.points[j].text).font(.caption).frame(width: 96, alignment: .leading)
                        GeometryReader { g in
                            ZStack(alignment: .leading) {
                                Capsule().fill(Color.secondary.opacity(0.12))
                                Capsule().fill(f >= 0.9 ? Palette.assay(.openFieldSide) : Color.orange).frame(width: g.size.width * f)
                            }
                        }
                        .frame(height: 7)
                        Text(String(format: "%.0f%%", f * 100)).font(.caption.monospacedDigit()).frame(width: 40, alignment: .trailing)
                    }
                }
            }
            Divider()
            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 3) {
                row(L("All eight points", "八个点齐全"), String(format: "%.1f%%", Double(detail.quality[0]) / n * 100))
                row(L("An optional point missing", "缺少可选点"), String(format: "%.1f%%", Double(detail.quality[1]) / n * 100))
                row(L("Skeleton interpolated", "骨架插值"), String(format: "%.1f%% (%@ %.1f s)", Double(detail.quality[2]) / n * 100,
                                                                   L("longest", "最长"),
                                                                   detail.longestInterpolatedSeconds ?? Double(detail.longestInterpolated) / max(1, detail.fps)))
                row(L("Frame rate", "帧率"), String(format: "%.2f fps · %@", detail.fps, timing))
                row(L("Body length", "体长"), String(format: "%.1f mm%@", detail.calibration.bl,
                                                   detail.calibration.nominalScale ? L(" (nominal)", "（名义值）") : ""))
                row(L("Camera", "相机"), String(format: L("%.0f° field of view, %@", "视场角 %.0f°，%@"), detail.hfov,
                                               detail.cameraHeight > 0 ? String(format: L("%.0f mm high", "高 %.0f mm"), detail.cameraHeight)
                                                                       : L("height not set", "未设高度")))
                row(L("Rules", "规则"), detail.ruleSource + " · " + detail.lifter)
                if detail.humanFrames > 0 {
                    row(L("Frames labelled by a reviewer", "人工标注帧"), "\(detail.humanFrames)")
                }
            }
            .font(.caption)
        }
    }

    private func row(_ k: String, _ v: String) -> some View {
        GridRow {
            Text(k).foregroundStyle(.secondary)
            Text(v).monospacedDigit().textSelection(.enabled)
        }
    }
}
