# Logging spec: data that makes the putting algorithm better

**Goal:** every putt the app sees becomes a labeled example we can measure, replay and learn from. The best putting algorithm on Apple devices comes from a large set of real putts with known right answers, so the app must record (1) what the camera saw, (2) what the algorithm decided, and (3) what actually happened.

Priority: **P1** = v0.3 (next build) · **P2** = v0.4–0.5 · **P3** = later phases.

## 1. Ground truth: what actually happened

These labels turn raw data into something we can score the algorithm against. Without them we only know what the algorithm thinks.

| Data | Why it matters | How we get it | Priority |
| --- | --- | --- | --- |
| Manual + (missed putt) with the detector's state at that moment | Shows *why* a putt was missed: no ball seen, wrong cutoff, ball never armed | Log the last 2 s of detector stats when + is tapped | P1 |
| Manual − (false count) with the detector's state | Shows what fooled it: hand pickup, putter, lighting | Same: last 2 s of stats when − is tapped | P1 |
| Per-putt tag: good / false / missed / unsure | Quick labeling after a session | Swipe on a putt in History | P2 |
| Reference speed from a ramp release (known height) | Checks speed accuracy with no putter variation | Pick "Ramp height" before rolling; logged on each putt | P2 |
| Reference speed from Mevo+ or a side-view camera | Independent speed check | Type the value onto a putt in History | P2 |
| Made / missed at a physical target, and where it stopped | Checks distance and direction predictions | Tap the outcome after the putt | P3 |

## 2. Per putt: what the algorithm saw and decided

One record per counted putt (and per cancelled arm), written to `putts.jsonl`.

| Data | Why it matters | Priority |
| --- | --- | --- |
| IDs and times: session, putt number, rest start, departure (sub-frame), count time | Lines everything up; departure time anchors speed | P1 |
| Ball at rest: center (px), diameter (px), roundness, brightness vs. mat | Diameter is the ruler (42.67 mm ball); roundness and contrast show detection quality | P1 |
| Ball track, per frame: time, x, y, diameter, fill, elongation (blur), lost/occluded flag | Raw material for speed, direction, deceleration and skid | P1 |
| Launch speed (px/s and mm/s), direction (degrees), distance and time tracked, fit error | The first real measurements, plus how much to trust them | P1 |
| Deceleration early vs. late in the roll | First skid-to-roll signal | P2 |
| Frames tracked, dropped frames during the track, biggest gap | Tells us when a measurement is unreliable | P1 |
| Why tracking ended: left frame, stopped, lost, occluded | Shows where the tracker breaks | P1 |
| Vision trajectory: seen, points, confidence | Decides whether Apple's detector is worth using | P1 |
| Cancelled arms (Ready → back without a count) and why | Near-misses of false counts | P1 |
| Small image crops: ball at rest plus 3–5 frames of the roll | Training data for a Core ML ball detector later | P2 |

## 3. Per session: conditions that change the results

Written to `session.json` at start and whenever something changes.

| Data | Why it matters | How we get it | Priority |
| --- | --- | --- | --- |
| Device model, iOS version, app version, detector version and all tunables | Compares results across builds and phones | System APIs + app constants | P1 |
| Camera format: resolution, requested vs. actual fps, binned, field of view | Accuracy depends on it; shows what the phone really sustains | AVCaptureDevice.Format | P1 |
| Exposure time, ISO, focus position, white balance, locked or not | Motion blur and noise depend on these | AVCaptureDevice | P1 |
| Phone tilt (pitch and roll from straight down) | Tilt distorts scale and direction; tells the user to level the mount | CoreMotion gravity vector | P1 |
| Mat brightness, noise in the empty box, flicker | Lighting quality vs. detection quality | From the learned empty box | P1 |
| Heat level and camera pressure, battery and charging | Explains frame drops and slowdowns | ProcessInfo.thermalState, systemPressureState, UIDevice | P1 |
| Mat type, ball color/brand, lighting notes | Context for comparing sessions | Short setup form | P2 |
| Camera height above the mat | Real-world scale without a ruler | Typed in, later from LiDAR | P2 |
| Target line (drawn on screen) | Direction relative to the aim line, not the camera | Drag an arrow | P2 |
| Calibration sheet (known-size printed board) | Precise scale and perspective correction | Photograph once per setup | P3 |

## 4. Raw clips for offline replay (the biggest lever)

| Data | Why it matters | Priority |
| --- | --- | --- |
| Short clip per putt: 1 s before to 2 s after, at the capture frame rate | Lets us re-run any new algorithm on old putts and score it against the labels, building a regression test set on the PC | P2 (toggle, since clips use storage) |
| Per-frame timestamps and camera settings beside each clip | Correct timing and blur analysis offline | P2 |

## 5. Later phases

| Data | Phase |
| --- | --- |
| Putter markers: positions per frame, face angle, path, impact time and location | Putter tracking |
| LiDAR distance to the mat (setup only) | Calibration |
| Simulator inputs and outputs: green speed, slope, predicted vs. actual result | Simulator |

## File format and export

- `Documents/logs/<session-id>/session.json`: session context (section 3).
- `Documents/logs/<session-id>/putts.jsonl`: one JSON object per line per putt, cancelled arm or manual correction (sections 1-2).
- `Documents/logs/<session-id>/clips/`: optional raw clips (section 4).
- An **Export** button shares a session folder as a zip (AirDrop, Files, email), and the folder is also visible in the Files app.
- Every record carries `schemaVersion`, so old logs stay readable as fields are added.
- Everything stays on the phone unless the user exports it.
