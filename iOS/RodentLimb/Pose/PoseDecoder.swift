// PoseDecoder.swift — decodes the raw Ultralytics pose head of the video's model (same candidate
// selection, letterbox mapping and clamping as the Mac app, so a video gives the same keypoints on both).
//
//   [1,5+3K,8400] = cx, cy, w, h, 1 class score, K × (x, y, confidence)   (raw one-to-many head)
//   also [1,8400,5+3K] and YOLO26 nms=False [1,300,6+3K] (end-to-end: x1 y1 x2 y2, conf, class, K × 3)
// K = 7 for CylinderPose7 / CylinderMousePoseV2 (26 / 27 channels), 8 for PalmReaderPose8 (29 / 30).
// The model's keypoints are mapped onto the stored 7 (PoseModelID.keypointMap); a stored keypoint the
// model does not have (PalmReaderPose8: mouth) is returned as missing.
// Coordinates are in model pixels and mapped back with Vision's .scaleFit letterbox. SideViewPose8 (open
// field, side view; 8 keypoints incl. both ears) runs on the upright frame letterboxed by hand (SideLetterbox).
// Outputs may be Float16 (CylinderPose7_FP16_640), Float32 or Double, with any strides.

import Foundation
import CoreML
import CoreGraphics

struct RawKeypoint { var x: Double; var y: Double; var confidence: Double }

struct DecodedPose {
    var score: Double
    var box: CGRect
    var keypoints: [RawKeypoint]
    /// The model's extra keypoints (PoseModelID.extraKeypoints order; the side-view model's ears).
    var extras: [RawKeypoint] = []
}

/// The side-view model's input: the upright frame scaled into a 960-pixel square and padded with grey
/// (114), as Ultralytics letterboxes and as the stand-alone side-view app ran it. Maps model pixels
/// back to frame pixels (top-left origin).
struct SideLetterbox: Equatable {
    static let side = 960
    let width: Int, height: Int
    let scaledWidth: Int, scaledHeight: Int
    let left: Int, top: Int
    let ratio: Double

    init(width: Int, height: Int, side: Int = SideLetterbox.side) {
        self.width = width
        self.height = height
        let gain = Double(side) / Double(max(width, height))
        ratio = gain
        let w = max(1, Int((Double(width) * gain).rounded(.toNearestOrEven)))
        let h = max(1, Int((Double(height) * gain).rounded(.toNearestOrEven)))
        scaledWidth = w
        scaledHeight = h
        left = (side - w) / 2
        top = (side - h) / 2
    }

    func sourceX(_ x: Double) -> Double { (x - Double(left)) / ratio }
    func sourceY(_ y: Double) -> Double { (y - Double(top)) / ratio }
}

final class PoseDecoder {
    private let threshold: Double
    private let imageWidth: Double
    private let imageHeight: Double
    private let inputSize: Double
    private let keypointCount: Int
    /// Stored keypoint (Kp order) → model keypoint index.
    private let map: [Int?]
    /// Extra keypoints → model keypoint index.
    private let extraMap: [Int]
    /// Side-view model: explicit letterbox of the upright frame (else Vision's .scaleFit).
    private let letterbox: SideLetterbox?

    init(threshold: Double, imageWidth: Int, imageHeight: Int, inputSize: Int = 640, model: PoseModelID = .standard,
         letterbox: SideLetterbox? = nil) {
        self.threshold = threshold
        self.imageWidth = Double(imageWidth)
        self.imageHeight = Double(imageHeight)
        self.inputSize = Double(inputSize)
        self.keypointCount = model.keypointCount
        self.map = model.keypointMap
        self.extraMap = model.extraKeypoints.map(\.index)
        self.letterbox = letterbox
    }

    func decode(_ array: MLMultiArray) throws -> DecodedPose? {
        if let letterbox { return try decodeSide(array, letterbox) }
        let t = try PoseTensor(array, keypointCount: keypointCount)
        guard let layout = PoseOutputLayout.detect(channels: t.channels, keypointCount: keypointCount) else {
            throw PoseError.unsupportedModel("tensor \(array.shape)")
        }
        let isEndToEnd = layout.endToEnd
        var best = -1
        var bestScore = threshold
        for i in 0..<t.candidates {
            let confidence = Double(t.value(4, i))
            if confidence > bestScore && confidence.isFinite {
                bestScore = confidence
                best = i
            }
        }
        guard best >= 0 else { return nil }

        let x1: Double, y1: Double, x2: Double, y2: Double
        if isEndToEnd {
            x1 = Double(t.value(0, best)); y1 = Double(t.value(1, best))
            x2 = Double(t.value(2, best)); y2 = Double(t.value(3, best))
        } else {
            let cx = Double(t.value(0, best)), cy = Double(t.value(1, best))
            let w = Double(t.value(2, best)), h = Double(t.value(3, best))
            x1 = cx - w / 2; y1 = cy - h / 2
            x2 = cx + w / 2; y2 = cy + h / 2
        }

        let scale = min(inputSize / imageWidth, inputSize / imageHeight)
        let padX = (inputSize - imageWidth * scale) / 2
        let padY = (inputSize - imageHeight * scale) / 2
        func restore(_ x: Double, _ y: Double) -> (Double, Double) { ((x - padX) / scale, (y - padY) / scale) }
        func clamp(_ v: Double, _ m: Double) -> Double { min(max(0, v), m) }

        let (rx1, ry1) = restore(x1, y1)
        let (rx2, ry2) = restore(x2, y2)
        guard [rx1, ry1, rx2, ry2].allSatisfy(\.isFinite), rx2 > rx1, ry2 > ry1 else { return nil }
        let box = CGRect(x: clamp(rx1, imageWidth), y: clamp(ry1, imageHeight),
                         width: clamp(rx2, imageWidth) - clamp(rx1, imageWidth),
                         height: clamp(ry2, imageHeight) - clamp(ry1, imageHeight))

        let start = layout.firstKeypointChannel
        let kp = Kp.allCases.map { part -> RawKeypoint in
            guard part.rawValue < map.count, let index = map[part.rawValue], index < keypointCount else {
                return RawKeypoint(x: -1, y: -1, confidence: 0)
            }
            let channel = start + index * 3
            let (x, y) = restore(Double(t.value(channel, best)), Double(t.value(channel + 1, best)))
            let score = Double(t.value(channel + 2, best))
            let inFrame = x.isFinite && y.isFinite && x >= 0 && x < imageWidth && y >= 0 && y < imageHeight
            return RawKeypoint(x: inFrame ? x : -1, y: inFrame ? y : -1,
                               confidence: inFrame && score.isFinite ? max(0, min(1, score)) : 0)
        }
        return DecodedPose(score: bestScore, box: box, keypoints: kp)
    }

    /// Side-view model, exactly as the stand-alone side-view app decoded it (im_side8_pose_pt.py):
    /// the highest-scoring end-to-end candidate above the threshold with class 0 and a valid box; model
    /// coordinates normalised to 0…1 are scaled to the input; keypoints outside the frame are missing.
    private func decodeSide(_ array: MLMultiArray, _ b: SideLetterbox) throws -> DecodedPose? {
        let t = try PoseTensor(array, keypointCount: keypointCount)
        guard let layout = PoseOutputLayout.detect(channels: t.channels, keypointCount: keypointCount), layout.endToEnd else {
            throw PoseError.unsupportedModel("tensor \(array.shape)")
        }
        func at(_ i: Int, _ c: Int) -> Double { Double(t.value(c, i)) }
        var best = -1
        var score = threshold
        for i in 0..<t.candidates {
            let v = at(i, 4)
            guard v.isFinite, v > threshold, abs(at(i, 5)) < 0.5 else { continue }
            let l = at(i, 0), tp = at(i, 1), r = at(i, 2), bt = at(i, 3)
            guard l.isFinite, tp.isFinite, r.isFinite, bt.isFinite, r > l, bt > tp else { continue }
            if v > score { best = i; score = v }
        }
        guard best >= 0 else { return nil }
        let normalized = (0..<4).allSatisfy { abs(at(best, $0)) <= 1.5 }
        let scale = normalized ? Double(SideLetterbox.side) : 1.0
        let w = Double(b.width), h = Double(b.height)
        let box = CGRect(x: b.sourceX(at(best, 0) * scale), y: b.sourceY(at(best, 1) * scale),
                         width: (at(best, 2) - at(best, 0)) * scale / b.ratio, height: (at(best, 3) - at(best, 1)) * scale / b.ratio)
        func point(_ index: Int) -> RawKeypoint {
            let j = layout.firstKeypointChannel + 3 * index
            let x = b.sourceX(at(best, j) * scale), y = b.sourceY(at(best, j + 1) * scale), v = at(best, j + 2)
            guard x.isFinite, y.isFinite, v.isFinite, x >= 0, x <= w, y >= 0, y <= h else { return RawKeypoint(x: -1, y: -1, confidence: 0) }
            return RawKeypoint(x: x, y: y, confidence: max(0, min(1, v)))
        }
        let kp = Kp.allCases.map { part -> RawKeypoint in
            guard part.rawValue < map.count, let index = map[part.rawValue], index < keypointCount else {
                return RawKeypoint(x: -1, y: -1, confidence: 0)
            }
            return point(index)
        }
        return DecodedPose(score: score, box: box, keypoints: kp, extras: extraMap.map { point($0) })
    }
}

/// Reads the output tensor (Float16 / Float32 / Double, any strides) without boxing an NSNumber per
/// value for every candidate in every frame.
private struct PoseTensor {
    let array: MLMultiArray
    let candidates: Int
    let channels: Int
    private let channelStride: Int
    private let candidateStride: Int
    private let hasBatchDimension: Bool
    private let channelsFirst: Bool

    init(_ array: MLMultiArray, keypointCount: Int) throws {
        let dims = array.shape.map { $0.intValue }
        let strides = array.strides.map { $0.intValue }
        let offset = dims.count == 3 && dims[0] == 1 ? 1 : 0
        hasBatchDimension = offset == 1
        guard dims.count - offset == 2, strides.count == dims.count else {
            throw PoseError.unsupportedModel("shape \(dims)")
        }
        let valid = Set([5 + 3 * keypointCount, 6 + 3 * keypointCount])
        if valid.contains(dims[offset]) {
            channelsFirst = true
            channels = dims[offset]
            candidates = dims[offset + 1]
            channelStride = strides[offset]
            candidateStride = strides[offset + 1]
        } else if valid.contains(dims[offset + 1]) {
            channelsFirst = false
            channels = dims[offset + 1]
            candidates = dims[offset]
            channelStride = strides[offset + 1]
            candidateStride = strides[offset]
        } else {
            throw PoseError.unsupportedModel("shape \(dims)")
        }
        guard candidates > 0 else { throw PoseError.unsupportedModel("empty tensor") }
        self.array = array
    }

    @inline(__always) func value(_ channel: Int, _ candidate: Int) -> Float {
        guard channel >= 0, channel < channels, candidate >= 0, candidate < candidates else { return 0 }
        let offset = channel * channelStride + candidate * candidateStride
        guard offset >= 0 else { return 0 }
        switch array.dataType {
        case .float16:
            let bits = array.dataPointer.assumingMemoryBound(to: UInt16.self)[offset]
            return Float(Float16(bitPattern: bits))
        case .float32:
            return array.dataPointer.assumingMemoryBound(to: Float.self)[offset]
        case .double:
            return Float(array.dataPointer.assumingMemoryBound(to: Double.self)[offset])
        default:
            let idx = channelsFirst ? [channel, candidate] : [candidate, channel]
            let full = hasBatchDimension ? [0] + idx : idx
            return array[full.map { NSNumber(value: $0) }].floatValue
        }
    }
}
