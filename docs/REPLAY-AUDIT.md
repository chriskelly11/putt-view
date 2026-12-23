# C++ replay engine audit (2026-12-23)

Audit of `replay/` against its source and the original plan. No code was changed. Branch `feature/v0.5-camera-foundation`. Line numbers refer to that branch.

**Summary:** a working coordinate replay. It recomputes math from ball positions the phone already logged. It contains no ball detection or putt classification, cannot read video, and does not run on the iPhone.

## 1. Algorithms implemented in C++
All math is in `replay/src/core.cpp` (196 lines).

| Algorithm | Where |
| --- | --- |
| Timestamp cleanup: drop exact duplicates, reject non-monotonic | `core.cpp:111-127` |
| Fit window: estimated onset (else first motion) to onset + 0.2 s | `core.cpp:129-133`; default `core.hpp:81` |
| Sample selection: analysed frames with a logged ball position | `core.cpp:137-143` |
| Gap and irregular-timing checks (median interval, 1.5× gap, 25% spread) | `core.cpp:145-156` |
| Least-squares linear velocity (x and y independently) | `core.cpp:80-95` |
| Signed direction vs measured target axis | `core.cpp:74-78`, `164-168` |
| Scale: measured px/m, or estimate from median ball diameter | `core.cpp:170-192` |
| Baseline comparison by attempt ID | `io.cpp:507+` |

`FrameView` (`core.hpp:50-67`) is a non-owning pixel container defined for future use. No algorithm calls it.

## 2. Inputs
- An extracted export folder, not the ZIP (`main.cpp:55-57`).
- `manifest.json` (`io.cpp:285-311`): only `session.geometry.targetDirectionBuffer` and `session.notes.calibrationValid`.
- `events.csv` (`io.cpp:320-324`): `clip_id`, `attempt_id`, `estimated_onset_s`, `first_motion_s`.
- `frames.csv` (`io.cpp:326-357`): `pts_value`/`timescale`/`pts_s`, `analyzed`, `ball_x_px`, `ball_y_px`, `ball_diameter_px`.
- Optional `calibration.json` `{"px_per_m": N}` (`io.cpp:400-416`).
- Not read: video segments, `tracks.csv` (v0.4 follow-through, `Packages/PuttCore/Sources/PuttCore/SessionExport.swift:239`), `attempts.csv`, `references.csv`.
- Manual saves (no attempt ID) are skipped (`io.cpp:367-369`).

## 3. Measurements and method
Per attempt with a clip:
- **Interval speed:** least-squares slope of position vs time over the 0.2 s window. Always px/s; m/s only with a scale (`core.cpp:158-162`, `185-192`).
- **Direction:** signed angle from the target axis to the fitted velocity, positive = clockwise in buffer coordinates (`core.cpp:164-165`).
- Fit window, valid sample count, rejection reason (`no_onset`, `too_few_samples`, `no_motion`, …), quality flags (`core.hpp:25-34`).
- Outputs: `results.csv`, `results.json`, optional `compare.csv`.
- Not produced: counted/missed outcome, onset estimate (read from the phone), curve fit, distance, deceleration.

## 4. Video or CSV
**CSV only.** No decoder in `replay/`, no dependencies in `CMakeLists.txt`. Decoding is intended to stay outside the core (`docs/replay-bridge.md:48-49`). The header states "tests the math, not the pixel detector" (`core.hpp:3-5`).

## 5. On the iPhone
**No.** `CMakeLists.txt:2`: "not referenced by project.yml". The Swift bridge is "design only" (`docs/replay-bridge.md:1-5`). All phone logic is Swift.

## 6. Analysing the 17-putt export
**Partly.** Extract the ZIP, then `putt-replay <folder> --scale ball-diameter` gives per-putt speed (px/s, plus an estimated m/s flagged as an estimate), sample counts and timing flags.

Limits:
- No direction: aim was "any", so the manifest has no target axis (`io.cpp:297-302`).
- Cannot say why a putt counted or would miss; cannot re-detect.
- `frames.csv` holds ball positions only on analysed frames where the classifier held a current ball (`CameraController.swift`: `analyze ? engine.classifier.currentBall : nil`). Post-count coverage depends on classifier state; `tracks.csv` is not read.
- Never run on a real export: all CTests use synthetic fixtures (`CMakeLists.txt:30-62`, `tests/fixtures/make_fixtures.mjs`).

## 7. Calibration
- None required to run (diagnostics only, px/s; `core.cpp:188-191`).
- For m/s: a measured `px_per_m` in `calibration.json` (no tool exists to measure it, and Setup's lens-height and visible-distance measurements are not used), or `--scale ball-diameter` (assumes 42.67 mm, `core.hpp:84`; flagged per result).
- For direction: an aim (arrow or learned) set on the phone before the session.

## 8. Missing before offline detection and tracking experiments
1. A video decoder (FFmpeg or Media Foundation) feeding grey frames from the exported H.264 segments (`PuttingSim/Models/SessionExporter.swift:39-57`).
2. A C++ port of the ball detector: `PuttingSim/Detection/BallDetector.swift` (395 lines; lives in the app target, not PuttCore).
3. A C++ port of the classifier: `Packages/PuttCore/Sources/PuttCore/StrokeClassifier.swift` (724 lines) and `CountingEngine.swift` (56 lines).
4. Swift ↔ C++ parity tests on identical frames, timestamps and settings (gate in `docs/replay-bridge.md:29-39`). Not started.
5. A harness to sweep parameters across sessions and score counted, missed and false counts against labels.
6. Labelled ground truth: unsaved misses leave no clip, and manual saves are skipped today (`io.cpp:367-369`).
7. Per-frame exposure state in the export, if exposure is to be part of replay.

## 9. Against the original plan
| Plan item | Source | Status |
| --- | --- | --- |
| Portable C++17 library, CMake, CTest | `docs/Putting-v0.3-Claude.md:85` | Implemented |
| Observations, frame view, calibration, flags, typed results; no platform APIs in core | `:85` | Implemented (frame view unused) |
| OpenCV evaluated, optional | `:85`, `docs/replay-bridge.md:41-49` | Implemented (not used) |
| Windows CLI on the same schema; ID, timestamp, gap, unit, calibration checks | `:86` | Implemented |
| Interval speed, signed direction, window, samples, rejection; diagnostics only without scale | `:86` | Implemented |
| Required tests (2 m/s / 0° roll, mirrored, irregular timing, invalid scale, duplicates, end-to-end fixture, baseline by ID) | `:87` | Implemented (synthetic only) |
| Swift bridge, buffer ownership, parity rules | `:88`, `docs/replay-bridge.md` | Documented, not implemented |
| "v0.5 port proven math to shared C++ with iOS/Windows replay parity" | `:92` | Not done. v0.5 became the camera foundation after `docs/TRACKING-AUDIT.md` |
| Detector or classifier in C++ | not in Checkpoint C scope | Not planned yet (the offline video replay pass) |

## Open decision
Port the detector and classifier to C++ first (CLAUDE.md: "Portable C++ math first; future iOS integration only after parity"), or run the existing Swift detector and classifier over decoded clips as an interim harness to start tuning sooner.
