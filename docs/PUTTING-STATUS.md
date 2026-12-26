# Putting tracker status

Read this first on resume, then only the relevant ticket in `docs/Putting-v0.3-Claude.md`. Verify every claim here against `git log` before relying on it.

## Where things are

| Item | Value |
| --- | --- |
| Branch | `feature/v0.3-research-alpha` (not merged; `main` untouched) |
| Baseline / rollback | `261ee40` on `main` (v0.2) |
| Checkpoint A | tested SHA `3c4ed8f` (CI run 50717221047) |
| Checkpoint B | tested SHA `62e0a64` (CI run 50719705102) |
| Checkpoint C | tested SHA `444951b` (CI run 50721859621) |
| v0.4 field fixes | branch `feature/v0.4-field-fixes` (from v0.3, not merged); see "v0.4 field fixes" below |
| Tracking audit | `docs/TRACKING-AUDIT.md` (2026-12-22): why normal putts are missed, limits, fix plan. No code changed |
| C++ replay audit | `docs/REPLAY-AUDIT.md` (2026-12-23): what `replay/` does today (coordinate math only), what is missing for offline detection experiments. No code changed |
| v0.5 Pass A camera foundation | branch `feature/v0.5-camera-foundation` (from the audit commit `7f14fca`, not merged); see "v0.5 Pass A" below |
| v0.6 counting fixes | same branch, commit `25c100b`, app version 0.6.0 (4); see "v0.6 counting fixes" below |
| v0.7 putt table | same branch, commit `35af285`, app version 0.7.0 (5); see "v0.7 putt table" below |

## Checkpoint A: count bug fix + camera-first overlay

**Tested SHA:** `3c4ed8f` (code). The docs-only commit after it is built in the CI run listed in the handoff.

**What changed**
- Counting moved out of `BallDetector` into `Packages/PuttCore` (pure Swift). `BallDetector` now only reports ball-like candidates, in buffer pixels, across an ROI of the square plus 2 square-widths of padding, so the ball is followed after it leaves the square.
- `StrokeClassifier`: search → settling → armed (Ready) → candidate (Tracking) → confirmed → waitReset. Capture timestamps only. The thresholds are all in `ClassifierConfig`, measured in ball diameters. A stroke is confirmed at ≥1.25 diameters forward, ≥2 real displaced observations and straightness ≥0.7, within 60° of the target arrow if one is set. Loss, leaving the square or a timeout never confirm on their own.
- `CountLedger` is append-only. Confirmed attempts are unique by attempt ID, so a duplicate callback can't double count. Manual ± corrections carry a reason and the attempt ID.
- `LegacyCounter` is a port of v0.2's state machine. It is selectable as a fallback (More → Counting) and runs side by side in the logs.
- `CountingEngine.process` + `CountingEngine.apply` are the production decision path, used by both the app and the tests.
- Overlay: status/count on the top edge, controls on the bottom, details in a collapsed drawer. `OverlayLayout` keeps the square plus one ball radius clear; the square is moved, never shrunk. A single `PreviewMapping` handles the detector ROI, square, ball marker and track, and is cross-checked at runtime against the preview layer (the drawer shows the difference; above 2% the app falls back to the layer and says so).
- Pause, target arrow, needs-review flag, event-log export (`decisions.csv`, `attempts.csv`, `ledger.csv`, `meta.json`).

**Evidence**
| Kind | Result |
| --- | --- |
| Local (Windows) | No Swift toolchain on this PC, so no local run. |
| CI `swift test` (PuttCore) | 38 tests, 0 failures, run 50717221047 on `3c4ed8f`. All traces are synthetic, at 30/60/120/240 fps with and without ±35% timestamp jitter. |
| CI iPhone build (unsigned IPA) | Succeeded, run 50717221047, artifact `PuttingSim-unsigned-ipa` (340,597 bytes). No compiler warnings from app code. |
| Simulator | Not run (no screenshots). |
| Physical device | Pending: Chris's Duo smoke test below. |

Covered synthetic scenarios: key sequence (place → Ready → nudge → Ready → soft putt → return = 1), entry and continuous adjustment, post-Ready nudge then stop, pickup, hand cover, shadow, one-frame jump, camera bump (armed and mid-candidate), practice stroke (visible and hidden ball), slow/medium/firm and off-line putts (0°, 30°, 45°), slow steady roll, two consecutive strokes, return pass that stops in the square, wrong direction, duplicate callback, manual correction, pause, and onset vs confirmation with ~250 ms decision latency. v0.2 false counts are reproduced on the same traces (hand cover, nudge out of the square, pickup).

**Open device checks (Chris)**
- Duo: square corners and ball circle line up on the real ball (drawer "mapping" line should be well under 2%); toggling the drawer doesn't reset the session.
- 10 adjustments before Ready, 10 after Ready, 10 pickups, 10 practice strokes: target 0 false counts.
- 10 soft, 10 medium, 10 firm including off-line starts: target 30 counts, no duplicates from return passes. Record misses and extras separately.
- Report fps from the drawer and export the event log after the session.

**Known risks**
- At 30 fps a very firm putt may give only 2–3 observations inside the ROI. Too few gives Needs review, not a count; check the firm putts.
- A ball-sized white putter head can still be mistaken for the ball.
- Thresholds are provisional and tuned only on synthetic noise.

## Checkpoint B: setup, automatic clips, hands-free session, Windows export

**Tested SHA:** `62e0a64`. CI run 50719705102: `test-core` 53 tests, 0 failures; iPhone build succeeded; artifact `PuttingSim-unsigned-ipa` 641,706 bytes.

**What changed**
- **PV-035 Setup** (More → Setup). Capture modes come from the active camera's reported formats (`CaptureModeCatalog`: 1080p 30/60/120/240 and 4K 30/60/120, picking unbinned, then the lowest sufficient max fps, then the widest field of view). Unsupported modes are disabled with a reason; nothing changes until **Apply**; selected and delivered fps are both shown and exported. Also on the sheet: research recording toggle (off by default), diagnostic/rejected clips toggle, spoken prompts, measurements in inches or cm with "mark current" validity (any change to the square, mode, zoom or height invalidates it), a tracking-area guide for rehearsal and "framing confirmed", and free or guided practice (10 slow / 10 medium / 10 firm). No model-name conditionals; no assumed height, distance, zoom or target direction.
- **PV-033 Automatic clips** (`ResearchRecorder` + PuttCore `ResearchCaptureModel`). Rolling 2 s AVAssetWriter segments of the original camera frames: H.264, or HEVC for 4K above 60 fps; 0.5 s keyframes; no frame reordering. The next writer is prepared off the frame queue, and frames are appended before any analysis. Each attempt pins history from its first motion. On close, a clip is a time range over the original segments plus a per-frame mapping, with no re-encode: pre-roll 2 s, post-roll 2 s, one clip per attempt ID. Completeness, missing pre/post, gaps and an impact-window check (±0.25 s around the estimated onset) are recorded. Clip JSON is written atomically; "Saved" is announced only after it is on disk. Pending clips become `incomplete` after a crash or restart (recovered on next launch), never deleted. A free-space check stops recording below 1 GB while counting continues. Rejected clips are kept only in diagnostic mode, under a 500 MB cap. "Save recent attempt" keeps the last 12 s.
- **PV-034/038 Hands-free session and export.** Optional spoken prompts (Ready, Saved, block changes, failures). Guided blocks advance on count changes. Review sheet: "was a putt" / "not a putt" go through the ledger; block reclassification is logged separately. The app backgrounding interrupts recording and it resumes on return. **End & export** finishes clips and writes one ZIP via `NSFileCoordinator` to Files > Putt Counter > exports, then starts a new session. The ZIP holds `manifest.json` (written last), events.csv, frames.csv, references.csv, ledger.csv, decisions.csv, attempts.csv, reclassifications.csv, README.txt and the referenced `segments/*.mov`. Export failure keeps the session and clips.
- **Windows check:** `tools/Verify-PuttSession.ps1` (PowerShell 5.1 and 7) checks files, the manifest inventory and sizes, unique IDs, frame counts, pts = value/timescale, increasing timestamps, clip ranges, missing segments and reference pairing, plus an optional `-Decode` via ffprobe. `tools/Test-VerifyPuttSession.ps1` is its self-test on a synthetic fixture.

**Evidence**
| Kind | Result |
| --- | --- |
| Local (Windows) | `tools/Test-VerifyPuttSession.ps1`: 9/9 cases pass (valid folder, valid ZIP; missing segment, timescale tamper, swapped frames, frame-count mismatch, duplicate clip, unknown reference, missing manifest all fail as expected). No Swift locally. |
| CI `swift test` | 53 tests, 0 failures (run 50719705102), including 12 capture/export and 3 setup tests: pre/post windows at 30/60/120/240 fps, segment boundaries, drops/gaps, failed segment, interrupt/end, one clip per ID, rejected-clip cap, manual save, export round-trip through the verifier and its tamper cases. |
| CI iPhone build | Succeeded, run 50719705102, `PuttingSim-unsigned-ipa` 641,706 bytes. |
| Simulator | Not run. |
| Physical device | **Pending**: nothing in B has run on a phone yet. AVAssetWriter segment rotation, mode switching, real frame drops, thermal behaviour and Files/ZIP export are all untested on hardware. |

**Open device checks (Chris)**
- Duo, then 17 Pro Max: smoke test three putts on each with research recording on, End & export, run the Windows verifier with `-Decode`, then open the first, middle and last clip before collecting more.
- On the best stable mode: 20 consecutive hands-free putts; target 20 matched, playable, complete clips with real pre/post history and the club and ball visible. Verify "Save recent attempt" separately.
- Record device, height, framing, selected vs delivered fps, failures and the Windows decode result.

**Known risks**
- 120/240 fps modes skip Vision and may raise the analysis stride. Watch "Stride" and "camera drops" in the drawer.
- 4K above 60 fps relies on HEVC hardware encoding; untested on hardware.
- Segment files are hard-linked into the export staging folder (same volume). The ZIP size grows with history; the cap/minimum-free rules only cover recording.

## Checkpoint C: Windows replay foundation (PV-041)

**Tested SHA:** `444951b`. CI run 50721859621 passed every job: `replay-cpp` on windows-latest (MSVC 19.52) and ubuntu-latest (GCC 15.2), CTest 6/6 on each with 0 compiler warnings (/W4 and -Wall -Wextra -Wpedantic). On the Windows runner the export verifier self-test also passed 9/9. The same run built the iPhone app and passed `test-core` 53/53.

**What it is**
- `replay/`: portable C++17 with no dependencies and no link to the iOS targets. `puttreplay_core` defines timestamped `Observation`s (integer PTS kept), a non-owning `FrameView` (stride, format, lifetime rule), `Calibration` (scale source, target axis, setup validity), quality flags and a typed `AttemptResult`. It does no file I/O and uses no platform APIs. `puttreplay_io` reads the B export schema (manifest/events/frames), writes results.csv/json and compares a baseline by attempt ID. `putt-replay` is the CLI.
- It reports per attempt: interval speed (least squares over a 0.2 s window from the estimated onset), signed direction relative to the measured target axis, the fit window, valid samples, and the rejection reason or flags. Without a valid physical scale (measured `calibration.json` or the explicit, flagged `--scale ball-diameter`) the output is diagnostics only. The output labels this as coordinate replay that tests the math, not the detector, and says interval speed is not Mevo+ launch speed.
- Checks: schema version, time units, pts vs value/timescale, duplicate attempt IDs, duplicate timestamps (dropped and flagged), non-monotonic timestamps (rejected), gaps and irregular timing, missing frames for clips.

**Evidence**
| Kind | Result |
| --- | --- |
| Local (Windows) | No CMake or compiler on this PC, so nothing built locally. Fixture generator `node replay/tests/fixtures/make_fixtures.mjs` ran locally and wrote the expected values with an independent JS implementation. |
| CI CTest (Windows + Linux) | `unit_core`: straight 0.4 m over 0.2 s → 2.000000 m/s and 0° (1e-9); mirrored ±7° starts; reversed target axis; irregular timestamps (exact); invalid scale (0, −5, NaN) and no scale give diagnostics only; duplicate dropped; non-monotonic rejected; too few samples; no onset with first-motion fallback; stride frames vs real gaps; no target; ball-diameter estimate; FrameView stride. `unit_io`: JSON/CSV, fixture vs expected, output round trip, regression and lost-coverage detection, bad calibration files, duplicate attempt ID and unit mismatch, missing files. `e2e_basic_calibrated`: exported schema → results.csv/json → baseline compare, 0 regressions. `e2e_noscale_diagnostics_only`. `e2e_detects_regression` (must exit nonzero, does). `e2e_rejects_missing_folder`. |
| Real sessions | None yet. All fixtures are synthetic coordinates (no footage). |

Sample replay of `session_basic` from the Windows runner: attempt 1 → 2.0000 m/s +0.00°; 2/3 (mirrored) → 1.5000 m/s, +5.00° and −5.00°; 4 (jittered 120 fps) → 2.0000 flagged irregular_timing; 5 → duplicate dropped; 6 → rejected too_few_samples; 7 → rejected no_clip_frames.

**Resume point / next for C:** replay a real B export once Chris has one (run the verifier first). Add a measured `calibration.json` (tape or a known mark on the mat) and keep each `results.csv` as the next baseline. The Swift bridge, buffer ownership and parity gate are in `docs/replay-bridge.md`; nothing is integrated into iOS.

## v0.4 field fixes (branch `feature/v0.4-field-fixes`)

**Field report (Chris, Duo then 17 Pro Max):** with the aim arrow set, putts often showed Ready but never counted; with aim = any, counting was accurate. The cyan path line flashed for a split second or not at all. Mounts differ (long side across vs along the mat), so no orientation may be assumed.

**Cause found in code (not yet confirmed on device logs):** `pushTarget()` converted the screen aim with `PreviewMapping` hardcoded to 90°, while the square used the preview layer's conversion whenever the cross-check failed. A rotated aim makes a real putt's forward progress ≈ 0 (a quarter turn) or negative, so it never reaches the confirmation distance: Ready, then no count. The path line was drawn from the candidate track, which is cleared at confirmation (~1.25 diameters), and stats only reach the UI at ~10 Hz.

**What changed**
- Aim: one conversion path. Rotation and mirroring come from the preview connection (`videoRotationAngle`, `isVideoMirrored`); the screen aim is converted through the same point conversion as the square (two points from the square's center), so it follows the layer fallback too. The ball marker, live track, path and learned arrow use the same helpers.
- Auto-aim: aim defaults to any. After 3 confirmed putts with aim = any, the app offers the median launch direction (buffer space): Use it / Flip / Not now; More → Clear learned aim. The learned arrow is drawn through the same conversion.
- Off-aim: a roll more than `maxOffTargetDegrees` (60°) off the aim that travels the confirmation distance is **Needs review** with its angle (`offTarget`), never a silent reject. Backwards (≥ `wrongDirectionDegrees`, 120°) is still a reject.
- Follow-through: after a confirmed or needs-review decision the classifier keeps following the ball until it stops, is lost (left the tracking area, which is the square plus two square-widths, not the whole frame), times out (12 s) or the next ball arms. Display and logging only; it cannot change the count (`CountingEngine.apply` only reads confirmed attempts). `tracks.csv` holds raw observations and a fitted estimate (per-axis quadratic in time over the moving part; rest points get the observed rest position) with the fit RMS.
- Path: persists with a start dot and end arrow until the next Ready; fades over 5 s after the follow-through ends if no new ball arms. Result card: Putt N · direction vs aim (or vs the nearest screen axis when aim is any) · tracked px and ≈ cm by ball size (42.67 mm; an estimate, not a calibration) · speed: not calibrated.
- Status always says why: Not counted: <reason> for 1.5 s on rejects, Needs review: <reason> for 2.5 s.
- Export: `manifest.json` `session.preview` holds connection rotation, mapping rotation, mirroring, cross-check difference, conversion used, aim setting and aim in view and buffer space (device model and selected/delivered fps were already there). `attempts.csv` gains `launch_dx, launch_dy, off_aim_deg`. The quick event log also gets `tracks.csv`.
- Replay parity: the replay library reads only `session.geometry.targetDirectionBuffer` (unchanged) and the frames/events schema (unchanged), so no fixture change was needed.

**Evidence**
| Kind | Result |
| --- | --- |
| CI `swift test` (PuttCore) | 69 tests, 0 failures, run 50923090326 on `46b2afe`. 16 new tests in `FieldFixTests`: square/marker/track/aim agreement at 0/90/180/270 × mirrored, a putt at every rotation and aim counting (30 and 120 fps), the same putt with the aim a quarter turn off → Needs review at ~90°, 75° and 100° off → Needs review with angle, 40° → counted, 170° → rejected, follow-through to rest / lost / next ball, path persistence and 5 s fade, rejected attempts not replacing the path, median aim with an outlier, nearest screen axis, quadratic fit, tracks.csv + preview record export through the verifier. All 53 earlier tests unchanged and passing. |
| CI iPhone build | succeeded, run 50923090326, `PuttingSim-unsigned-ipa` 705,481 bytes. replay-cpp passed on Windows and Linux. |
| Physical device | **Pending.** Nothing in v0.4 has run on a phone. |

**Known risks**
- A deliberate sideways reposition of more than 1¼ ball widths with an aim set now shows as Needs review (offTarget) instead of a silent adjustment. Watch for this in block 2.
- Follow-through ends at the tracking area's edge, so long putts are only tracked within about 2 square-widths of the square.
- The ≈ cm figure assumes the ball's apparent diameter at address; it is not a camera calibration.

**Device checks (Chris)**
- Mapping line in ⓘ and the new "Preview rotation … · conversion …" line, with the phone along the mat.
- 10 putts on aim = any, accept the offer, then 10 putts on the learned aim: target 20 counts, no Needs review on straight putts.
- Path visible until the next Ready; card numbers plausible.

## v0.5 Pass A: camera foundation (branch `feature/v0.5-camera-foundation`)

Spec: `docs/TRACKING-AUDIT.md` (sections on capture mode, exposure, stride and Vision). Ball detection and stroke classification are unchanged, so v0.4 stays the algorithm baseline. Research recording, exports and replay are unchanged (next pass). One commit per ticket.

**PV-501 Capture mode persistence** (`CaptureSettings.swift`, `CameraController.applyCaptureMode`, `CounterViewModel+Research`)
- The applied mode is saved (UserDefaults `captureSettings.v1`, JSON, tolerant decoding) and re-applied after the camera starts.
- A mode is offered only if one of the format's reported frame-rate ranges contains it (not just its maximum).
- After applying, the active format and frame duration are read back. A mismatch or configuration error falls back to the known-working 1080p / 30 preset with the reason.
- An unsupported saved mode falls back with a toast and keeps the saved choice for when it is available again.
- Requested, delivered (1 s window of capture time) and analyzed fps are separate, and the active format is described in Setup.

**PV-502 Runtime diagnostics** (`CameraDiagnostics.swift`, `CounterView`)
- One small line under REC in the existing top bar: delivered fps · A analyzed fps · exposure (e.g. `240 fps · A 240 · 1/1000`). It turns orange with ⚠ when a warning applies, and a tap opens the drawer. Nothing new is drawn over the square or putting area.
- The drawer's Camera section shows rates and stride; exposure, ISO, setting and plan; analysis, recorder and whole-callback time; drops by reason; thermal state; format; and plain-language warnings.

**PV-503 Exposure management** (`Exposure.swift`, `BallDetector` learning, `CameraController` exposure)
- Setup → Exposure: Auto / 1/500 / 1/1000 / 1/2000, saved with the mode.
- The plan fits the format's shutter and ISO limits and the frame interval; ISO rises to keep Auto's brightness. If ISO hits the limit and the image is more than ~½ stop darker (ratio < 0.7), a low-light warning shows in Setup, the HUD and a one-time toast.
- Time-based settling: auto runs ≥ 0.5 s and until it stops adjusting (max 2 s), then the final exposure is applied and white balance and focus are locked. Frames count from the device sync time + 0.1 s (1 s timeout, flagged).
- Mat learning starts only under the final exposure and averages ≥ 20 frames and ≥ 0.3 s. The old 12 + 20 frame counts were 133 ms at 240 fps. The averaging itself is unchanged.

**PV-504 Processing performance** (`Performance.swift`, `CameraController.captureOutput`)
- The whole callback is timed per delivered frame, along with analysis per analysed frame, recorder time and capture-to-callback delay, in bounded windows. Load = mean callback time × delivered fps.
- Stride uses the delivered interval and subtracts per-frame overhead (recorder included) from the 80% budget. It rises at once and falls only if the analysis fits 65%, re-evaluated every 0.5 s of capture time.
- The Vision trajectory request (log-only, ≤ 60 fps) is removed from the frame queue; `trajectorySeen` is always false and exports say "off".
- Drops are counted by reason, and stats reach main at most one at a time (latest wins), so a busy main thread cannot pile up work.

**Evidence**
| Kind | Result |
| --- | --- |
| CI `swift test` (PuttCore) | PV-501 run 50958294251: 78 tests, 0 failures. PV-503 run 50958969048: 93 tests, 0 failures. PV-504 run 50963669114 on `8926fbf`: 99 tests, 0 failures (30 in `CameraFoundationTests`). All earlier tests unchanged and passing. |
| CI iPhone build | Green for PV-501 (50958294251), PV-502 (50958607691) and PV-503 (50958969048); replay-cpp green on Windows and Linux in all four runs. PV-504: green, run 50963669114, `PuttingSim-unsigned-ipa` 777,457 bytes (run 50959989867 never got a macOS runner; its re-run hit a compile error fixed in `8926fbf`). |
| Physical device | First field session (2026-12-21, iPhone18,2, 1920x1080@240 requested, 230.6 fps delivered, 1/1000 s, ISO 2160, thermal nominal): 17 six-foot putts, 17 counted, 17 clips saved. Observation by Chris, not independently validated. Details below. |

**Field session 2026-12-21: C++ replay on the 17 clips (observations vs estimates)**
- Observed: confirmation 6–28 ms after estimated onset (median ~22 ms) on 5–7 ball detections. The follow-through (tracks.csv) then saw the ball for ~100 ms (~25 detections) until it left the top of the frame. 0–7 dropped frames within ±250 ms of onset per clip; 8 of 17 clips have a fully gap-free impact window.
- Estimate: speed 2.4–3.2 m/s, median ~2.7 m/s (replay, 0.2 s window) and 2.5–3.0 m/s from the follow-through. Scale comes from the ball's pixel diameter only (no calibration), so this is not a validated speed.
- Finding 1: frames.csv logs the classifier's ball only until confirmation (`classifier.currentBall` is cleared in waitReset), so the replay's 0.2 s window really fits ~20 ms. The replay should also read tracks.csv raw rows, or the recorder should log detections after confirmation.
- Finding 2 (checked on video, seg-00020 and seg-00027): the putter's two white alignment stripes are detected as a ball-sized bright region. A93 was a real putt, and the ball is clearly visible rolling away, but at contact the classifier switched to the stripes (~115 px behind the ball) and confirmed on that jump. A95 was not a putt: the putter head was set over the back of the ball at address, the ball was hidden and the stripes looked like a ball jumping, so it counted a false putt. The ball is seen still at address 1.3 s later. The real putt about 8 s later (A96) ended Needs review (lostDuringTrack) and was not counted. The total of 17 was right only because one false count cancelled one miss.
- Finding 3: the ball leaves the camera's view about 100 ms after contact. Faster putts will have fewer frames.
- Gap: the research export does not record the exposure setting or capture-mode notes. Only the event-log export does.

**Known risks**
- Exposure is planned once per learning cycle. If room light changes later, the frozen exposure stays until Relearn mat (same as v0.4's lock).
- At 1/2000 indoors ISO will often hit the limit: the image is darker and noisier, and the detector's fixed brightness offsets (+50 / +30) may find the ball less often. Watch the low-light warning; 1/1000 is the likely sweet spot.
- Stride at 240 fps depends on the real per-frame analysis cost on the phone, which has not been measured yet. The HUD's A number shows it.
- The device's exposure sync time is assumed to be on the same clock as frame timestamps (the capture session's clock). If it is not, the settle step falls back to its 1 s timeout (shown as a warning).
- Changing the exposure setting relearns the mat, so keep the square empty or the ball still for about a second.

**Device checks (Chris)**: see `docs/TEST-PROTOCOL.md` "Block 0: Camera check (v0.5)".

## v0.6 counting fixes (branch `feature/v0.5-camera-foundation`, version 0.6.0 (4))

Goal: a count you can trust on any putter. Driven by the 2026-12-21 field session (A93 counted by following the putter's stripes, A95 a false count with the putter over the ball, zigzag path line).

**What changed**
- No teleporting: a ball leaving the address starts from rest, so its first displaced observation must be within max(1 diameter, 120 diameters/s × time since it was last seen at the address). A putter feature that appears ~1.75 diameters away 4 ms after contact can no longer start an attempt. New `ClassifierConfig` fields: `launchMinStepDiameters`, `launchSpeedDiametersPerSecond`.
- Must keep moving: a count (or off-aim review) also needs the ball to travel `confirmTravelDiameters` = 0.5 beyond its first displaced point. Something that appears displaced and then sits still or comes back never counts.
- Hidden is not moved: while a track is not progressing, a ball seen back at the address ends it (returnedToAddress). If the tracked object stalls and its track began while the ball was hidden, the app looks for the ball again instead of settling a new address on that object.
- Track switch: if the tracked object is not moving away and a ball-sized object is leaving the address farther along (within launch reach), the attempt follows it (`trackSwitched`, same attempt ID).
- Putter-agnostic: none of these rules know what the putter looks like.
- Detector: brightness-weighted sub-cell centre and area-based diameter (the bounding-box midpoint moved in ~4 px whole-cell steps, which made the path zigzag). On clip seg-00020 (A93, offline Python emulation, not the app), sideways wobble fell from 0.67 to 0.20 px SD.
- Recording: frames.csv logs the follow-through ball after a count, so a clip keeps the whole roll (the replay's 0.2 s window is now really filled).
- Path line drawn from a 3-point moving average; exports keep raw observations.

**Evidence**
| Kind | Result |
| --- | --- |
| Local | No Swift toolchain in the cloud container. Detector centre change checked with a Python emulation on one recorded clip (above). The classifier could not be replayed on the recorded session: frames.csv stores only the chosen ball, not every candidate. |
| CI `swift test` + build | Run 51864004550 on `25c100b`: 105 tests, 0 failures (all 99 earlier tests unchanged and passing); iPhone build green, `PuttingSim-unsigned-ipa` 779,119 bytes; replay-cpp green on Windows and Linux. New `PutterFeatureTests` (synthetic, modelled on A93/A95, 30–240 fps): stripes behind the ball at contact → counts once following the ball, with and without aim; putter over the ball at address → no count, then a real putt counts; displaced-and-still object → no count; follow ball reported after a count; path smoothing. |
| Physical device | **Pending**: tonight's test (TEST-PROTOCOL "Block 6"). |

**Known risks**
- If the putter covers the ball for 0.7 s or more with a bright ball-sized feature inside the square, the app can still settle on that feature (as before). The stricter rules make a count from it less likely but not impossible. Block 6 tests this directly.
- Area-based diameter reads slightly smaller when the ball is partly covered, which changes the size checks a little compared with v0.5.
- Diameter tolerance (35%) is unchanged; the A93 stripes were 25% smaller than the ball, so size alone does not reject them on this putter.

## Data schema
**Checkpoint A event log (More → Export event log), schemaVersion 1**
- `decisions.csv`: time_s (capture PTS), from, to, attempt_id, confidence, movement_diam, reason.
- `attempts.csv`: attempt_id, outcome (confirmed/rejected/needsReview), reason, estimated_onset_s, first_motion_s, decision_s, decision_latency_s, forward/path diameters, straightness, observations, confidence, address px/diameter/noise/jitter.
- `ledger.csv`: kind (auto/manualAdd/manualRemove), attempt_id (negative = v0.2 fallback), wall_time, estimated_onset_s, confirmation_s, reason.
- `meta.json`: app version, counting mode, units, classifier config, target direction, device identifier, mapping check, fps, buffer size.

**Checkpoint B session ZIP, schemaVersion 1** (see the README.txt inside each export)
- `manifest.json`: session, build, device, classifier and capture config, actual camera mode (requested/delivered fps, codec, lens, zoom, exposure), geometry with calibration validity and target direction, thermal summary, notes (mapping check, stride, processing ms, drops, memory), segment list, file inventory. Timing: seconds of capture PTS.
- `events.csv`: one row per clip, plus confirmed/needs-review attempts with no clip: IDs, kind, outcome, intended block, onset (an estimate), first motion, confirmation, latency, corrections, desired vs available range, segment files, status, failure reason, missing pre/post, impact_window_ok, gaps, frames.
- `frames.csv`: every clip frame with pts_value/timescale, source index, segment file and frame index, gap and drops, analyzed flag, ball px and diameter, candidates.
- `references.csv`: empty Mevo+/tape columns for later, paired by attempt_id (never by row order).

## Replay
```powershell
powershell -ExecutionPolicy Bypass -File tools\Verify-PuttSession.ps1 -Path <PuttSession-….zip> -Decode
```
```powershell
.\replay\build\Release\putt-replay.exe <extracted folder> --out <folder>\replay
```
Build and test commands: `replay/README.md`.

## Build, install, test
Steps for building, sideloading with Sideloadly and the phone test checklist are in `README.md`. Update them whenever the branch, workflow or checklist changes.

## Field session 2026-12-25 on 0.6.0 (4) (offline analysis, data not in Git)

Device iPhone18,2, 233.5 fps delivered, **exposure auto 1/246 s (not locked at 1/1000)**, ISO 2160, aim "any", REC on. Attempts 117–164: 27 auto counts + 1 manual add (153, needsReview). Chris's notes on which attempts were real putts, the second putter and the fake moves are not yet matched to attempt IDs.

| Check | Result (observations unless marked estimate) |
| --- | --- |
| Full roll logged | Yes: frames.csv now has a median 22 ball points over ~120 ms after onset per counted putt (v0.5: 5–7). |
| trackSwitched | 14 switches in 11 attempts; 3 of them counted (137, 148, 160). Needs video or notes to confirm they followed the ball. |
| Pixel speed | Median 4,385 px/s, spread 5% across 26 putts: the putts themselves were consistent. |
| Ball size (the ruler) | Address diameter varies 49–93 px between putts (track-median 48–85 px) with the same camera; speed per putt scaled by its own ball size correlates −0.93 with that size. **Per-putt ball-as-ruler adds ~17% spread; use one session-level size.** |
| Speed (estimate, unvalidated) | 2.54 m/s median with one fixed size (73.7 px). Needs the tape check. |
| Start direction (estimate) | Median −1.0°, SD 2.6°, measured against the camera's up axis, not an aim (aim was "any"). Sign not yet verified. |
| Sideways wobble while rolling | 2.19 px median (v0.5 session 2.22 px): the precise centre did not reduce wobble on the moving ball in logged data; the drawn line looks straighter mainly from smoothing. Likely cause: motion blur at 1/246 s (~18 px smear per frame). Direction error from this wobble is ~0.3°. |
| Frame rate | Clips 158–160 ran at ~137 fps (546 frames per 4 s); the rest ~240. Cause unknown. |

## v0.7 putt table (branch `feature/v0.5-camera-foundation`, version 0.7.0 (5))

Goal: show launch speed and start direction per putt, and make them checkable. All values are ESTIMATES until compared with the mat ruler and Mevo+.

**What changed**
- `ShotMetrics` (PuttCore): least-squares velocity over the first 0.1 s of each decided putt's follow-through → speed (px/s) and direction; roll seen (address → last observation).
- `BallScale`: session median of settled address diameters (per-putt sizes swung 49–93 px in the 2026-12-25 session, ±17% on speed). Production scale; needs no mat.
- `RulerCalibration` (testing only, More → Ruler check): two tapped marks plus a typed length (mat 6 ft → 5.5 ft = 6 in). An independent scale to check the ball scale against, and a reference line for direction. Not required for normal use.
- Putt table (tap the count, or More → Putt table): #, speed (mph), start direction vs aim (R/L, looking toward the hole; "–" if aim is any), roll seen, result; session average ± SD; swipe "Not a putt" corrects through the ledger. No time column (kept in the export).
- Export: `shots.csv` with both scales and the angle vs aim and vs the ruler line.
- Toast when the camera delivers under 90% of the requested fps (seen: 135 fps at 1/1000 in dim light).
- Result card shows the speed estimate.

**Evidence**
| Kind | Result |
| --- | --- |
| Offline (2026-12-25 data, Python) | Pixel speed spread 5% across 26 putts; with one fixed ball size the median is 2.54 m/s (5.7 mph). Matches what `BallScale` will do. |
| CI | Run 51885615966 on `35af285`: 115 tests, 0 failures (105 earlier tests unchanged); iPhone build green. (Run 51884388182 failed to compile one initializer, fixed.) New `ShotMetricsTests` (synthetic): clean and 2-px-noise tracks, too few points, unit conversions, median scale, ruler maths, tap-order-independent angle, classifier end-to-end speed at 120/240 fps, CSV columns. |
| Physical | **Pending**: TEST-PROTOCOL Block 7 (ruler check, about 20 putts, 5 hand rolls along a line, Mevo+). |

**Known limits**
- Speed is measured over the skid phase (first 0.1 s); it is not a rolling speed, and roll distance is not estimated yet.
- Angle sign convention (+ = right looking along the roll) is unverified on device; the hand rolls along a mat line check it.
- Aim set by tapping/learned is only as good as the user's aim; the ruler line is the reference for testing.

## Next ticket
Chris runs TEST-PROTOCOL "Block 7" on 0.7.0 (5): lamp for 240 fps at 1/1000, ruler check, about 20 putts with Mevo+, 5 hand rolls along a mat line. Claude then reports ball-scale vs ruler error, speed vs Mevo+, and direction error vs 0°. If those are close: roll-distance estimate (skid + roll model, green speed from Stimp or a 3-putt calibration).
