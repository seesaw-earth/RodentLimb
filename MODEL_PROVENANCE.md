# Model provenance

RodentLimb 1.5.0 ships three Core ML pose models, in the Mac and in the iPhone / iPad app. Their
training data, training runs, test results and what to cite are documented on the website:
https://seesaw-earth.github.io/RodentLimb/models/

| Model | File | Use for |
|---|---|---|
| CylinderPose7 (default) | `CylinderPose7_FP16_640.mlpackage` (19 MB) | Ordinary room light |
| PalmReaderPose8 | `PalmReaderPose8_640_W8A16.mlpackage` (9.8 MB) | Near-infrared, dark box, filmed from below |
| SideViewPose8 (1.5) | `SideViewPose8_960.mlpackage` (20 MB) | Open field filmed from the side (8 keypoints incl. both ears); used only by the side-view task |

The side-view task also bundles `SideLifterV0.bin` (0.6 MB, in `Shared/Analysis/`): the weights of the
2D → 3D lifter `side8_lifter_v0` (17 → 256 → 256 → 256 → 42, ReLU), converted bit for bit from the
stand-alone side-view app (source SHA-256 c4e787…). It is small, part of the analysis, and kept in the
repository so that the analysis can be reproduced exactly.

## Why the weights are not in this repository

The weights are distributed inside the apps only. They are not committed here, and not attached to
releases, until the redistribution of models derived from the training videos and labels has been
confirmed with their owners:

| Question | State |
|---|---|
| CylinderPose7: training videos and labels may be redistributed in derived form | To confirm with the laboratory that recorded them |
| PalmReaderPose8: terms of the Barkai et al. (2025) training set (Zenodo 10.5281/zenodo.16321240) for derived models | To confirm against the Zenodo record's licence |
| SideViewPose8 (Ultralytics YOLO26s-pose, trained on UniversalPose8 V5 `data_A`): redistribution of the training videos and labels in derived form | To confirm with the owners of the UniversalPose8 data |
| side8_lifter_v0: the 3D training data of the lifter | To document |

To build the apps with the models, install them locally (they stay out of git, see `.gitignore`):

```bash
python3 iOS/tools/install_model.py   --fp16 CylinderPose7_FP16_640.mlpackage.zip --nir PalmReaderPose8_640_W8A16.mlpackage.zip --side side.mlpackage
python3 macOS/tools/install_model.py --fp16 CylinderPose7_FP16_640.mlpackage.zip --nir PalmReaderPose8_640_W8A16.mlpackage.zip --side side.mlpackage
```

Earlier versions used `CylinderMousePoseV2` (the same network as CylinderPose7 in full precision).
It is no longer included; videos tracked with it keep their keypoints and are labelled with its name
in exports.
