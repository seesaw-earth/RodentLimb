# Open field (side view)

New in 1.5. One mouse in an open field filmed **from the side**. A side-view pose model finds the nose, both ears, the four paws and the tail base; a small network lifts them to a 14-joint 3D skeleton; fixed rules give every frame one behavior: **rearing**, **face grooming**, **body grooming**, **walking**, **turning**, **immobility** or **sniffing** (the remaining class). Rearing is a context- and stress-sensitive exploratory behavior (Lever et al., 2006; Sturman et al., 2018) that a camera above the arena sees poorly.

The analysis is the one of the stand-alone *RodentLimb · Open Field · Side View* app, ported frame for frame (labels, 3D coordinates and every measure identical on its reference videos).

## Recording

- **Level camera from the side**: the horizon is the middle row of the image, the floor below it. Do not mirror the picture (left and right paws would swap); a mirrored video is refused.
- One mouse, the whole body visible, **≥ 30 fps**. Uneven frame timing is handled: when the timestamps deviate from a constant rate by more than 0.25 frame, every decoded frame keeps its own timestamp, and times, durations, time bins, dwell times and speeds use each frame's real length (only the rule classification runs on an evenly spaced time grid). A single frame longer than 0.25 s (or 4 mean frames) is treated as an interruption and the analysis stops there: trim the video into uninterrupted parts.
- Set the camera's horizontal field of view (65° fits most webcams and phone main cameras at 1×) and, if you know it, the camera height above the floor (otherwise millimetres are nominal; every measure is in body lengths, seconds or counts anyway).

## Model

**SideViewPose8** (Ultralytics YOLO26s-pose, 960 × 960) is used for this task, and only for it. It runs on the upright frame letterboxed with grey and keeps the best detection above 0.05; keypoints below 0.5 confidence count as missing in the analysis. See [Models](../models/index.md).

## How behaviors are scored

| Behavior | Rule (Side8 V1.3.1, no-edge preset) |
|---|---|
| **Rearing** | Lower forepaw > 0.05 BL above the floor, neck > 0.45 BL high, nose > 1 BL from the tail base |
| **Body grooming** | Trunk slower than 0.30 BL/s and the nose close to the tail base, a hip, or a hind paw, or the head bent more than 110° |
| **Face grooming** | Trunk slower than 0.30 BL/s, both forepaws within 0.30 BL of the nose, head bent more than 80° |
| **Turning** | Heading changing faster than 45°/s |
| **Walking** | Trunk faster than 0.25 BL/s with hind-paw oscillation |
| **Immobility** | Median joint speed < 0.07 BL/s and the nose almost still (exploratory measure) |
| **Sniffing** | Everything else (not a sniffing-rate measure) |

Labels are smoothed (0.6-s majority, runs < 0.5 s merged), rears extended while the neck stays high, and grooming bouts joined across short pauses. The rules are fixed; every run can be **relabeled or ignored** in Review.

## 3D & Space

The **3D & Space** tab (Mac; on iPhone a card under Review) plays with the video. On the Mac the video and the 3D view sit side by side at the same size, with one timeline under both (behaviors in colour, paler outside the analysis window; previous / next bout, ±1 s, ±1 frame); the frame signals below share the timeline's time axis, so their playheads line up. ⌥⌘↑ / ⌥⌘↓ go to the previous / next video of the task on the same tab, keeping the view angle.

- **3D skeleton** — camera, side, top, 3D or free view; follow the mouse or keep the floor fixed; floor shadow and a 1.5-s nose trail. Drag to rotate, scroll or pinch to zoom, double-click (double-tap) to reset.
- **Floor maps** — the trunk's path coloured by behavior, dwell time, or mean speed, for all behaviors or one. Click (tap) the path or a cell to go to that moment. Short gaps (≤ 100 ms, ≤ 0.5 BL) can be bridged for display.
- **Frame signals** — neck height, both forepaw heights, trunk speed and head–spine angle, with the behavior strip. Dashes and * mark values without tracking support; amber bars are interpolated frames. *Next gap* jumps to the next stretch without support.

### Heatmap style and colour range

Under **Style…**: palette (RodentLimb teal–yellow, Viridis, Magma, Inferno, Plasma, Cividis, Turbo, greys, blues; reversible), cells or a smoothed surface, cell size (0.25, 0.5 or 1 BL), linear / square-root / log colour scale, and the **colour range** — 0 to the maximum, 0 to the 99th or 95th percentile, or a **fixed range** you type in. Use the same fixed range for every video (and for groups) to compare maps. Dwell can be shown in seconds or as % of the mapped time. The style is display only.

## Human labels (validation)

Parameters › **Human labels**: import a scoring file — `frame_idx,label`, `source_frame,human_label`, a BORIS export (aggregated or tabular events) or `start,stop,behavior` in seconds. The person's labels replace the automatic ones in the measures; Measures then shows the **agreement**: frame accuracy and Cohen's κ over frames both scored, precision, recall and F1 per behavior, time and episodes by rules vs person, and the confusion matrix (also exported). Score a few videos of your own set-up by hand before relying on the rules.

## Groups (Mac)

On the task's **Results** tab, *Side view by group* works with the animal as the unit (an animal's included videos at a timepoint are averaged first). While a study is blinded all animals form one group.

- **Group statistics** — every measure per group: mean ± SEM, or median [IQR] with rank-based tests. Choose *Parametric (Welch)* — Welch's t-test, mean difference with its 95 % CI and Hedges' g, Welch's ANOVA for three or more groups — or *Rank-based* — Mann–Whitney U (exact for small groups without ties), the Hodges–Lehmann shift and Cliff's δ, Kruskal–Wallis. Compare each group with a reference group (as Dunnett) or all pairs (as Tukey); p-values are Holm-adjusted within each measure. Click a measure for a dot plot of the animals and the results written out (test, statistic, df, p, effect size, n), ready to copy. *Key measures only* keeps the table short; with many measures, name the primary ones in advance and treat the rest as exploratory.
- **Change between timepoints** — the same animals at two timepoints (for example baseline and treatment): the change in each group with a paired t-test (mean change, 95 % CI, dz) or Wilcoxon signed-rank test, and the groups compared on their changes. Each animal's two values are joined by a line.
- **Two-factor ANOVA** — two design factors (for example genotype × treatment) or a factor and sex: main effects and interaction with Type III sums of squares (unequal group sizes allowed; every combination needs an animal), F, p and partial η².
- The time course of the bins with a habituation ratio, the behavior composition, transition matrices and their difference, mean floor maps with a shared colour range and difference maps, and every animal's ethogram.

The tests were checked against SciPy and statsmodels. Time bins as a repeated factor, more than two factors or covariates need a model outside the app: use the per-animal table of the study export.

## Measures

| Measure | Definition |
|---|---|
| Rearing episodes · time · % · onsets · onsets/min | Episodes overlapping the window; onsets seen inside it |
| Complete rears · median duration · median peak neck height | Rears whose start and end are both seen |
| High rearing | Rearing with the neck > 0.8 BL (not a wall-contact classification) |
| Latency to first rear / grooming (with status) | observed, ongoing, onset unknown, gap before onset, right-censored |
| Grooming time · % · episodes · onsets · face · body · face→body · body→face | Face and body grooming |
| Walking · turning (time, %, onsets), walking speed, turning rate, trunk speed, distance (BL) | |
| Sniffing (residual), immobility (exploratory) | Descriptive |
| Agreement with human labels | Only when imported |
| Quality | Scored, unscored and interpolated time, pose coverage, edits |

## Exports

Per analysis: time bins, transitions, bouts, frame labels (automatic, reviewer, analysed label and features), `raw14.csv` (3D skeleton, mm), `spatial_cells.csv`, `spatial_review.html` (an offline interactive page with the 3D skeleton, maps with their style and the signals; English or Chinese; no video or file paths), and the agreement tables when human labels exist. With uneven timing, the frame tables add `frame_duration_s`. Study export (Mac): `OFS_group_measures.csv`, `_group_tests.csv` (every test of both families, against the reference and between all pairs), `_per_animal.csv` (one row per animal and timepoint with every measure, for Prism's indexed import, R or SPSS), `_group_bins.csv`, `_group_composition.csv`, `_group_transitions.csv`, `_group_spatial.csv`.

## Limits

- Depth comes from one camera: the floor path and anything that depends on distance from the camera are less certain than heights and left–right positions. Centre and wall time cannot be measured from the side; supported and unsupported rears are not separated.
- The rules were checked by eye on side-view videos; validate them on your own videos with the human-label import.

## References

- Lever C., Burton S., O'Keefe J. (2006) Rearing on hind legs, environmental novelty, and the hippocampal formation. *Rev Neurosci* 17:111–133.
- Sturman O., Germain P.-L., Bohacek J. (2018) Exploratory rearing: a context- and stress-sensitive behavior recorded in the open-field test. *Stress* 21:443–452.
- Kalueff A.V. et al. (2016) Neurobiology of rodent self-grooming and its value for translational neuroscience. *Nat Rev Neurosci* 17:45–59.
- Gosztolai A. et al. (2021) LiftPose3D, a deep learning-based approach for transforming two-dimensional to three-dimensional poses in laboratory animals. *Nat Methods* 18:975–981.
- Sturman O. et al. (2020) Deep learning-based behavioral analysis reaches human accuracy and is capable of outperforming commercial solutions. *Neuropsychopharmacology* 45:1942–1952.
- Friard O., Gamba M. (2016) BORIS: a free, versatile open-source event-logging software for video/audio coding and live observations. *Methods Ecol Evol* 7:1325–1330.
