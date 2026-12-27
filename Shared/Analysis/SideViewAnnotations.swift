// SideViewAnnotations.swift — behavior labels scored by a person for the open-field side view, and
// their agreement with the automatic labels.
//
// Imported formats (UTF-8; comma, semicolon or tab separated; a BORIS header block is skipped):
//   • frame_idx,label  or  source_frame,human_label   (0-based video frames; may be sparse) — as the
//     stand-alone side-view app read them. A source_frame,label file (automatic labels) is refused.
//   • start,stop,behavior in seconds of the video: BORIS "aggregated events" (Behavior, Start (s),
//     Stop (s)) or any table with start_s / end_s (or onset / offset) and label columns.
//   • BORIS "tabular events" (Time, Behavior, Status START / STOP).
// Behavior names: the side-view labels in English or Chinese, their keys and a few synonyms
// (rear, supported / unsupported rearing, walk, turn, immobile, sniff …). Generic "grooming" is refused
// (the rules split face and body grooming).
//
// The labels replace the automatic ones in every measure (as the stand-alone app's human review did);
// reviewer edits of single events made afterwards still win. Agreement is computed on every annotated
// frame against the automatic labels: accuracy and Cohen's κ over frames that both scored, and per
// behavior the frames, episodes, precision, recall and F1.

import Foundation

struct SideAnnotations: Codable, Equatable {
    enum Unit: String, Codable { case frames, seconds }
    /// [start, end) in `unit` (video frames, 0-based, or seconds of the video), label = SideLabel raw value.
    struct Span: Codable, Equatable {
        var start: Double
        var end: Double
        var label: Int
    }

    var source: String
    var importedAt: Date
    var unit: Unit
    var spans: [Span]

    /// Total annotated length in the file's unit.
    var length: Double { spans.reduce(0) { $0 + max(0, $1.end - $1.start) } }

    // MARK: Resolution onto the track

    /// The human label of every track frame (-1 = none), frames claimed by two different labels
    /// (left unlabelled) and spans that matched no frame of the video.
    struct Resolved {
        var labels: [Int8]
        var conflicts: Int
        var unmatched: Int
    }

    /// `times`: the track's frame times (s, first frame at 0); `offset`: video time of the first frame.
    func resolve(times: [Double], offset: Double) -> Resolved {
        let n = times.count
        var labels = [Int8](repeating: -1, count: n)
        var conflict = [Bool](repeating: false, count: n)
        var unmatched = 0
        // Frames in time order (presentation times normally are; this guards the rest).
        let sorted = (1..<max(1, n)).allSatisfy { times[$0] >= times[$0 - 1] }
        let order: [Int] = sorted ? Array(0..<n) : times.indices.sorted { times[$0] < times[$1] }
        let ordered = order.map { times[$0] + offset }
        func lowerBound(_ v: Double) -> Int {
            var lo = 0, hi = n
            while lo < hi { let mid = (lo + hi) / 2; if ordered[mid] < v - 1e-9 { lo = mid + 1 } else { hi = mid } }
            return lo
        }
        for s in spans {
            guard s.end > s.start, let label = SideLabel(rawValue: s.label) else { unmatched += 1; continue }
            let range: Range<Int>
            switch unit {
            case .frames:
                let a = max(0, Int(s.start.rounded())), b = min(n, Int(s.end.rounded()))
                range = a < b ? a..<b : 0..<0
            case .seconds:
                let a = lowerBound(s.start), b = lowerBound(s.end)
                range = a < b ? a..<b : 0..<0
            }
            if range.isEmpty { unmatched += 1; continue }
            for k in range {
                let i = unit == .frames ? k : order[k]
                if labels[i] >= 0 && Int(labels[i]) != label.rawValue { conflict[i] = true }
                labels[i] = Int8(label.rawValue)
            }
        }
        var conflicts = 0
        for i in 0..<n where conflict[i] { labels[i] = -1; conflicts += 1 }
        return Resolved(labels: labels, conflicts: conflicts, unmatched: unmatched)
    }

    // MARK: Parsing

    enum ParseError: LocalizedError {
        case noTable
        case automatic
        case unknown([String])
        case ambiguousGrooming
        case empty
        case badRow(Int)

        var errorDescription: String? { message.en }
        var message: LText {
            switch self {
            case .noTable:
                return LText("No label table found. Use frame_idx,label (video frames from 0), start,stop,behavior in seconds, or a BORIS export (aggregated or tabular events).",
                             "未找到标签表。请使用 frame_idx,label（从 0 开始的视频帧）、以秒为单位的 start,stop,behavior，或 BORIS 导出（aggregated 或 tabular events）。")
            case .automatic:
                return LText("This file holds RodentLimb's automatic labels (source_frame,label or the bouts export). Import labels scored by a person: frame_idx,label or source_frame,human_label.",
                             "该文件是 RodentLimb 的自动标签（source_frame,label 或 bouts 导出）。请导入人工评分的标签：frame_idx,label 或 source_frame,human_label。")
            case .unknown(let names):
                let list = names.prefix(6).joined(separator: ", ")
                return LText("Unknown behavior names: \(list). Use Rearing, Face grooming, Body grooming, Walking, Turning, Immobility, Sniffing or Unscored (English or Chinese).",
                             "无法识别的行为名称：\(list)。请使用 Rearing、Face grooming、Body grooming、Walking、Turning、Immobility、Sniffing 或 Unscored（中英文均可）。")
            case .ambiguousGrooming:
                return LText("“Grooming” is not split into face and body grooming, as the side-view rules are. Rename it to Face grooming or Body grooming in the scoring file.",
                             "“理毛”未区分面部与躯干理毛，而侧视规则区分二者。请在评分文件中改为面部理毛或躯干理毛。")
            case .empty:
                return LText("The file has no labelled frames or intervals.", "文件中没有带标签的帧或区间。")
            case .badRow(let line):
                return LText("Line \(line) could not be read (frame or time is not a number).", "第 \(line) 行无法读取（帧号或时间不是数字）。")
            }
        }
    }

    /// Normalised behavior name → label (letters and digits only, lower case; Chinese kept).
    private static let synonyms: [String: SideLabel] = {
        var d: [String: SideLabel] = [:]
        for l in SideLabel.allCases {
            d[norm(l.name)] = l
            d[norm(l.key)] = l
            d[norm(l.label.en)] = l
            d[norm(l.label.zh)] = l
        }
        let extra: [(String, SideLabel)] = [
            ("rear", .rearing), ("rears", .rearing), ("rear up", .rearing), ("supported rearing", .rearing),
            ("unsupported rearing", .rearing), ("wall rearing", .rearing), ("free rearing", .rearing), ("竖立", .rearing),
            ("face groom", .faceGrooming), ("grooming face", .faceGrooming), ("facial grooming", .faceGrooming), ("head grooming", .faceGrooming),
            ("body groom", .bodyGrooming), ("grooming body", .bodyGrooming), ("躯体理毛", .bodyGrooming),
            ("walk", .walking), ("turn", .turning), ("转身", .turning),
            ("immobile", .immobility), ("still", .immobility), ("sniff", .sniffing), ("other", .sniffing), ("嗅探", .sniffing),
            ("none", .unscored), ("not visible", .unscored), ("out of view", .unscored),
        ]
        for (k, v) in extra { d[norm(k)] = v }
        return d
    }()

    static func norm(_ s: String) -> String {
        String(s.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.map(Character.init))
    }

    static func label(named raw: String) -> SideLabel? { synonyms[norm(raw)] }

    static func parse(_ text: String, source: String, importedAt: Date = Date()) throws -> SideAnnotations {
        var body = text
        if body.hasPrefix("\u{FEFF}") { body.removeFirst() }
        let lines = body.split(omittingEmptySubsequences: false, whereSeparator: { $0 == "\n" || $0 == "\r\n" || $0 == "\r" })
            .map { String($0) }
        // The header: the first line (of the first 80) whose columns name a known format.
        for (h, line) in lines.prefix(80).enumerated() {
            let sep = separator(line)
            let cols = fields(line, sep).map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
            func col(_ names: [String]) -> Int? { names.lazy.compactMap { n in cols.firstIndex(of: n) }.first }
            if cols.contains("end_frame_inclusive") { throw ParseError.automatic }
            let rows = Array(lines[(h + 1)...])
            // Frames.
            if let f = col(["frame_idx", "source_frame", "frame"]), let l = col(["human_label"]) {
                return try frames(rows, sep, f, l, h + 2, source, importedAt)
            }
            if cols.contains("source_frame"), cols.contains("label") { throw ParseError.automatic }
            if let f = col(["frame_idx"]), let l = col(["label"]) {
                return try frames(rows, sep, f, l, h + 2, source, importedAt)
            }
            // BORIS tabular events.
            if let t = col(["time"]), let b = col(["behavior", "behaviour"]), let st = col(["status"]) {
                return try tabular(rows, sep, t, b, st, h + 2, source, importedAt)
            }
            // Intervals in seconds.
            if let a = col(["start (s)", "start_s", "start", "onset_s", "onset", "begin"]),
               let e = col(["stop (s)", "stop_s", "stop", "end_s", "end", "offset_s", "offset", "end_exclusive_s"]),
               let l = col(["behavior", "behaviour", "label", "human_label", "event", "class"]) {
                return try intervals(rows, sep, a, e, l, h + 2, source, importedAt)
            }
        }
        throw ParseError.noTable
    }

    private static func labelOrThrow(_ raw: String, unknown: inout Set<String>) throws -> SideLabel? {
        let v = raw.trimmingCharacters(in: .whitespaces)
        guard !v.isEmpty else { return nil }
        if let l = label(named: v) { return l }
        let n = norm(v)
        if n == "grooming" || n == "groom" || n == "selfgrooming" || n == "理毛" { throw ParseError.ambiguousGrooming }
        unknown.insert(v)
        return nil
    }

    private static func frames(_ rows: [String], _ sep: Character, _ f: Int, _ l: Int, _ firstLine: Int,
                               _ source: String, _ date: Date) throws -> SideAnnotations {
        var byFrame: [Int: Int] = [:]
        var unknown = Set<String>()
        for (k, row) in rows.enumerated() {
            let c = fields(row, sep)
            guard c.count > max(f, l) else { continue }
            let fv = c[f].trimmingCharacters(in: .whitespaces)
            if fv.isEmpty { continue }
            guard let frame = Int(fv) ?? Double(fv).flatMap({ $0.isFinite && $0 == $0.rounded() ? Int($0) : nil }), frame >= 0 else {
                throw ParseError.badRow(firstLine + k)
            }
            if let label = try labelOrThrow(c[l], unknown: &unknown) { byFrame[frame] = label.rawValue }
        }
        if !unknown.isEmpty { throw ParseError.unknown(unknown.sorted()) }
        guard !byFrame.isEmpty else { throw ParseError.empty }
        var spans: [Span] = []
        for frame in byFrame.keys.sorted() {
            let label = byFrame[frame]!
            if var last = spans.last, Int(last.end) == frame, last.label == label {
                last.end += 1
                spans[spans.count - 1] = last
            } else {
                spans.append(Span(start: Double(frame), end: Double(frame + 1), label: label))
            }
        }
        return SideAnnotations(source: source, importedAt: date, unit: .frames, spans: spans)
    }

    private static func number(_ s: String) -> Double? {
        let v = s.trimmingCharacters(in: .whitespaces)
        guard let d = Double(v) ?? Double(v.replacingOccurrences(of: ",", with: ".")), d.isFinite else { return nil }
        return d
    }

    private static func intervals(_ rows: [String], _ sep: Character, _ a: Int, _ e: Int, _ l: Int, _ firstLine: Int,
                                  _ source: String, _ date: Date) throws -> SideAnnotations {
        var spans: [Span] = []
        var unknown = Set<String>()
        for (k, row) in rows.enumerated() {
            let c = fields(row, sep)
            guard c.count > max(a, e, l), !c[l].trimmingCharacters(in: .whitespaces).isEmpty else { continue }
            guard let s = number(c[a]) else {
                if c[a].trimmingCharacters(in: .whitespaces).isEmpty { continue }
                throw ParseError.badRow(firstLine + k)
            }
            // BORIS point events have no stop ("NA"): nothing to label.
            guard let t = number(c[e]), t > s else { continue }
            if let label = try labelOrThrow(c[l], unknown: &unknown) { spans.append(Span(start: s, end: t, label: label.rawValue)) }
        }
        if !unknown.isEmpty { throw ParseError.unknown(unknown.sorted()) }
        guard !spans.isEmpty else { throw ParseError.empty }
        spans.sort { $0.start < $1.start }
        return SideAnnotations(source: source, importedAt: date, unit: .seconds, spans: spans)
    }

    private static func tabular(_ rows: [String], _ sep: Character, _ t: Int, _ b: Int, _ st: Int, _ firstLine: Int,
                                _ source: String, _ date: Date) throws -> SideAnnotations {
        var open: [Int: Double] = [:]
        var spans: [Span] = []
        var unknown = Set<String>()
        for (k, row) in rows.enumerated() {
            let c = fields(row, sep)
            guard c.count > max(t, b, st), !c[b].trimmingCharacters(in: .whitespaces).isEmpty else { continue }
            guard let time = number(c[t]) else { throw ParseError.badRow(firstLine + k) }
            guard let label = try labelOrThrow(c[b], unknown: &unknown) else { continue }
            switch c[st].trimmingCharacters(in: .whitespaces).uppercased() {
            case "START": open[label.rawValue] = time
            case "STOP":
                if let s = open.removeValue(forKey: label.rawValue), time > s { spans.append(Span(start: s, end: time, label: label.rawValue)) }
            default: continue
            }
        }
        if !unknown.isEmpty { throw ParseError.unknown(unknown.sorted()) }
        guard !spans.isEmpty else { throw ParseError.empty }
        spans.sort { $0.start < $1.start }
        return SideAnnotations(source: source, importedAt: date, unit: .seconds, spans: spans)
    }

    private static func separator(_ line: String) -> Character {
        let counts: [(Character, Int)] = [("\t", line.filter { $0 == "\t" }.count), (",", line.filter { $0 == "," }.count),
                                          (";", line.filter { $0 == ";" }.count)]
        return counts.max { $0.1 < $1.1 }.map { $0.1 > 0 ? $0.0 : "," } ?? ","
    }

    /// One CSV row (double quotes, "" inside quotes).
    static func fields(_ line: String, _ sep: Character) -> [String] {
        var out: [String] = []
        var cur = ""
        var quoted = false
        var it = line.makeIterator()
        var pending: Character? = nil
        while let ch = pending ?? it.next() {
            pending = nil
            if quoted {
                if ch == "\"" {
                    if let nx = it.next() {
                        if nx == "\"" { cur.append("\"") } else { quoted = false; pending = nx }
                    } else { quoted = false }
                } else { cur.append(ch) }
            } else if ch == "\"" && cur.isEmpty {
                quoted = true
            } else if ch == sep {
                out.append(cur); cur = ""
            } else {
                cur.append(ch)
            }
        }
        out.append(cur)
        return out
    }
}

// MARK: - Agreement

struct SideAgreement: Codable, Equatable {
    struct Row: Codable, Equatable {
        var key: String
        /// Frames (both scored) labelled with this behavior automatically, by the person, and by both.
        var autoFrames: Int
        var humanFrames: Int
        var both: Int
        /// Episodes (runs) of this behavior inside the annotated stretches.
        var autoRuns: Int
        var humanRuns: Int
        /// Seconds of autoFrames / humanFrames from the frames' own durations (variable timing only).
        var autoTime: Double? = nil
        var humanTime: Double? = nil

        func autoSeconds(_ fps: Double) -> Double { autoTime ?? Double(autoFrames) / Swift.max(fps, 1e-9) }
        func humanSeconds(_ fps: Double) -> Double { humanTime ?? Double(humanFrames) / Swift.max(fps, 1e-9) }

        var precision: Double? { autoFrames > 0 ? Double(both) / Double(autoFrames) : nil }
        var recall: Double? { humanFrames > 0 ? Double(both) / Double(humanFrames) : nil }
        var f1: Double? {
            guard autoFrames + humanFrames > 0 else { return nil }
            return 2 * Double(both) / Double(autoFrames + humanFrames)
        }
    }

    var source: String
    var fps: Double
    /// Frames with a human label, of which both the person and the rules scored (neither unscored).
    var annotatedFrames: Int
    var comparedFrames: Int
    /// Frames claimed by two different human labels (left out) and labelled spans outside the video.
    var conflicts: Int
    var unmatched: Int
    var accuracy: Double?
    var kappa: Double?
    /// The scored behaviors with any frame either way.
    var rows: [Row]
    /// confusion[human][automatic], 9 × 9 (SideLabel order), all annotated frames.
    var confusion: [[Int]]

    /// Seconds of annotatedFrames / comparedFrames from the frames' own durations (variable timing only).
    var annotatedTime: Double? = nil
    var comparedTime: Double? = nil

    var annotatedSeconds: Double { annotatedTime ?? Double(annotatedFrames) / max(fps, 1e-9) }
    var comparedSeconds: Double { comparedTime ?? Double(comparedFrames) / max(fps, 1e-9) }

    /// `human[i]` = the person's label of analysed frame i (nil = not annotated). `clock` (variable
    /// timing): frame i lasts clock[i + 1] − clock[i].
    static func compute(auto: [SideLabel], human: [SideLabel?], fps: Double, clock: [Double]? = nil, source: String,
                        conflicts: Int, unmatched: Int) -> SideAgreement {
        let k = SideLabel.allCases.count
        var confusion = [[Int]](repeating: [Int](repeating: 0, count: k), count: k)
        var annotated = 0
        var autoRuns = [Int](repeating: 0, count: k), humanRuns = [Int](repeating: 0, count: k)
        var prevAuto: SideLabel? = nil, prevHuman: SideLabel? = nil
        var seconds = [[Double]](repeating: [Double](repeating: 0, count: k), count: k)
        var annotatedTime = 0.0
        for i in 0..<min(auto.count, human.count) {
            guard let h = human[i] else { prevAuto = nil; prevHuman = nil; continue }
            let a = auto[i]
            annotated += 1
            if let clock, i + 1 < clock.count {
                let d = clock[i + 1] - clock[i]
                annotatedTime += d
                seconds[h.rawValue][a.rawValue] += d
            }
            confusion[h.rawValue][a.rawValue] += 1
            if a != prevAuto { autoRuns[a.rawValue] += 1 }
            if h != prevHuman { humanRuns[h.rawValue] += 1 }
            prevAuto = a; prevHuman = h
        }
        let u = SideLabel.unscored.rawValue
        let scored = (0..<k).filter { $0 != u }
        var compared = 0, agree = 0
        var rowSum = [Int](repeating: 0, count: k), colSum = [Int](repeating: 0, count: k)
        for h in scored { for a in scored {
            let v = confusion[h][a]
            compared += v
            rowSum[h] += v; colSum[a] += v
            if h == a { agree += v }
        } }
        var accuracy: Double? = nil, kappa: Double? = nil
        if compared > 0 {
            let po = Double(agree) / Double(compared)
            let pe = scored.reduce(0.0) { $0 + Double(rowSum[$1]) * Double(colSum[$1]) } / (Double(compared) * Double(compared))
            accuracy = po
            kappa = pe < 1 ? (po - pe) / (1 - pe) : nil
        }
        let timed = clock != nil
        let rows = scored.compactMap { c -> Row? in
            guard rowSum[c] > 0 || colSum[c] > 0 || autoRuns[c] > 0 || humanRuns[c] > 0 else { return nil }
            return Row(key: SideLabel(rawValue: c)!.key, autoFrames: colSum[c], humanFrames: rowSum[c], both: confusion[c][c],
                       autoRuns: autoRuns[c], humanRuns: humanRuns[c],
                       autoTime: timed ? scored.reduce(0.0) { $0 + seconds[$1][c] } : nil,
                       humanTime: timed ? scored.reduce(0.0) { $0 + seconds[c][$1] } : nil)
        }
        var comparedTime = 0.0
        for h in scored { for a in scored { comparedTime += seconds[h][a] } }
        return SideAgreement(source: source, fps: fps, annotatedFrames: annotated, comparedFrames: compared, conflicts: conflicts,
                             unmatched: unmatched, accuracy: accuracy, kappa: kappa, rows: rows, confusion: confusion,
                             annotatedTime: timed ? annotatedTime : nil, comparedTime: timed ? comparedTime : nil)
    }
}
