# Putting tracker status

Read this first on resume, then only the relevant ticket in `docs/Putting-v0.3-Claude.md`. Verify every claim here against `git log` before relying on it.

## Where things are

| Item | Value |
| --- | --- |
| Branch | `feature/v0.3-research-alpha` (not merged; `main` untouched) |
| Baseline / rollback | `261ee40` on `main` (v0.2) |
| Checkpoint A | see "Checkpoint A" below for the tested SHA |
| Checkpoint B | in progress |
| Checkpoint C | not started |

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

## Data schema (checkpoint A event log, schemaVersion 1)
- `decisions.csv`: time_s (capture PTS), from, to, attempt_id, confidence, movement_diam, reason.
- `attempts.csv`: attempt_id, outcome (confirmed/rejected/needsReview), reason, estimated_onset_s, first_motion_s, decision_s, decision_latency_s, forward/path diameters, straightness, observations, confidence, address px/diameter/noise/jitter.
- `ledger.csv`: kind (auto/manualAdd/manualRemove), attempt_id (negative = v0.2 fallback), wall_time, estimated_onset_s, confirmation_s, reason.
- `meta.json`: app version, counting mode, units, classifier config, target direction, device identifier, mapping check, fps, buffer size.

## Replay
Checkpoint A has no replay command yet. The Windows replay CLI is checkpoint C.

## Next ticket
PV-035 / PV-033: checkpoint B research capture.
