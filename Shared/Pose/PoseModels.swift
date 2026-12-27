// PoseModels.swift — the pose models of RodentLimb (iPhone and Mac: this file is shared), chosen per
// video when it is added to a task or re-tracked. The choices (first = default):
//
//  1. CylinderPose7_FP16_640 (default) — CylinderMousePose v2 (YOLO26s-pose, 7 keypoints, run
//     20261014_1156_dlc_distill) exported with half-precision weights, for ordinary visible-light video
//     (room light, bottom view). All 104 weight tensors equal those of the full-precision
//     CylinderMousePoseV2 within FP16 rounding (≤ 0.05 % relative); 19 MB; outputs Float16.
//  2. PalmReaderPose8_640_W8A16 — an Ultralytics YOLO-pose model with 8 keypoints (tail base, body
//     centre, neck, snout, four paws) for the bottom-up near-infrared recordings of dark-box rigs
//     (Blackbox Bio "Palmreader" style: the mouse moves in apparent darkness in an opaque chamber and is
//     filmed from below under near-infrared light). Source: Zenodo record 16321240; 8-bit palettized
//     weights, FP16 compute.
//
//  3. SideViewPose8_960 (1.5) — an Ultralytics YOLO26s-pose model with 8 keypoints (nose, both ears,
//     both forepaws, both hind paws, tail base; left / right are the animal's own) for one mouse filmed
//     from the side with a level camera (open field, side view). 960 × 960 input, end-to-end head
//     [1, 300, 30], Float32 output; trained on UniversalPose8 V5 (data_A). It is offered only for — and
//     always used by — the open-field side-view task, whose analysis needs the ears; the ears are
//     stored as extra keypoints (PoseTrack.extraNames). It runs on the upright frame with a grey
//     (114) letterbox and a box threshold of 0.05, exactly as in the stand-alone side-view app in which
//     its keypoints were checked.
//
// CylinderMousePoseV2 (full precision, 38 MB) is no longer included. It remains a known model: videos
// tracked with it (iPhone 1.0–1.3 and Mac up to 1.3.5 — every video without a recorded model) keep that
// label in the app and in exports; if such a video is tracked again, the FP16 model (the same network)
// is used and recorded.
//
// Every video keeps the same stored format whatever the model (Shared/: 7 keypoints, pose.bin, the
// analyses), so all analyses, QC and exports work unchanged. The near-infrared model's keypoints are
// mapped onto that format: snout → nose, tail base, the four paws; it has no mouth point, so the
// mouth stays missing and the analyses use the nose instead (as they already do whenever the mouth is
// not tracked); body centre and neck are not stored.
//
// Which model tracked a video is kept in its sidecar (Recordings/<id>/source.json, written by the Mac
// and, since 1.4, by the iPhone) and in pose.bin itself (PoseTrack.modelName).

import Foundation

enum PoseModelID: String, Codable, CaseIterable, Identifiable, Sendable {
    // Declaration order = order of the choices in the app (first = default for new imports).
    case visibleFP16 = "CylinderPose7_FP16_640"
    case nearInfrared = "PalmReaderPose8_640_W8A16"
    case visible = "CylinderMousePoseV2"
    case sideView = "SideViewPose8_960"

    /// Preselected for new imports when Settings has no other choice.
    static let standard: PoseModelID = .visibleFP16

    /// The bottom-view models offered for every task except the side view, in the order they are offered.
    static let choices: [PoseModelID] = [.visibleFP16, .nearInfrared]

    /// Every model shipped in the app.
    static let shipped: [PoseModelID] = [.visibleFP16, .nearInfrared, .sideView]

    /// The models offered for a task: the side-view model alone for the open-field side view, the
    /// bottom-view models for the others.
    static func choices(for assay: Assay?) -> [PoseModelID] {
        assay == .openFieldSide ? [.sideView] : choices
    }

    /// The model a new video of this task is tracked with (the side view always uses its own model).
    static func defaultChoice(for assay: Assay?) -> PoseModelID {
        assay == .openFieldSide ? .sideView : defaultChoice
    }

    /// Shipped (CylinderMousePoseV2 is only a label for videos tracked with it).
    var isAvailable: Bool { Self.shipped.contains(self) }

    /// The model that runs when a video of this model is tracked (again).
    var runnable: PoseModelID { isAvailable ? self : Self.standard }

    /// Filmed from the side (the open-field side-view model).
    var isSideView: Bool { self == .sideView }

    /// The detection threshold this model was validated with, overriding Settings (nil = Settings).
    var fixedBoxThreshold: Double? { self == .sideView ? 0.05 : nil }

    /// UserDefaults key of the model preselected for new videos.
    static let settingsKey = "rl.defaultPoseModel"

    var id: String { rawValue }

    /// Compiled model in the app bundle (<name>.mlmodelc).
    var resourceName: String { rawValue }

    /// Short name for tables and exports.
    var displayName: String {
        switch self {
        case .visible: return "CylinderMousePoseV2"
        case .nearInfrared: return "PalmReaderPose8"
        case .visibleFP16: return "CylinderPose7 FP16"
        case .sideView: return "SideViewPose8"
        }
    }

    var lighting: LText {
        switch self {
        case .visible, .visibleFP16: return LText("Visible light", "可见光")
        case .nearInfrared: return LText("Near-infrared (dark)", "近红外（暗箱）")
        case .sideView: return LText("Visible light, side view", "可见光，侧视")
        }
    }

    /// Short distinct label for menus, cards and the inspector (two models share visible light).
    var shortTitle: LText {
        switch self {
        case .visibleFP16: return LText("Visible light (FP16, default)", "可见光（FP16，默认）")
        case .nearInfrared: return LText("Near-infrared (dark box)", "近红外（暗箱）")
        case .visible: return LText("Visible light (older FP32 model)", "可见光（旧版 FP32 模型）")
        case .sideView: return LText("Side view (open field)", "侧视（旷场）")
        }
    }

    /// Picker title: lighting first (that is what decides), model name second.
    var title: LText {
        switch self {
        case .visibleFP16: return LText("Visible light — default (CylinderPose7 FP16)", "可见光——默认（CylinderPose7 FP16）")
        case .nearInfrared: return LText("Near-infrared, dark box (PalmReaderPose8)", "近红外暗箱（PalmReaderPose8）")
        case .visible: return LText("Older visible-light model (CylinderMousePoseV2, no longer included)", "旧版可见光模型（CylinderMousePoseV2，已不再包含）")
        case .sideView: return LText("Side view, open field (SideViewPose8)", "侧视旷场（SideViewPose8）")
        }
    }

    var detail: LText {
        switch self {
        case .visible:
            return LText("The full-precision version of the visible-light network, used by earlier versions. Videos tracked with it keep their results; tracking them again uses the FP16 model (the same network).",
                         "可见光网络的全精度版本，旧版本使用。用它识别的视频保留原结果；重新识别时改用 FP16 模型（同一网络）。")
        case .nearInfrared:
            return LText("Videos filmed from below under near-infrared light in the dark (dark-box / Blackbox-style rigs). 8 keypoints; the snout is stored as the nose, and there is no mouth point, so analyses use the nose for licking and face grooming.",
                         "在黑暗中用近红外光从下方拍摄的视频（暗箱 / Blackbox 类装置）。8 个关键点；snout 存为鼻尖；该模型没有嘴部关键点，舔爪和面部理毛改用鼻尖判断。")
        case .visibleFP16:
            return LText("Videos filmed in normal room light (color or grayscale), bottom view. 7 keypoints: four paws, tail base, nose, mouth. Use the same model for every video of a task.",
                         "在普通室内光下拍摄的视频（彩色或灰度），从下方拍摄。7 个关键点：四只爪、尾根、鼻尖、嘴。同一任务的所有视频请用同一个模型。")
        case .sideView:
            return LText("One mouse filmed from the side with a level camera (open field, side view). 8 keypoints: nose, both ears, four paws, tail base; left and right are the mouse's own. Used for — and only for — the open-field side-view task.",
                         "相机水平、从侧面拍摄的单只小鼠（侧视旷场）。8 个关键点：鼻尖、双耳、四只爪、尾根；左右按小鼠自身定义。仅用于侧视旷场任务，且该任务总是使用此模型。")
        }
    }

    var source: String {
        switch self {
        case .visible: return "RodentLimb CylinderMousePoseV2 v2.0 (YOLO26s-pose, DLC-distilled)"
        case .nearInfrared: return "PalmReaderPose8 v3.0 (Ultralytics YOLO-pose), Zenodo record 16321240"
        case .visibleFP16: return "CylinderMousePose v2.1, FP16 export of CylinderMousePoseV2 (YOLO26s-pose, DLC-distilled)"
        case .sideView: return "SideViewPose8 (Ultralytics YOLO26s-pose, UniversalPose8 V5 data_A, 960 px; side · 7b42a8d84784)"
        }
    }

    /// Keypoints in the model's output, in order.
    var modelKeypoints: [String] {
        switch self {
        case .visible, .visibleFP16: return Kp.allCases.map(\.exportName)
        case .nearInfrared: return ["tailbase", "centroid", "neck", "snout", "hlpaw", "hrpaw", "flpaw", "frpaw"]
        case .sideView: return ["nose", "ear_left", "ear_right", "front_paw_left", "front_paw_right", "back_paw_left", "back_paw_right", "tail_base"]
        }
    }

    /// Keypoints of this model stored as extras (name, index in the model output).
    var extraKeypoints: [(name: String, index: Int)] {
        self == .sideView ? [("ear_left", 1), ("ear_right", 2)] : []
    }

    var keypointCount: Int { modelKeypoints.count }

    /// For each stored keypoint (Kp order), its index in the model output; nil = the model has none.
    var keypointMap: [Int?] {
        switch self {
        case .visible, .visibleFP16:
            return Kp.allCases.map { $0.rawValue }
        case .nearInfrared:
            return Kp.allCases.map { k -> Int? in
                switch k {
                case .lf: return 6      // flpaw
                case .lh: return 4      // hlpaw
                case .rf: return 7      // frpaw
                case .rh: return 5      // hrpaw
                case .tail: return 0    // tailbase
                case .nose: return 3    // snout
                case .mouth: return nil // not in this model
                }
            }
        case .sideView:
            return Kp.allCases.map { k -> Int? in
                switch k {
                case .lf: return 3      // front_paw_left
                case .lh: return 5      // back_paw_left
                case .rf: return 4      // front_paw_right
                case .rh: return 6      // back_paw_right
                case .tail: return 7    // tail_base
                case .nose: return 0    // nose
                case .mouth: return nil // not in this model
                }
            }
        }
    }

    /// Stored keypoints this model never provides.
    var missingKeypoints: [Kp] { Kp.allCases.filter { keypointMap[$0.rawValue] == nil } }

    /// The model a stored track came from (pose.bin / checkpoint keep the model name).
    init?(modelName: String) {
        if let m = PoseModelID(rawValue: modelName) { self = m; return }
        if modelName.hasPrefix("PalmReader") { self = .nearInfrared; return }
        if modelName.hasPrefix("SideViewPose8") { self = .sideView; return }
        if modelName.hasPrefix("CylinderPose7") { self = .visibleFP16; return }
        if modelName.hasPrefix("CylinderMousePose") { self = .visible; return }
        return nil
    }

    /// Model chosen in Settings for new imports (the first option, CylinderPose7 FP16, unless changed).
    static var defaultChoice: PoseModelID {
        let stored = PoseModelID(rawValue: UserDefaults.standard.string(forKey: settingsKey) ?? "")
        return stored.map { choices.contains($0) } == true ? stored! : standard
    }

    /// The opening of the methods paragraph for videos tracked with this model.
    func methodsSentence(threshold: Double) -> String {
        switch self {
        case .visible:
            return String(format: "Pose estimation: %@ (7 keypoints: left/right fore and hind paws, tail base, nose, mouth), run on-device with Core ML on every video frame. Keypoints with confidence < %.2f were treated as missing. ",
                          kPoseModelName, threshold)
        case .visibleFP16:
            return String(format: "Pose estimation: %@ exported with half-precision (FP16) weights (CylinderPose7_FP16_640; 7 keypoints: left/right fore and hind paws, tail base, nose, mouth), run on-device with Core ML on every video frame. Keypoints with confidence < %.2f were treated as missing. ",
                          kPoseModelName, threshold)
        case .sideView:
            return String(format: "Pose estimation: SideViewPose8 (Ultralytics YOLO26s-pose, 8 keypoints: nose, left and right ear, left and right fore and hind paws, tail base; left and right as defined by the animal), run on-device with Core ML on every video frame of the upright image, letterboxed to 960 × 960 with grey padding; the highest-scoring detection above 0.05 was kept in each frame. For the side-view analysis, keypoints with confidence < 0.50 were treated as missing (the display threshold was %.2f). ",
                          threshold)
        case .nearInfrared:
            return String(format: "Pose estimation: PalmReaderPose8 (Ultralytics YOLO-pose, 8 keypoints, for bottom-up near-infrared recordings in the dark; Zenodo record 16321240), run on-device with Core ML on every video frame. Its snout, tail base and four paw keypoints were used (snout as nose); it has no mouth keypoint, so the nose was used where the mouth is needed. Keypoints with confidence < %.2f were treated as missing. ",
                          threshold)
        }
    }
}

/// Layout of a raw Ultralytics pose output: [cx, cy, w, h, score, K × (x, y, conf)] (one-to-many
/// head, nms=False) or the end-to-end layout [x1, y1, x2, y2, score, class, K × (x, y, conf)].
struct PoseOutputLayout: Equatable, Sendable {
    var keypointCount: Int
    var endToEnd: Bool

    var channels: Int { (endToEnd ? 6 : 5) + 3 * keypointCount }
    var firstKeypointChannel: Int { endToEnd ? 6 : 5 }

    /// The layout of a tensor with this many channels for a model with `keypointCount` keypoints.
    static func detect(channels: Int, keypointCount: Int) -> PoseOutputLayout? {
        let raw = PoseOutputLayout(keypointCount: keypointCount, endToEnd: false)
        if channels == raw.channels { return raw }
        let e2e = PoseOutputLayout(keypointCount: keypointCount, endToEnd: true)
        if channels == e2e.channels { return e2e }
        return nil
    }
}
