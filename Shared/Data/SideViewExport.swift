// SideViewExport.swift — the files of the open-field side-view task, in the layout of the stand-alone
// side-view app (so its users' scripts keep working): bouts.csv, frame_labels.csv (with the features
// behind each label), raw14.csv (3D skeleton), time_bins.csv, transitions.csv, plus a few summary
// fields that are not numbers (latency statuses, calibration). Times are zero-based and half-open:
// a bout covers [start_s, end_exclusive_s); end_frame_inclusive is its last frame.

import Foundation

enum SideViewExport {
    /// Non-numeric summary fields (added to the per-analysis summary and the methods export).
    nonisolated static func summaryFields(_ d: SideViewDetail) -> [(String, String, String)] {
        let w = d.window
        func f(_ v: Double?, _ digits: Int = 4) -> String { Exporter.f(v, digits) }
        return [
            ("side_rule_source", d.ruleSource, ""),
            ("side_lifter", d.lifter + " (sha256 " + String(d.lifterSHA256.prefix(12)) + ")", ""),
            ("rear_latency_status", w.rear_latency_status, ""),
            ("grooming_latency_status", w.grooming_latency_status, ""),
            ("body_latency_status", w.body_latency_status, ""),
            ("body_latency_s", f(w.body_latency_s, 3), "s"),
            ("frames_analysed", "\(d.frames)", ""),
            ("fps_fitted", f(d.fps, 4), "fps"),
            ("timing", d.variableTiming == true ? "source_pts" : (d.resampled ? "resampled_constant_rate" : "constant_rate"), ""),
            ("timing_jitter_frames", f(d.timingJitter, 3), "frames"),
            ("longest_frame_s", d.longestFrameSeconds.map { f($0, 4) } ?? "", "s"),
            ("frames_all_8_points", "\(d.quality[0])", ""),
            ("frames_optional_point_missing", "\(d.quality[1])", ""),
            ("frames_interpolated", "\(d.quality[2])", ""),
            ("human_label_frames", "\(d.humanFrames)", ""),
            ("hfov_deg", f(d.hfov, 1), "deg"),
            ("camera_height_mm", d.cameraHeight > 0 ? f(d.cameraHeight, 1) : "", "mm"),
            ("scale", d.calibration.nominalScale ? "nominal" : "camera_height", ""),
            ("floor_fit_k", f(d.calibration.k, 4), ""),
            ("body_length_mm", f(d.calibration.bl, 3), "mm"),
            ("floor_z_mm", f(d.calibration.z0, 3), "mm"),
            ("human_labels_file", d.agreement?.source ?? "", ""),
        ]
    }

    /// Every file of one analysis. `c` (the full computation, from the pose track) adds the frame
    /// tables and the bouts; without it only the files kept in the result are written.
    nonisolated static func files(_ d: SideViewDetail, computation c: SideViewAnalyzer.Computation?, dir: URL, base: String) -> [URL] {
        var urls: [URL] = []
        if let u = Exporter.write(timeBins(d), dir.appendingPathComponent(base + "_side_time_bins.csv")) { urls.append(u) }
        if let u = Exporter.write(transitions(d), dir.appendingPathComponent(base + "_transitions.csv")) { urls.append(u) }
        if let a = d.agreement {
            if let u = Exporter.write(agreement(a), dir.appendingPathComponent(base + "_agreement.csv")) { urls.append(u) }
            if let u = Exporter.write(confusion(a), dir.appendingPathComponent(base + "_confusion.csv")) { urls.append(u) }
        }
        if let c {
            if let u = Exporter.write(bouts(c), dir.appendingPathComponent(base + "_bouts.csv")) { urls.append(u) }
            if let u = writeLarge(dir.appendingPathComponent(base + "_frame_labels.csv"), { frameLabels(c, $0) }) { urls.append(u) }
            if let u = writeLarge(dir.appendingPathComponent(base + "_raw14.csv"), { raw14(c, $0) }) { urls.append(u) }
            if let sp = try? SideSpatial.make(c) {
                if let u = Exporter.write(sp.cellsCSV(id: base), dir.appendingPathComponent(base + "_spatial_cells.csv")) { urls.append(u) }
                if let u = spatialReport(sp, computation: c, title: base, url: dir.appendingPathComponent(base + "_spatial_review.html")) { urls.append(u) }
            }
        }
        return urls
    }

    // MARK: Interactive report

    /// The offline report's template: the app bundle's SideSpatialReport.html (RL_SIDE_REPORT for tests).
    nonisolated static func reportTemplate() -> String? {
        if let path = ProcessInfo.processInfo.environment["RL_SIDE_REPORT"], let t = try? String(contentsOfFile: path, encoding: .utf8) { return t }
        guard let url = Bundle.main.url(forResource: "SideSpatialReport", withExtension: "html") else { return nil }
        return try? String(contentsOf: url, encoding: .utf8)
    }

    /// spatial_review.html: one self-contained page (no network, no video, no file paths) with the 3D
    /// skeleton, the floor maps with their colour settings, and the frame signals, in English or
    /// Chinese. Coordinates are rounded to 0.001 mm. Written in pieces, so long videos need little memory.
    nonisolated static func spatialReport(_ d: SideSpatial, computation c: SideViewAnalyzer.Computation, title: String, url: URL) -> URL? {
        guard let template = reportTemplate() else { return nil }
        let parts = template.components(separatedBy: "/*__RECORDING__*/")
        guard parts.count == 2 else { return nil }
        guard FileManager.default.createFile(atPath: url.path, contents: nil), let h = try? FileHandle(forWritingTo: url) else { return nil }
        defer { try? h.close() }
        var ok = true
        var buffer = ""
        buffer.reserveCapacity(1 << 20)
        func flush() {
            guard ok, !buffer.isEmpty else { buffer = ""; return }
            do { try h.write(contentsOf: Data(buffer.utf8)) } catch { ok = false }
            buffer.removeAll(keepingCapacity: true)
        }
        func put(_ s: String) { buffer += s; if buffer.utf8.count > 900_000 { flush() } }
        func num(_ v: Double?, _ digits: Int) -> String {
            guard let v, v.isFinite else { return "null" }
            return fixed(v, digits)
        }
        let b = d.bounds
        put(parts[0])
        put("const D={\"title\":" + jsonString(title) + ",\"fps\":" + num(d.fps, 6) + ",\"bl\":" + num(d.bl, 6) + ",\"z0\":" + num(d.z0, 6))
        put(",\"nominal\":" + (d.nominal ? "true" : "false") + ",\"pitch\":" + num(d.cameraPitch, 6))
        put(",\"bounds\":[" + [b[0], b[1], b[2], b[3], d.bottom, d.top].map { num($0, 4) }.joined(separator: ",") + "]")
        put(",\"limits\":[" + d.scales.map { num($0, 4) }.joined(separator: ",") + "]")
        put(",\"gaps\":[" + d.gaps.map { "[\($0.before),\($0.after)]" }.joined(separator: ",") + "]")
        if let clock = c.clock, clock.count == d.frames.count + 1 {
            put(",\"clock\":[" + clock.map { fixed($0, 6) }.joined(separator: ",") + "]")
        }
        put(",\"window\":[\(d.window.lowerBound),\(d.window.upperBound)],\"lang\":\"en\",\"support\":[")
        for (j, sig) in d.signals.enumerated() {
            if j > 0 { put(",") }
            put("[" + sig.kind.map { String($0) }.joined(separator: ",") + "]")
        }
        put("]},F=[")
        let lifted = c.lifted
        for i in 0..<d.frames.count {
            let f = lifted.frames[i], s = d.frames[i]
            var row = i > 0 ? ",{" : "{"
            row += "\"l\":\(s.label),\"h\":\(f.human.map { $0.rawValue } ?? -1),\"q\":\(s.quality)"
            row += ",\"s\":" + num(s.speed, 5) + ",\"n\":" + num(s.neck, 5) + ",\"a\":" + num(s.angle, 3) + ",\"p\":["
            row += lifted.xyz[i].map { fixed(Double($0), 3) }.joined(separator: ",")
            row += "]}"
            put(row)
        }
        put("];\n")
        put(parts[1])
        flush()
        return ok ? url : nil
    }

    /// Fixed-point text without trailing zeros (fast: no format strings).
    nonisolated static func fixed(_ v: Double, _ digits: Int) -> String {
        guard v.isFinite else { return "null" }
        let scale = [1.0, 10, 100, 1000, 10_000, 100_000, 1_000_000][max(0, min(6, digits))]
        let m = (abs(v) * scale).rounded()
        guard m < 9e15 else { return String(v) }
        let n = Int64(m), whole = n / Int64(scale), frac = n % Int64(scale)
        var s = (v < 0 && n != 0 ? "-" : "") + String(whole)
        if frac != 0 {
            var f = String(frac)
            f = String(repeating: "0", count: max(0, digits - f.count)) + f
            while f.hasSuffix("0") { f.removeLast() }
            s += "." + f
        }
        return s
    }

    nonisolated static func jsonString(_ s: String) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: [s]), let t = String(data: data, encoding: .utf8) else { return "\"\"" }
        // ["…"] → "…"; also keep the script block closed only by our own tag.
        return String(t.dropFirst().dropLast()).replacingOccurrences(of: "</", with: "<\\/")
    }

    private nonisolated static let labelNames = SideLabel.names

    /// Agreement with the human labels, one row per behavior (frames both scored; accuracy, κ and the
    /// annotated time are in the summary).
    nonisolated static func agreement(_ a: SideAgreement) -> String {
        func f(_ v: Double?, _ d: Int = 4) -> String { Exporter.f(v, d) }
        let fps = max(a.fps, 1e-9)
        var t = Exporter.row(["behavior", "behavior_key", "auto_frames", "human_frames", "both_frames", "auto_s", "human_s",
                              "precision", "recall", "f1", "auto_episodes", "human_episodes"])
        for r in a.rows {
            let name = SideLabel(key: r.key)?.name ?? r.key
            t += Exporter.row([name, r.key, "\(r.autoFrames)", "\(r.humanFrames)", "\(r.both)", f(r.autoSeconds(fps), 3),
                               f(r.humanSeconds(fps), 3), f(r.precision), f(r.recall), f(r.f1), "\(r.autoRuns)", "\(r.humanRuns)"])
        }
        return t
    }

    /// Confusion matrix of every annotated frame: rows = human label, columns = automatic label.
    nonisolated static func confusion(_ a: SideAgreement) -> String {
        var t = Exporter.row(["human \\ automatic"] + labelNames)
        for (i, row) in a.confusion.enumerated() where i < labelNames.count {
            t += Exporter.row([labelNames[i]] + row.map { "\($0)" })
        }
        return t
    }

    /// Every window measure per bin (and the baseline bins before the window, phase = pre).
    nonisolated static func timeBins(_ d: SideViewDetail) -> String {
        let cols = ["bin", "phase", "start_s", "end_exclusive_s", "relative_start_s", "relative_end_s", "observed_s", "scored_s",
                    "unscored_s", "interpolated_s", "rear_s", "rear_pct", "rear_overlapping", "rear_onsets", "rear_onsets_min",
                    "high_neck_rear_s", "grooming_s", "grooming_pct", "grooming_overlapping", "grooming_onsets", "face_s", "body_s",
                    "face_to_body", "body_to_face", "walking_s", "walking_pct", "walking_onsets", "turning_s", "turning_pct",
                    "turning_onsets", "walk_or_turn_pct", "mean_trunk_speed_BLps", "walking_speed_BLps", "mean_abs_turn_degps",
                    "sniffing_residual_s", "immobility_exploratory_s", "rear_latency_s", "rear_latency_status",
                    "grooming_latency_s", "grooming_latency_status"]
        var t = Exporter.row(cols)
        func f(_ v: Double?, _ d: Int = 4) -> String { Exporter.f(v, d) }
        for (i, b) in d.bins.enumerated() {
            t += Exporter.row(["\(i + 1)", b.phase ?? "", f(b.start_s), f(b.end_exclusive_s), f(b.relative_start_s), f(b.relative_end_s),
                               f(b.observed_s), f(b.scored_s), f(b.unscored_s), f(b.interpolated_s), f(b.rear_s), f(b.rear_pct),
                               "\(b.rear_overlapping)", "\(b.rear_onsets)", f(b.rear_onsets_min), f(b.high_neck_rear_s), f(b.grooming_s),
                               f(b.grooming_pct), "\(b.grooming_overlapping)", "\(b.grooming_onsets)", f(b.face_s), f(b.body_s),
                               "\(b.face_to_body)", "\(b.body_to_face)", f(b.walking_s), f(b.walking_pct), "\(b.walking_onsets)",
                               f(b.turning_s), f(b.turning_pct), "\(b.turning_onsets)", f(b.walk_or_turn_pct), f(b.mean_trunk_speed_BLps),
                               f(b.walking_speed_BLps), f(b.mean_abs_turn_degps), f(b.sniffing_residual_s), f(b.immobility_exploratory_s),
                               f(b.rear_latency_s), b.rear_latency_status, f(b.grooming_latency_s), b.grooming_latency_status])
        }
        return t
    }

    /// Transition counts and probabilities (normalised by the source state), diagonal left out.
    nonisolated static func transitions(_ d: SideViewDetail) -> String {
        var t = Exporter.row(["from_label", "to_label", "count", "probability"])
        for i in 0..<min(8, d.transitions.count) {
            for j in 0..<min(8, d.transitions[i].count) where j != i {
                t += Exporter.row([labelNames[i], labelNames[j], "\(d.transitions[i][j])", Exporter.f(d.probability(i, j), 6)])
            }
        }
        return t
    }

    /// Label runs (type label_run) and grooming episodes (face + body together, type grooming_episode).
    nonisolated static func bouts(_ c: SideViewAnalyzer.Computation) -> String {
        let frames = c.lifted.frames, tr = c.report.track
        let time = SideViewReport.Timing(n: c.lifted.n, fps: c.lifted.fps, clock: c.clock)
        var t = Exporter.row(["type", "label", "start_frame", "end_frame_inclusive", "start_s", "end_exclusive_s", "duration_s",
                              "video_start_s", "prev", "next", "onset_observed", "offset_observed", "peak_neck_BL",
                              "interpolated_frames", "human_label_frames"])
        func row(_ r: SideViewReport.Bout, _ type: String) {
            var interp = 0, humans = 0
            for i in r.s..<r.e {
                if frames[i].quality == 2 { interp += 1 }
                if frames[i].human != nil { humans += 1 }
            }
            let label = type == "grooming_episode" ? "Grooming" : labelNames[r.l]
            let unscored = type == "label_run" && r.l == 8
            t += Exporter.row([type, label, "\(r.s)", "\(r.e - 1)", Exporter.f(time.at(r.s), 6), Exporter.f(time.at(r.e), 6),
                               Exporter.f(time.span(r.s, r.e), 6), Exporter.f(SideViewAnalyzer.time(c, r.s), 6),
                               r.prev.map { labelNames[$0] } ?? "", r.next.map { labelNames[$0] } ?? "",
                               r.startKnown && !unscored ? "1" : "0", r.endKnown && !unscored ? "1" : "0",
                               Exporter.f(SideViewReport.peak(frames, r), 6), tr.hasQuality ? "\(interp)" : "", "\(humans)"])
        }
        for r in tr.bouts { row(r, "label_run") }
        for r in tr.episodes { row(r, "grooming_episode") }
        return t
    }

    /// One row per frame: automatic, reviewer and analysed label, quality and the features.
    nonisolated static func frameLabels(_ c: SideViewAnalyzer.Computation, _ emit: (String) -> Void) {
        // Variable timing (1.5.1): time_s from the first frame's timestamp and each frame's duration.
        let timed = c.clock != nil
        emit(Exporter.row(["source_frame", "time_s"] + (timed ? ["frame_duration_s"] : []) + ["video_time_s", "label", "human_label",
                           "analyzed_label", "quality", "speed_BLps", "turn_rate_degps", "neck_h_BL", "head_spine_deg", "rear_full"]))
        let time = SideViewReport.Timing(n: c.lifted.n, fps: c.lifted.fps, clock: c.clock), labels = c.report.track.labels
        var block = ""
        for (i, f) in c.lifted.frames.enumerated() {
            let l = labels[i]
            let full = l == 0 && f.neck.isFinite ? (f.neck > 0.8 ? "1" : "0") : ""
            let clock = [Exporter.f(time.at(i), 6)] + (timed ? [Exporter.f(time.span(i, i + 1), 6)] : [])
            block += Exporter.row(["\(i)"] + clock + [Exporter.f(SideViewAnalyzer.time(c, i), 6), f.auto.name,
                                   f.human?.name ?? "", labelNames[l], "\(f.quality)", Exporter.f(f.speed, 6), Exporter.f(f.turn, 4),
                                   Exporter.f(f.neck, 6), Exporter.f(f.angle, 3), full])
            if i % 512 == 511 { emit(block); block = "" }
        }
        if !block.isEmpty { emit(block) }
    }

    /// The smoothed 3D skeleton: X to the right of the image, Y away from the camera, Z up (mm;
    /// nominal unless the camera height was set).
    nonisolated static func raw14(_ c: SideViewAnalyzer.Computation, _ emit: (String) -> Void) {
        let keys = c.lifter.keys
        let timed = c.clock != nil
        var head = ["source_frame", "time_s"] + (timed ? ["frame_duration_s"] : []) + ["quality"]
        for k in keys { for a in ["x", "y", "z"] { head.append("\(k)_\(a)_mm") } }
        emit(Exporter.row(head))
        let time = SideViewReport.Timing(n: c.lifted.n, fps: c.lifted.fps, clock: c.clock)
        var block = ""
        for i in 0..<c.lifted.n {
            var r = ["\(i)", Exporter.f(time.at(i), 6)] + (timed ? [Exporter.f(time.span(i, i + 1), 6)] : []) + ["\(c.lifted.frames[i].quality)"]
            for v in c.lifted.xyz[i] { r.append(Exporter.f(Double(v), 4)) }
            block += Exporter.row(r)
            if i % 512 == 511 { emit(block); block = "" }
        }
        if !block.isEmpty { emit(block) }
    }

    /// Writes a long table in pieces (UTF-8 with BOM, like the other exports).
    nonisolated static func writeLarge(_ url: URL, _ build: ((String) -> Void) -> Void) -> URL? {
        guard FileManager.default.createFile(atPath: url.path, contents: Data([0xEF, 0xBB, 0xBF])),
              let h = try? FileHandle(forWritingTo: url) else { return nil }
        defer { try? h.close() }
        do { try h.seekToEnd() } catch { return nil }
        var ok = true
        build { text in
            guard ok else { return }
            do { try h.write(contentsOf: Data(text.utf8)) } catch { ok = false }
        }
        return ok ? url : nil
    }

    /// The methods paragraph of the side-view task.
    static func methods(_ s: Session, result: AnalysisResult?) -> String {
        let p = s.params.side
        var t = "RodentLimb — automated analysis methods (\(s.assay.name.en))\n\n"
        t += PoseModelID.sideView.methodsSentence(threshold: s.params.common.keypointThreshold)
        t += String(format: "One mouse per video was filmed from the side with a level camera (horizontal field of view %.0f°; camera height %@). ",
                    p.hfov, p.cameraHeight > 0 ? String(format: "%.0f mm", p.cameraHeight) : "not given, so millimetre values are nominal")
        if let d = result?.side, d.variableTiming == true {
            t += String(format: "The frame timestamps deviated by up to %.1f frames from a constant rate, so every decoded frame was kept with its own timestamp (mean %.2f fps); times, durations, time bins, dwell times and speeds used each frame's actual duration, and only the rule classification ran on the 3D skeleton interpolated linearly onto a uniform time grid with the same number of samples, its labels taken back from the nearest grid time", d.timingJitter, d.fps)
        } else if let d = result?.side, d.resampled {
            t += String(format: "Frames were taken at a constant rate fitted to the video timestamps (the timestamps deviated by up to %.1f frames, so a constant %.2f fps grid was filled from the nearest decoded frame)", d.timingJitter, d.fps)
        } else {
            t += "Frames were taken at a constant rate fitted to the video timestamps"
        }
        t += ". A floor fit related the apparent body length (ear midpoint to tail base, pixels) to the image height of the lower hind paw below the horizon (the middle image row), as the 95th percentile of their ratio (pinball loss over 0.05–4.00 in steps of 0.005). "
        t += "A fully connected network (side8_lifter_v0; inputs: the nose, ears, forepaws and hind paws relative to the tail base, scaled by the floor fit, and the presence of the nose and of each forepaw; three hidden layers of 256 ReLU units) estimated a 14-joint 3D skeleton (nose, ears, neck, five spine points, tail base, four paws); its depth was set in every frame from the floor contact of the hind paws and the tail base (median of three; Gaussian smoothing, σ = 4 frames), every keypoint that was seen was placed back on its image ray at that depth, frames without both ears, both hind paws and the tail base were interpolated, and every coordinate was smoothed with a Gaussian of σ = 1 frame. "
        t += "Body length (BL) was the median summed length of the six spine segments from the neck to the tail base; heights are relative to the median hind-paw height. "
        t += "Each frame received one label by fixed rules (Side8 V1.3.1, no-edge preset): rearing when the lower forepaw was > 0.05 BL above the floor, the neck > 0.45 BL high and the nose > 1 BL from the tail base; while the trunk moved < 0.30 BL/s, body grooming when the nose was < 0.60 BL from the tail base, or < 0.25 BL from a hip point, the tail base or a hind paw, or the head–spine angle exceeded 110°, and face grooming when both forepaws were < 0.30 BL from the nose and the head–spine angle exceeded 80°; otherwise turning when the heading changed faster than 45°/s (over ±0.2 s), walking when the horizontal trunk speed exceeded 0.25 BL/s with hind-paw oscillation above 0.45 BL/s, immobility when the median joint speed was < 0.07 BL/s and the nose moved < 0.2 BL/s, and sniffing (the remaining class) otherwise. "
        t += "Labels were smoothed by a 0.6-s majority vote and runs < 0.5 s were merged into the preceding label; rears were extended by up to 0.25 s while the neck stayed > 0.4 BL; grooming bouts separated by ≤ 1 s of immobility or sniffing were joined, bouts < 1.5 s were dropped, and bouts were extended by up to 1 s while the head stayed bent (> 80°) and the trunk moved < 0.6 BL/s. "
        t += "Rearing episodes count every rearing run in the window, including runs cut by its edges; onsets and latencies require the preceding frame to be scored; complete rears require both neighbouring states to be scored. Face and body grooming next to each other form one grooming episode. Distance is the integral of the horizontal trunk speed over scored, non-interpolated frames (BL). "
        if p.windowStart > 0 || p.windowEnd > 0 {
            t += String(format: "Analysis window: %.1f–%@ s of the video; time bins of %.0f s. ", p.windowStart, p.windowEnd > p.windowStart ? String(format: "%.1f", p.windowEnd) : "end", p.binSize)
        } else {
            t += String(format: "The whole video was analysed in time bins of %.0f s. ", p.binSize)
        }
        if p.excludeInterpolated { t += "Frames with an interpolated skeleton were counted as unscored. " }
        t += "Automatically labelled runs were reviewed on video and relabeled where necessary (\(s.eventOverrides?.count ?? 0) edits). "
        if let a = result?.side?.agreement, a.annotatedFrames > 0 {
            t += String(format: "Human labels (%@) were imported for %.1f s of the video and replaced the automatic labels in all measures; over the %.1f s scored by both, frame-by-frame agreement with the automatic labels was %@ (Cohen's κ = %@; per-behavior precision, recall and F1 in the agreement table). ",
                        a.source, a.annotatedSeconds, a.comparedSeconds,
                        a.accuracy.map { String(format: "%.1f%%", $0 * 100) } ?? "n/a", a.kappa.map { String(format: "%.2f", $0) } ?? "n/a")
        } else {
            t += "The rule labels were checked by eye on side-view videos; they have not been validated against human scoring in this version. "
        }
        t += "\n"
        t += "\nReferences\n" + Exporter.references(.openFieldSide).joined(separator: "\n") + "\n"
        return t
    }
}
