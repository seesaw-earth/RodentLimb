# RodentLimb — App Store Connect metadata (English, U.S.)

Copy each block into App Store Connect › your app › the matching field. Character limits are
noted; every block below was checked against them.

| Field | Value |
|---|---|
| App name (≤ 30) | RodentLimb |
| Subtitle (≤ 30) | Mouse limb pose & motor tests |
| Bundle ID | com.ziqingshi.rodentlimb |
| SKU | rodentlimb-ios |
| Primary category | Utilities (secondary: Education) |
| Price | Free |
| Support URL | https://seesaw-earth.github.io/RodentLimb/support.html |
| Marketing URL | https://seesaw-earth.github.io/RodentLimb/ |
| Privacy Policy URL | https://seesaw-earth.github.io/RodentLimb/privacy.html |
| Copyright | © 2026 Ziqing Shi |

## Promotional text (≤ 170)

On-device paw, nose and tail-base tracking for tail suspension, cylinder and gait tests. Change any parameter and results update instantly. No account, no upload.

## Keywords (≤ 100, comma-separated, no spaces)

mouse,rodent,gait,tail suspension,cylinder test,pose,behavior,neuroscience,paw,stride,research

## Description (≤ 4000)

RodentLimb analyzes mouse behavior videos at the level of the limbs, entirely on your iPhone or iPad. A pose model finds the four paws, the tail base, the nose and the mouth in every frame. The app then scores three widely used motor and behavior tests.

TAIL SUSPENSION
• Immobility time and %, over minutes 2–6 by default
• Latency, number and duration of immobility bouts, per-minute profile
• Tail-climbing flag and an estimated hindlimb clasping score

CYLINDER TEST
• Left, right and both-paw wall contacts during rearing
• Contralateral use and asymmetry index relative to the lesioned hemisphere
• Replay every contact and correct its label; your edits are kept

GAIT ANALYSIS
• Stance, swing, stride length and frequency, duty factor
• Base of support, step length, print position
• Interlimb phase, coupling strength, regularity index, gait pattern (walk, trot, gallop, bound)
• Nose and tail-base lateral sway
• Speed-matched values at a common reference speed, plus straight-walking and run-end filters

BUILT FOR RESEARCH WORKFLOWS
• Import one or many videos from Photos or Files; they are processed in a background queue
• The model runs once per video; thresholds, windows and calibration can be changed afterwards and results update instantly
• Review player with keypoints drawn on the video, frame-by-frame scrubbing and playback speeds
• Measures in body lengths, so settings carry over between cameras; optional cm calibration
• Group comparison with every animal shown
• English CSV exports and a methods paragraph listing your parameters and references

PRIVATE BY DESIGN
No account, no network connection, no analytics. Videos and results stay on your device until you share them. The source code is public, and a full user manual is online in English and Chinese.

Interface languages: English and Simplified Chinese.

Research use: automated scores support, but do not replace, blinded review of the video. Validate each setup against manual scoring.

## What's New in This Version (≤ 4000)

1.5
• New task: open field filmed from the side. A new side-view pose model tracks the nose, both ears, four paws and tail base, reconstructs a 3D skeleton and labels rearing, face and body grooming, walking and turning frame by frame
• 3D & Space: the 3D skeleton, path / dwell / speed maps and frame signals, in step with the video
• Heatmaps with a choice of palette, smoothing, colour scale and colour range (automatic, percentile or fixed), so maps can be compared across videos
• Import human scoring (including BORIS) and see its agreement with the automatic labels (accuracy, Cohen's κ, F1 per behavior)
• Videos with uneven frame timing: every frame keeps its own timestamp, and durations, time bins and speeds use the real frame lengths
• Mac: side-view results by experimental group — Welch or rank-based tests against a reference group or between all pairs (Holm-adjusted), ANOVA / Kruskal–Wallis, change between two timepoints in the same animals, two-factor ANOVA, effect sizes, results written out to copy, time course, composition, transitions, group and difference maps, and per-animal export tables
• Offline interactive report (HTML) and 3D coordinates in the export

## App Privacy (App Store Connect › App Privacy)

- Data collection: **No, we do not collect data from this app.**
- Result shown on the App Store: "Data Not Collected".

## Age rating questionnaire

Answer **None** to every content question. There is no unrestricted web access (the help links open Safari) and no user-generated content sharing → rating 4+.

## Export compliance

The app uses no encryption beyond the operating system's (`ITSAppUsesNonExemptEncryption = NO` is already set in the project).

## Screenshots (6.9" iPhone required; 13" iPad required because the app supports iPad)

Capture real screens, ideally with a cohort of 3–4 sessions loaded:

1. Home: "Limb pose & motor behavior"
2. Tail suspension Summary: immobility numbers and motion chart
3. Cylinder Review: video with keypoints and the contact list
4. Gait Summary: footfall pattern and gait pattern
5. Gait Measures: speed-matched values and phase dials
6. Data tab, group comparison
