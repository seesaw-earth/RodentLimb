// SideViewTests.swift — the open-field side-view task (1.5): the reference recording of the
// stand-alone side-view app gives exactly its 43 label runs and measures through RodentLimb's track,
// reviewer edits, pose.bin with the ears, irregular timestamps, a track without ears, and exports.
// Fixtures: tools/tests/fixtures/side8_reference_pose.csv (Side8 pose of the reference video, 1,801
// frames) and side8_reference_bouts.csv (its label runs from the original Python pipeline).

import Foundation

/// A RodentLimb track (7 stored keypoints + ears as extras) from a Side8 pose CSV.
func sideTrack(csv path: String, dropEvery: Int = 0) throws -> PoseTrack {
    let text = try String(contentsOfFile: path, encoding: .utf8)
    let lines = text.split(whereSeparator: { $0 == "\n" || $0 == "\r\n" })
    let head = lines[0].split(separator: ",", omittingEmptySubsequences: false).map(String.init)
    func col(_ name: String) -> Int { head.firstIndex(of: name)! }
    var t = PoseTrack(width: 1920, height: 1080, fps: 30, duration: 0, modelName: PoseModelID.sideView.rawValue, modelVersion: "test")
    t.setExtras(["ear_left", "ear_right"])
    let kp: [(String, Kp?)] = [("nose", .nose), ("ear_left", nil), ("ear_right", nil), ("front_paw_left", .lf), ("front_paw_right", .rf),
                               ("back_paw_left", .lh), ("back_paw_right", .rh), ("tail_base", .tail)]
    var i = -1
    for (row, line) in lines.dropFirst().enumerated() {
        // A variable-frame-rate recording: every `dropEvery`-th frame was never recorded.
        if dropEvery > 0 && row % dropEvery == dropEvery - 1 { continue }
        i += 1
        let f = line.split(separator: ",", omittingEmptySubsequences: false)
        let time = Double(f[col("time_s")])!
        t.times.append(time)
        t.boxConfidence.append(Float(Double(f[col("box_conf")]) ?? 0))
        var ex = [Float](repeating: -1, count: 2), ey = ex, ec = [Float](repeating: 0, count: 2)
        for k in Kp.allCases { t.x[k.rawValue].append(-1); t.y[k.rawValue].append(-1); t.c[k.rawValue].append(0) }
        for (j, (name, stored)) in kp.enumerated() {
            guard let x = Double(f[col(name + "_x")]), let y = Double(f[col(name + "_y")]),
                  let c = Double(f[col(name + "_conf")]), c > 0 else { continue }
            if let k = stored {
                t.x[k.rawValue][i] = Float(x); t.y[k.rawValue][i] = Float(y); t.c[k.rawValue][i] = Float(c)
            } else {
                ex[j - 1] = Float(x); ey[j - 1] = Float(y); ec[j - 1] = Float(c)
            }
        }
        t.appendExtras(x: ex, y: ey, c: ec)
    }
    t.duration = (t.times.last ?? 0) + 1.0 / 30
    t.sanitize()
    return t
}

func testSideView() throws {
    print("\nOpen field, side view")
    let env = ProcessInfo.processInfo.environment
    guard let fixtures = env["RL_SIDE_FIXTURES"] else { check(false, "RL_SIDE_FIXTURES set by run_core_tests.sh"); return }
    let track = try sideTrack(csv: fixtures + "/side8_reference_pose.csv")
    check(track.frameCount == 1801 && track.extraNames == ["ear_left", "ear_right"], "reference track: 1,801 frames with both ears as extras")

    // pose.bin keeps the ears; a track without extras is written exactly as before.
    let bin = try PoseStorage.encode(track)
    let back = try PoseStorage.decode(bin)
    check(back.extraNames == track.extraNames && back.ex! == track.ex! && back.ec! == track.ec! && back.x == track.x,
          "pose.bin round trip keeps the extra keypoints")
    var plain = track
    plain.setExtras([])
    let plainBin = try PoseStorage.encode(plain)
    let plainBack = try PoseStorage.decode(plainBin)
    check(!String(decoding: plainBin.prefix(400), as: UTF8.self).contains("extraNames") && plainBack.extraNames == nil,
          "a track without extras has no extras key in pose.bin")

    let params = SideViewParams()
    let c = try SideViewAnalyzer.compute(track: track, params: params, overrides: [:])
    check(!c.resampled && c.clock == nil && c.jitter < 0.25 && c.lifted.n == 1801, "constant frame rate: the track's own frames are analysed")
    // The label runs of the original pipeline, frame for frame.
    let ref = try String(contentsOfFile: fixtures + "/side8_reference_bouts.csv", encoding: .utf8)
        .split(whereSeparator: { $0 == "\n" || $0 == "\r\n" }).dropFirst().map { $0.split(separator: ",", omittingEmptySubsequences: false) }
    let runs = c.report.track.bouts
    var same = runs.count == ref.count
    if same {
        for (r, row) in zip(runs, ref) where SideLabel.names[r.l] != String(row[1]) || r.s != Int(row[3])! || r.e != Int(row[4])! + 1 { same = false }
    }
    check(same, "43 label runs identical to the original pipeline (label, first and last frame)")
    let w = c.report.window
    check(String(format: "%.2f", w.rear_s) == "19.63" && w.rear_overlapping == 12 && c.report.extras.turn_rear_turn == 5
          && c.report.extras.complete_rears == 10,
          "rearing: 19.63 s, 12 episodes, 10 complete, 5 turn–rear–turn (as the original)")
    let q = c.lifted.frames.reduce(into: [0, 0, 0]) { $0[$1.quality] += 1 }
    check(q == [1791, 7, 3], "quality: 1,791 frames with all 8 points, 7 with an optional point missing, 3 interpolated")

    let r = SideViewAnalyzer.run(track: track, params: params, overrides: [:])
    check(r.metric("rear_s")?.value.map { String(format: "%.2f", $0) } == "19.63" && r.side?.frames == 1801
          && r.behavior?.events.count == 43 && r.notes.allSatisfy { $0.level != .error },
          "result: measures, 43 reviewable events, no error")
    check(r.metrics.filter(\.highlight).map(\.key) == ["rear_overlapping", "rear_s", "grooming_s"], "three highlighted measures for lists")
    let dist = r.metric("distance_BL")?.value ?? 0
    check(abs(dist - 51.4825) < 0.01, "distance 51.48 BL (as the original)")

    // A reviewer edit relabels a whole automatic run and survives re-analysis.
    guard let walk = r.behavior?.events.first(where: { $0.auto == SideLabel.walking.key }) else { check(false, "a walking event"); return }
    let edited = SideViewAnalyzer.run(track: track, params: params, overrides: [walk.id: SideLabel.faceGrooming.key])
    let e = edited.behavior?.events.first { $0.id == walk.id }
    check(e?.edited == true && e?.label == SideLabel.faceGrooming.key && (edited.metric("face_s")?.value ?? 0) > 0
          && (edited.metric("walking_s")?.value ?? 0) < (r.metric("walking_s")?.value ?? 0) && edited.side?.humanFrames ?? 0 > 0,
          "relabelled run counts as face grooming, walking time drops")
    let ignored = SideViewAnalyzer.run(track: track, params: params, overrides: [walk.id: EventClass.ignore.key])
    check((ignored.metric("unscored_s")?.value ?? 0) > 0 && ignored.behavior?.events.first { $0.id == walk.id }?.counted == false,
          "“ignore” makes the run unscored and uncounted")

    // Window and bins.
    var wp = params
    wp.windowStart = 10; wp.windowEnd = 40; wp.binSize = 10
    let wr = SideViewAnalyzer.run(track: track, params: wp, overrides: [:])
    check(wr.metric("window_s")?.value.map { abs($0 - 30) < 0.05 } == true && wr.side?.baseline != nil
          && wr.behavior?.bins.first?.values.count == 3 && (wr.side?.bins.filter { $0.phase == "pre" }.count ?? 0) >= 1,
          "window 10–40 s: 30 s analysed, baseline (pre bins) before it, three 10-s bins")

    try testSideVariableTiming(fixtures: fixtures, params: params)

    // A video tracked with a bottom-view model (no ears).
    var noEars = track
    noEars.setExtras([])
    noEars.modelName = PoseModelID.visibleFP16.rawValue
    let nr = SideViewAnalyzer.run(track: noEars, params: params, overrides: [:])
    check(nr.notes.first?.level == .error && nr.notes.first?.text.en.contains("side-view model") == true && nr.side == nil,
          "a track without ears gives an error asking to re-track with the side-view model")

    // Exports.
    let dir = tempDir("side-export")
    let files = SideViewExport.files(r.side!, computation: c, dir: dir, base: "m1_OFS")
    let names = Set(files.map(\.lastPathComponent))
    check(names == ["m1_OFS_side_time_bins.csv", "m1_OFS_transitions.csv", "m1_OFS_bouts.csv", "m1_OFS_frame_labels.csv", "m1_OFS_raw14.csv",
                    "m1_OFS_spatial_cells.csv", "m1_OFS_spatial_review.html"],
          "export files: time bins, transitions, bouts, frame labels, 3D skeleton, spatial cells, offline report")
    let html = try String(contentsOf: dir.appendingPathComponent("m1_OFS_spatial_review.html"), encoding: .utf8)
    if let keep = ProcessInfo.processInfo.environment["RL_SIDE_ARTIFACTS"] {
        try? FileManager.default.createDirectory(atPath: keep, withIntermediateDirectories: true)
        try? html.write(toFile: keep + "/spatial_review.html", atomically: true, encoding: .utf8)
    }
    check(html.contains("\"gaps\":[[1202,1204],[1581,1583],[1590,1592]]") && html.components(separatedBy: "{\"l\":").count - 1 == 1801
          && !html.contains("/*__RECORDING__*/") && html.hasPrefix("<!doctype html>") && !html.contains("http://") && !html.contains("https://"),
          "offline report: 1,801 frames, the three bridges, no network address")
    check(SideViewExport.fixed(-0.0004, 3) == "0" && SideViewExport.fixed(12.3456, 3) == "12.346" && SideViewExport.fixed(-2.5, 3) == "-2.5"
          && SideViewExport.fixed(7, 3) == "7", "fixed-point numbers of the report")
    let occ = r.side?.occupancy
    let rearingMapped = SideSpatial.Slice(try SideSpatial.make(c).frames, filter: 0).indices.count
    let rearCells = occ?.cells.filter { $0.l == 0 }.reduce(0) { $0 + $1.n } ?? 0
    check(occ?.frames == 1798 && occ?.grid(filter: -1, size: 0.25).count == 139 && rearCells == rearingMapped && rearingMapped == 587
          && abs((occ?.grid(filter: -1, size: 1).values.reduce(0) { $0 + $1.t } ?? 0) - (occ?.seconds ?? -1)) < 1e-9
          && abs((occ?.seconds ?? 0) - 1798 / c.lifted.fps) < 1e-6,
          "occupancy kept with the result: 1,798 frames in 139 cells; 587 mapped rearing frames (2 interpolated left out); coarser cells keep every frame")
    let fl = try String(contentsOf: dir.appendingPathComponent("m1_OFS_frame_labels.csv"), encoding: .utf8)
    let raw = try String(contentsOf: dir.appendingPathComponent("m1_OFS_raw14.csv"), encoding: .utf8)
    let rawHead = raw.split(separator: "\n").first ?? ""
    check(fl.split(separator: "\n").count == 1802 && raw.split(separator: "\n").count == 1802
          && rawHead.split(separator: ",").count == 3 + 42 && rawHead.contains("tail_base_z_mm"),
          "frame labels and raw14: header + 1,801 rows; 14 joints × xyz")
    let bouts = try String(contentsOf: dir.appendingPathComponent("m1_OFS_bouts.csv"), encoding: .utf8)
    check(bouts.split(separator: "\n").count == 1 + 43 + 0, "bouts: 43 label runs, no grooming episode in the reference")
    var s = Session(assay: .openFieldSide, subject: "m1", group: "", notes: "", videoFile: "v.mp4", originalName: "v.mp4")
    s.params = AssayParams.defaults(for: .openFieldSide)
    let m = Exporter.methods(s, result: r)
    check(m.contains("Side8 V1.3.1") && m.contains("SideViewPose8") && m.contains("side8_lifter_v0") && m.contains("Lever C."),
          "methods paragraph: model, lifter, rules and references")
    let urls = Exporter.sessionFiles(s, result: r, track: track, skeletonURL: nil, includePose: false, includeVideo: false)
    check(urls.contains { $0.lastPathComponent.hasSuffix("_raw14.csv") } && urls.contains { $0.lastPathComponent.hasSuffix("_events.csv") },
          "single-analysis export includes the side-view files and the shared event table")

    // Models: the side view always uses its own model; the others never offer it.
    check(PoseModelID.choices(for: .openFieldSide) == [.sideView] && !PoseModelID.choices(for: .grooming).contains(.sideView)
          && PoseModelID.defaultChoice(for: .openFieldSide) == .sideView && PoseModelID.sideView.isAvailable
          && PoseModelID(modelName: "SideViewPose8_960") == .sideView && PoseModelID.sideView.fixedBoxThreshold == 0.05,
          "side-view model: offered only for the side-view task, threshold 0.05")
    check(PoseModelID.sideView.extraKeypoints.map(\.name) == ["ear_left", "ear_right"]
          && PoseModelID.sideView.keypointMap == [3, 5, 4, 6, 7, 0, nil], "side-view model: stored keypoints and ears")
    check(ParameterPresets.presets(for: .openFieldSide).count == 3, "three side-view presets, no keypoint presets")

    try testSideHumanLabels(track: track, computation: c, result: r)
    try testSideSpatial(track: track, computation: c)
    try testSideGroups(track: track)
}

/// The spatial views (1.5.0): same numbers as the stand-alone app's spatial study on the reference
/// video (Tests/spatial_example.js and a dump of its intermediate values).
func testSideSpatial(track: PoseTrack, computation c: SideViewAnalyzer.Computation) throws {
    print("\nOpen field, side view: spatial views")
    let d = try SideSpatial.make(c)
    check(d.frames.count == 1801 && d.all.indices.count == 1798 && d.all.cells.count == 139 && d.all.cells.values.map(\.count).max() == 92
          && abs(d.all.maxSeconds - 92 / c.lifted.fps) < 1e-9,
          "1,798 mapped frames in 139 cells of 0.25 BL (densest cell 92 frames), as the original")
    check(d.gaps == [.init(before: 1202, after: 1204), .init(before: 1581, after: 1583), .init(before: 1590, after: 1592)],
          "three short bridges: frames 1202–1204, 1581–1583, 1590–1592")
    let support = d.signals.map { s in s.kind.filter { $0 == 1 }.count }
    check(support == [3, 10, 3, 3, 3] && d.signals.allSatisfy { !$0.kind.contains(2) },
          "curve support: 3 neck, 10 left-forepaw, 3 speed, 3 angle, 3 right-forepaw estimates; none left without support")
    check(abs(d.cameraPitch - 13.954140185655438) < 1e-9 && d.bounds == [-250, 250, 200, 550]
          && d.top == 98.10772705078125 && d.bottom == -13.874689102172852 && d.mapBounds == [-13, 13, 21, 33]
          && d.scales == [1.5, 1.5, 4, 180],
          "camera pitch, floor limits, height range, map limits and curve scales as the original")
    let f = d.frames[100]
    check(abs(f.x - -1.3762650344217167) < 1e-12 && abs(f.y - 6.213911916335811) < 1e-12, "trunk position of frame 100 (BL)")
    let key = SideSpatial.cell(d.frames[1000], size: 0.25)
    let v = d.all.cells[key]
    check(key == .init(x: -1, y: 24) && v?.count == 7 && v?.speeds == 7 && abs((v?.mean ?? 0) - 7.8767960187248995 / 7) < 1e-9 && v?.first == 998,
          "cell of frame 1000: 7 frames, mean speed from 7 values, first entered at frame 998")
    let csv = d.cellsCSV(id: "video_3")
    let rows = csv.split(separator: "\n")
    check(rows.first == "recording_id,analyzed_label,x_min_BL,x_max_BL,y_min_BL,y_max_BL,frames,dwell_s,speed_frames,mean_speed_BLps,first_frame"
          && rows.dropFirst().reduce(0) { $0 + (Int($1.split(separator: ",")[6]) ?? 0) } == 1798,
          "spatial_cells.csv: original header; frames per behavior sum to the 1,798 mapped frames")
    let half = SideSpatial.Slice(d.frames, filter: -1, cellSize: 0.5)
    check(half.indices.count == 1798 && half.cells.values.reduce(0) { $0 + $1.count } == 1798 && half.cells.count < 139,
          "coarser cells keep every frame")
    let windowed = SideSpatial.Slice(d.frames, filter: -1, frames: 0..<900)
    check(windowed.indices.allSatisfy { $0 < 900 } && windowed.indices.count < 1798, "maps of a frame range (analysis window)")
    try testHeatmaps(d)
    // The lift is cached: a second computation with other bins reuses it.
    var p = SideViewParams()
    p.binSize = 30
    let t0 = Date()
    let again = try SideViewAnalyzer.compute(track: track, params: p, overrides: [:])
    check(again.lifted.xyz == c.lifted.xyz && Date().timeIntervalSince(t0) < 2, "the 3D lift is reused when only the report changes")
}

/// Human labels: the import formats, resolution onto the track, agreement and their effect on the measures.
func testSideHumanLabels(track: PoseTrack, computation c: SideViewAnalyzer.Computation, result r: AnalysisResult) throws {
    print("\nOpen field, side view: human labels")
    // Formats.
    let f1 = try SideAnnotations.parse("frame_idx,label\n0,Rearing\n1,Rearing\n2,Walking\n5,walk\n", source: "a.csv")
    check(f1.unit == .frames && f1.spans == [.init(start: 0, end: 2, label: 0), .init(start: 2, end: 3, label: 4), .init(start: 5, end: 6, label: 4)],
          "frame_idx,label: sparse frames as runs (synonym ‘walk’)")
    let f2 = try SideAnnotations.parse("\u{FEFF}source_frame,time_s,label,human_label\n0,0,Walking,\n1,0.03,Walking,面部理毛\n", source: "b.csv")
    check(f2.spans == [.init(start: 1, end: 2, label: SideLabel.faceGrooming.rawValue)], "source_frame,human_label: only the human column, Chinese names")
    var refused = false
    do { _ = try SideAnnotations.parse("source_frame,label\n0,Walking\n", source: "c.csv") } catch SideAnnotations.ParseError.automatic { refused = true }
    check(refused, "automatic labels (source_frame,label) are refused")
    refused = false
    do { _ = try SideAnnotations.parse("start_s,end_s,label\n0,1,Grooming\n", source: "d.csv") } catch SideAnnotations.ParseError.ambiguousGrooming { refused = true }
    check(refused, "generic ‘grooming’ is refused (face and body are separate)")
    var unknown: [String] = []
    do { _ = try SideAnnotations.parse("start_s,end_s,label\n0,1,Jumping\n1,2,Rearing\n", source: "e.csv") } catch SideAnnotations.ParseError.unknown(let u) { unknown = u }
    check(unknown == ["Jumping"], "unknown behavior names are listed")
    let boris = "Observation id\tMedia file\tTotal length\tFPS\tSubject\tBehavior\tBehavioral category\tModifiers\tBehavior type\tStart (s)\tStop (s)\tDuration (s)\n"
        + "obs1\tv.mp4\t60\t30\tm1\tsupported rearing\t\t\tSTATE\t1.000\t2.500\t1.500\n"
        + "obs1\tv.mp4\t60\t30\tm1\tface grooming\t\t\tSTATE\t3.0\t4.0\t1.0\n"
        + "obs1\tv.mp4\t60\t30\tm1\tRearing\t\t\tPOINT\t5.0\tNA\t\n"
    let fb = try SideAnnotations.parse(boris, source: "boris.tsv")
    check(fb.unit == .seconds && fb.spans.count == 2 && fb.spans[0] == .init(start: 1, end: 2.5, label: 0), "BORIS aggregated events (TSV); point events skipped")
    let tab = "Observation id,obs1\nMedia file(s)\n\nTime,Media file path,Total length,FPS,Subject,Behavior,Behavioral category,Comment,Status\n"
        + "1.0,v.mp4,60,30,,Walking,,,START\n2.0,v.mp4,60,30,,Walking,,,STOP\n2.0,v.mp4,60,30,,\"Turning\",,,START\n3.5,v.mp4,60,30,,Turning,,,STOP\n"
    let ft = try SideAnnotations.parse(tab, source: "tab.csv")
    check(ft.spans == [.init(start: 1, end: 2, label: 4), .init(start: 2, end: 3.5, label: 3)], "BORIS tabular events after its header block (START/STOP pairs)")

    // Resolution: half-open in time; overlapping different labels are conflicts.
    let times = (0..<10).map { Double($0) / 10 }
    let res = SideAnnotations(source: "x", importedAt: Date(), unit: .seconds,
                              spans: [.init(start: 0.1, end: 0.3, label: 0), .init(start: 0.15, end: 0.5, label: 4), .init(start: 5, end: 6, label: 4)])
        .resolve(times: times, offset: 0)
    check(res.labels == [-1, 0, -1, 4, 4, -1, -1, -1, -1, -1] && res.conflicts == 1 && res.unmatched == 1,
          "intervals resolve on frame times [start, stop); a frame with two labels is left out; spans outside the video counted")

    // The automatic labels as human labels: perfect agreement, same measures.
    let autos = c.lifted.frames.map(\.auto)
    var csv = "frame_idx,label\n"
    for (i, l) in autos.enumerated() where i < 900 { csv += "\(i),\(l.name)\n" }
    var p = SideViewParams()
    p.annotations = try SideAnnotations.parse(csv, source: "copy.csv")
    let same = SideViewAnalyzer.run(track: track, params: p, overrides: [:])
    let a = same.side?.agreement
    check(a?.annotatedFrames == 900 && a?.accuracy == 1 && a?.kappa.map { abs($0 - 1) < 1e-12 } == true
          && a?.rows.allSatisfy { $0.f1 == 1 && $0.autoRuns == $0.humanRuns } == true
          && same.metric("rear_s")?.value == r.metric("rear_s")?.value,
          "automatic labels imported as human labels: accuracy 100%, κ = 1, measures unchanged")
    check(same.metrics.contains { $0.key == "agreement_kappa" && $0.group?.en == "Agreement with human labels" }
          && same.notes.contains { $0.text.en.contains("Human labels from copy.csv") }, "agreement measures and note")

    // A person who scored everything as walking: the measures follow the person; agreement drops.
    var walk = "frame_idx,label\n"
    for i in 0..<c.lifted.n { walk += "\(i),Walking\n" }
    p.annotations = try SideAnnotations.parse(walk, source: "walk.csv")
    let w = SideViewAnalyzer.run(track: track, params: p, overrides: [:])
    let wa = w.side!.agreement!
    let walkingShare = Double(autos.filter { $0 == .walking }.count) / Double(wa.comparedFrames)
    check(w.metric("rear_s")?.value == 0 && (w.metric("walking_s")?.value ?? 0) > 50 && abs((wa.accuracy ?? 0) - walkingShare) < 1e-12
          && abs(wa.kappa ?? 1) < 1e-12 && wa.rows.first { $0.key == "rearing" }?.recall == nil,
          "human labels replace the automatic ones in the measures; κ = 0 when the person uses one label")
    // Reviewer edits still win over imported labels.
    guard let firstRun = w.behavior?.events.first(where: { $0.auto == SideLabel.rearing.key }) else { check(false, "a rearing event"); return }
    let edited = SideViewAnalyzer.run(track: track, params: p, overrides: [firstRun.id: SideLabel.faceGrooming.key])
    check((edited.metric("face_s")?.value ?? 0) > 0, "a reviewer edit of an event overrides the imported label")

    // Exports and parameters.
    let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("rl-side-agree-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let files = Set(SideViewExport.files(same.side!, computation: nil, dir: dir, base: "m1").map(\.lastPathComponent))
    let conf = try String(contentsOf: dir.appendingPathComponent("m1_confusion.csv"), encoding: .utf8)
    check(files.contains("m1_agreement.csv") && files.contains("m1_confusion.csv") && conf.split(separator: "\n").count == 10,
          "agreement and 9 × 9 confusion tables exported")
    var mine = AssayParams.defaults(for: .openFieldSide), other = mine
    mine.side.annotations = p.annotations
    other.side.hfov = 70
    other.keepPerAnimal(from: mine)
    let coded = try JSONDecoder().decode(AssayParams.self, from: JSONEncoder().encode(other))
    check(other.side.annotations == p.annotations && other.side.hfov == 70 && coded.side.annotations == p.annotations,
          "human labels stay with their video when parameters are applied to others; saved with the parameters")
    var s = Session(assay: .openFieldSide, subject: "m1", group: "", notes: "", videoFile: "v.mp4", originalName: "v.mp4")
    s.params = AssayParams.defaults(for: .openFieldSide)
    check(Exporter.methods(s, result: same).contains("Human labels (copy.csv) were imported"), "methods mention the human labels and agreement")
}


/// Heatmap styles: palettes, colour ranges, units, smoothing and pixels.
func testHeatmaps(_ d: SideSpatial) throws {
    print("\nHeatmaps")
    let v0 = HeatColors.color(.viridis, 0), v1 = HeatColors.color(.viridis, 1)
    check(abs(v0.r - 0x44 / 255.0) < 1e-9 && abs(v0.b - 0x54 / 255.0) < 1e-9 && abs(v1.g - 0xE7 / 255.0) < 1e-9
          && HeatColors.color(.viridis, 1, reversed: true) == v0, "viridis end points; reversed palette")
    let mid = HeatColors.diverging(.puor, 0)
    check(abs(mid.r - 0xF7 / 255.0) < 1e-9 && abs(mid.g - 0xF7 / 255.0) < 1e-9, "diverging palettes are light at zero")
    var style = HeatmapStyle()
    let values = (1...100).map(Double.init)
    check(HeatRange.sequential(values, style: style, manual: style.dwellRange) == HeatRange(lo: 0, hi: 100, clipped: false), "range 0 to maximum")
    style.range = .p95
    let p95 = HeatRange.sequential(values, style: style, manual: style.dwellRange)
    check(abs(p95.hi - 95.05) < 1e-9 && p95.clipped, "range to the 95th percentile clips the top values")
    style.range = .manual
    style.dwellRange = .init(min: 10, max: 50)
    let man = HeatRange.sequential(values, style: style, manual: style.dwellRange)
    check(man.lo == 10 && man.hi == 50 && man.clipped && man.position(30, scale: .linear) == 0.5 && man.position(80, scale: .linear) == 1,
          "fixed range: values above the top get the top colour")
    style.scale = .log
    style.range = .auto
    let lg = HeatRange.sequential([0.01, 1, 100], style: style, manual: style.dwellRange)
    check(abs(lg.position(1, scale: .log) - 0.5) < 1e-3 && abs(lg.value(at: 0.5, scale: .log) - 1) < 1e-2, "log scale")
    style.scale = .linear
    let dv = HeatRange.diverging([-3, 1, 2], style: style)
    check(dv.lo == -3 && dv.hi == 3, "difference maps are centred on zero")
    // Units and smoothing on the reference video.
    var s = HeatmapStyle()
    let b = d.mapBounds(cellSize: 0.25)
    let secs = SideMapLayer.make(d.all, metric: .dwell, style: s, fps: d.fps, bounds: b)
    let total = zip(secs.values, secs.mask).filter { $0.1 }.reduce(0) { $0 + $1.0 }
    check(abs(total - 1798 / d.fps) < 1e-9 && secs.mask.filter { $0 }.count == 139 && secs.unit == "s", "dwell map: 139 cells, seconds sum to the mapped time")
    s.dwellUnit = .percent
    let pct = SideMapLayer.make(d.all, metric: .dwell, style: s, fps: d.fps, bounds: b)
    check(abs(zip(pct.values, pct.mask).filter { $0.1 }.reduce(0) { $0 + $1.0 } - 100) < 1e-9, "dwell in % of mapped time sums to 100")
    s.render = .smooth
    let sm = SideMapLayer.make(d.all, metric: .dwell, style: s, fps: d.fps, bounds: b)
    let smTotal = zip(sm.values, sm.mask).filter { $0.1 }.reduce(0) { $0 + $1.0 }
    check(smTotal > 97 && smTotal <= 100.000001 && sm.mask.filter { $0 }.count > 139, "smoothed dwell keeps (almost) all of its mass")
    let speed = SideMapLayer.make(d.all, metric: .speed, style: s, fps: d.fps, bounds: b)
    let maxMean = d.all.cells.values.compactMap(\.mean).max() ?? 0
    check(zip(speed.values, speed.mask).filter { $0.1 }.allSatisfy { $0.0 >= 0 && $0.0 <= maxMean + 1e-9 }, "smoothed mean speed stays within the cell means")
    s.render = .cells
    let px = secs.pixels(style: s, pixelsPerCell: 8)
    check(px.width == secs.width * 8 && px.height == secs.height * 8 && px.bytes.count == px.width * px.height * 4
          && px.bytes.enumerated().filter { $0.offset % 4 == 3 && $0.element == 255 }.count == 139 * 49,
          "cell pixels: 8 × 8 per cell with a 1-pixel gap, empty cells transparent")
    var st = HeatmapStyle()
    st.palette = .magma; st.range = .manual; st.speedRange = .init(min: 0.2, max: 3); st.cellSize = 0.5
    check(HeatmapStyle(stored: st.stored) == st && HeatmapStyle(stored: "{\"palette\":\"nope\",\"cellSize\":0.3}") == HeatmapStyle(),
          "style is stored as JSON; unknown values fall back to the defaults")
}

/// Frames that are not evenly spaced (1.5.1): every decoded frame kept with its own timestamp,
/// durations from the timestamps, classification on a uniform grid. Expected numbers from the
/// 1.5.1 engine (node js/vfr_dump.js on the reference with every 23rd frame missing).
func testSideVariableTiming(fixtures: String, params base: SideViewParams) throws {
    print("\nOpen field, side view: variable timing (1.5.1)")
    var params = base
    params.binSize = 10
    let exp = try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: fixtures + "/side8_vfr_drop23_expected.json"))) as! [String: Any]
    func num(_ o: Any?) -> Double? { (o as? NSNumber)?.doubleValue }
    func close(_ a: Double?, _ b: Double?, _ tol: Double = 1e-9) -> Bool {
        guard let a, let b else { return a == nil && b == nil }
        return abs(a - b) <= tol * max(1, abs(a), abs(b))
    }
    let vfr = try sideTrack(csv: fixtures + "/side8_reference_pose.csv", dropEvery: 23)
    let c = try SideViewAnalyzer.compute(track: vfr, params: params, overrides: [:])
    let w = exp["window"] as! [String: Any]
    check(c.clock != nil && c.lifted.n == 1723 && c.lifted.n == exp["n"] as? Int && close(c.lifted.fps, num(exp["fps"]))
          && close(c.clock?.last, num(exp["end"]), 1e-12),
          "timestamps up to 1 frame off: all 1,723 decoded frames kept, mean rate and end time as 1.5.1")
    let labels = (0..<9).map { l in c.report.track.labels.filter { $0 == l }.count }
    check(labels == (exp["labels"] as! [Int]), "frame labels per behavior as 1.5.1: \(labels)")
    let rw = c.report.window
    check(close(rw.scored_s, num(w["scored_s"])) && close(rw.rear_s, num(w["rear_s"])) && rw.rear_onsets == w["rear_onsets"] as? Int
          && close(rw.walking_s, num(w["walking_s"])) && close(rw.turning_s, num(w["turning_s"])) && close(rw.grooming_s, num(w["grooming_s"]))
          && close(rw.mean_trunk_speed_BLps, num(w["mean_trunk_speed_BLps"])) && close(rw.walking_speed_BLps, num(w["walking_speed_BLps"]))
          && close(rw.observed_s, num(w["observed_s"])) && close(c.report.extras.median_complete_rear_s, num(exp["median_complete_rear_s"])),
          String(format: "measures from the frames' durations as 1.5.1 (rearing %.3f s, walking %.3f s)", rw.rear_s, rw.walking_s))
    let bins = exp["bins"] as! [[Double]]
    check(c.report.bins.count == bins.count && zip(c.report.bins, bins).allSatisfy { b, e in
        close(b.start_s, e[0]) && close(b.end_exclusive_s, e[1]) && close(b.rear_s, e[2]) && close(b.walking_s, e[3]) },
          "time bins end at the frame boundary nearest to each 10 s, as 1.5.1")
    let d = SideViewReport.distance(c.lifted.frames, labels: c.report.track.labels, fps: c.lifted.fps, clock: c.clock, from: 0, to: c.lifted.n)
    check(close(d.bl, num(exp["distance"])) && close(d.seconds, num(exp["distance_s"]) ?? -1), "distance integrates speed × frame duration")
    let sp = exp["spatial"] as! [String: Any], cell = sp["cell1000"] as! [String: Any]
    let s = try SideSpatial.make(c)
    let key = SideSpatial.cell(s.frames[1000], size: 0.25)
    let v = s.all.cells[key]
    check(s.all.indices.count == sp["usable"] as? Int && s.all.cells.count == sp["cells"] as? Int && close(s.all.seconds, num(sp["seconds"]))
          && close(s.all.maxSeconds, num(sp["maxSeconds"])) && [key.x, key.y] == (cell["key"] as? [Int]) && v?.count == cell["n"] as? Int
          && close(v?.seconds, num(cell["t"])) && close(v?.mean, num(cell["mean"])) && v?.first == cell["first"] as? Int,
          "spatial: dwell in seconds from frame durations, time-weighted speed, as 1.5.1")
    let reportURL = FileManager.default.temporaryDirectory.appendingPathComponent("vfr_spatial_review.html")
    _ = SideViewExport.spatialReport(s, computation: c, title: "vfr", url: reportURL)
    let html = (try? String(contentsOf: reportURL, encoding: .utf8)) ?? ""
    check(html.contains("\"clock\":[0,") && html.components(separatedBy: "{\"l\":").count - 1 == 1723, "offline report carries the frame times")
    if let keep = ProcessInfo.processInfo.environment["RL_SIDE_ARTIFACTS"] {
        try? html.write(toFile: keep + "/vfr_spatial_review.html", atomically: true, encoding: .utf8)
    }
    let gaps = (sp["gaps"] as! [[Int]]).map { SideSpatial.ShortGap(before: $0[0], after: $0[1]) }
    check(s.gaps == gaps, "short bridges judged by the missing seconds: \(s.gaps.map { "\($0.before)–\($0.after)" })")
    let r = SideViewAnalyzer.result(c, overrides: [:])
    check(r.side?.variableTiming == true && r.notes.contains { $0.level == .info && $0.text.en.contains("not evenly spaced") }
          && close(r.side?.stateSeconds?.reduce(0, +), c.clock?.last, 1e-9) && (r.side?.longestFrameSeconds ?? 0) > 0.066,
          "result: variable timing noted; seconds per label add up to the recording; longest frame 2 mean frames")
    var fl = ""
    SideViewExport.frameLabels(c) { fl += $0 }
    let head = fl.split(separator: "\n").first ?? ""
    check(head.hasPrefix("source_frame,time_s,frame_duration_s,video_time_s") && fl.split(separator: "\n").count == 1724,
          "frame labels: time_s and frame_duration_s from the timestamps")
    let summary = SideViewExport.summaryFields(r.side!)
    check(summary.contains { $0.0 == "timing" && $0.1 == "source_pts" }, "summary: timing = source_pts")

    // A frame longer than max(0.25 s, 4 mean frames) is an interruption: refused.
    var cut = try sideTrack(csv: fixtures + "/side8_reference_pose.csv")
    let keep = (0..<cut.times.count).filter { $0 < 600 || $0 >= 615 }
    cut = subset(cut, keep)
    let cr = SideViewAnalyzer.run(track: cut, params: params, overrides: [:])
    check(cr.notes.first?.level == .error && cr.notes.first?.text.en.contains("Frame 599 lasts") == true && cr.side == nil,
          "a 0.5-s interruption is refused with the frame and its length")
    // Small jitter (≤ 0.25 frame) keeps the constant-rate path exactly.
    var jit = try sideTrack(csv: fixtures + "/side8_reference_pose.csv")
    for i in 0..<jit.times.count where i % 2 == 1 { jit.times[i] += 0.2 / 30 }
    let jc = try SideViewAnalyzer.compute(track: jit, params: params, overrides: [:])
    check(jc.clock == nil && jc.lifted.n == 1801, "timestamps within 0.25 frame: constant rate, as before")
}

/// The frames `keep` of a track (a recording with a stretch never recorded).
func subset(_ t: PoseTrack, _ keep: [Int]) -> PoseTrack {
    var o = t
    o.times = keep.map { t.times[$0] }
    o.boxConfidence = keep.map { t.boxConfidence[$0] }
    o.x = t.x.map { a in keep.map { a[$0] } }
    o.y = t.y.map { a in keep.map { a[$0] } }
    o.c = t.c.map { a in keep.map { a[$0] } }
    o.ex = t.ex.map { e in e.map { a in keep.map { a[$0] } } }
    o.ey = t.ey.map { e in e.map { a in keep.map { a[$0] } } }
    o.ec = t.ec.map { e in e.map { a in keep.map { a[$0] } } }
    return o
}
