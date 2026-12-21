# Putting tracker | v0.3 Research Alpha | Dec 20, 2026

## Claude Code: execute this sprint

Implement in the existing native iOS putting tracker. This supersedes the immediate execution order and 43-inch setup assumption in the earlier v2 roadmap. The long-term accuracy goals remain. Deliver two independently buildable checkpoints on one feature branch. Continue after checkpoint A without waiting for device feedback. Do not stop at a plan.

Read applicable repo instructions, README, logging spec, active source targets and CI first. Check git status, preserve owner edits and record baseline SHA. Confirm this is the Swift putting app, not The Field scoring repo. Inspect existing implementations before adding dependencies. Identify the actual count increment path, detector observations, frame timestamp source, preview coordinate transforms, and cloud build/install workflow. Report findings in five bullets then implement. Adapt ticket names to existing code and skip functionality only when verified. Keep existing bundle ID/signing, count correction controls and v0.2 fallback. No merges, releases, signing changes, external footage uploads or paid services.

Chris works on Windows with cloud Mac builds and physical iPhones. Run feasible tests locally and use existing authorized CI. If a build needs an owner action, give exact repo-specific instructions and continue independent work. Separate local tests, CI, simulator and physical evidence. Never claim a build exists without an artifact or claim a test passed without running it.

## Preserve project context before implementing

Save this directive as docs/Putting-v0.3-Claude.md unless already there. Merge the block below once into the repo-root CLAUDE.md (create if absent). Preserve unrelated rules. Reconcile stale putting-specific instructions without duplicating them. Keep the sprint document out of always-loaded context. Create docs/PUTTING-STATUS.md if needed. At each checkpoint update it with branch, last tested SHA, actual results, open device checks, data schema, replay command and next ticket. On resume verify against Git and avoid repeating completed work.

### Begin CLAUDE.md block
## Putting tracker
Build an offline iPhone trainer for indoor 3–15 ft putts. Goal: independently validated ball and putter measurements, then simulation. Chris owns physical tests; Claude implements and tests. Read docs/PUTTING-STATUS.md first, then only the relevant ticket in docs/Putting-v0.3-Claude.md. Preserve the working Swift counter, native camera and cloud Mac build. Short adjustable stand, roughly 25 inches max; measure coverage, never assume height. No markers or Mevo+ required for basic use. Research mode automatically preserves both objects from 2 s before through 2 s after estimated motion onset, with original timestamps and special attention to ±250 ms. Keep data local and out of Git. Windows is the replay lab. Portable C++ math first; future iOS integration only after parity. Separate estimates from observations and physical validation from synthetic tests. Report checkpoints and update status before handoff.
### End CLAUDE.md block

## Current evidence and priorities

- v0.2 finds the ball well on a real stand. Placement and adjustments in the square sometimes add a putt. Preserve ball detection; first investigate classification.
- On the smaller phone (owner calls it Duo), diagnostics cover roughly half the view. Existing controls are useful. The 17 Pro Max is the second test device. Use actual geometry and runtime capabilities, never model-name conditionals.
- Stand is built. Lens height estimated at or below 25 inches; exact measurement pending. No hardcoded height, fixed visible distance, zoom or assumed target direction. Counting and recording must work with height unknown.
- Product goal: one tap to start, hands off between putts, one session export. Use unmodified clips of both the ball and putter for later Windows replay. No C++ rewrite, AI training, simulator, accounts, Mevo integration or full UI rebuild in this sprint.

## Checkpoint A — give Chris a testable bug-fix build first

### PV-031 | Distinguish placement from a stroke

1. Add deterministic timestamped observation tests for the current failure before changing the classifier. Label synthetic examples as synthetic. Separate count decisions from rendering and saving. Reuse the existing state machine where possible.
2. Search → settling → armed → candidate → confirmed → wait for reset. Use capture time, not frame count or UI timers. Maintain a stable address center and median diameter. Estimate noise and normalize distances by ball diameter. Start with ~700 ms continuous stable visibility, tunable. Restart settling on meaningful drift, recent loss or repositioning. Do not let successive small steps move the baseline indefinitely.
3. After Ready, a nudge is a candidate, never an immediate count. Track outside the square. Compare net forward displacement, total path, direction consistency and continuous plausible observations. Use an explicit target arrow with reversible direction in setup. Allow off-line starts. Test a provisional confirmation distance around 1–1.5 ball diameters, tuned to observed noise and available corridor; centralize and log thresholds. Avoid minimum speed as the sole gate. Slow continuous progress should survive; fast exits need sufficient real observations. If the ball stops after a small adjustment, re-settle at its new position. Loss, disappearance, square exit or timeout alone never proves a stroke.
4. Reject or flag reversals, pickup, occlusion, camera motion and uncertain events. Do not require putter markers. A hand roll can mimic a putt: retain ambiguous cases for review and manual correction. Distinguish a rejected adjustment from a missed true attempt.
5. Emit one confirmed ID per stroke. Keep first motion time separate from confirmation time. Do not re-arm on the return pass or duplicate callback. Require a fresh stable address. A recording callback cannot change the count. Preserve raw events and append manual corrections with reason.
6. Log transitions with time, state, ID, confidence, movement in diameters and decision reason. Add a compact recent-event log export even before video is ready.

### PV-032 | Camera-first overlay

- Retain all existing actions. Default: edge-aligned count, short state label and recording health, plus compact controls. Put verbose telemetry, including FPS details, in a one-tap collapsed drawer. Compress secondary actions into More before reducing camera usability. Give start/pause and correction controls accessible touch targets. No large translucent block across the center.
- Treat the placement square plus one visible ball radius of padding as a protected area. No default control, status, toast, keyboard or text may cover it. Reflow around safe areas; try side controls in short landscape and a bottom bar in portrait. If necessary use a dedicated control strip outside the preview. Preserve useful camera coverage; do not hide the bug by shrinking the square or cropping out the stroke.
- Use one conversion between camera coordinates and preview for detector ROI, square, ball circle and trajectory. Handle aspect fill/fit, rotation, mirroring and crop. If repositioning the square, update actual acquisition ROI, too. Opening diagnostics must not reset the session. Throttle telemetry separately from capture. Use text plus color: Searching, Settling, Ready, Tracking, Saved, Needs review.
- Test compact and large layouts, supported orientations, increased text size and safe insets. Assert protected-region nonintersection and round-trip conversion for known points. Supply screenshots if available.

### PV-040A | Checkpoint A proof

Run test traces at 60/120/240 fps equivalents and jittered timestamps. Cover entry and continuous adjustment, post-Ready nudge then stop, pickup, shadow, one-frame jump, camera bump, practice stroke, return pass, slow/firm/off-line putts, two consecutive strokes, duplicate callback and manual correction. Include the key sequence: place → Ready → nudge → Ready → soft putt → return = exactly one count. Confirm tests exercise the production decision path.

Commit a buildable checkpoint. Start existing authorized build if available. Send Chris the SHA, actual build state, install instructions and Duo smoke test below. Continue B on the same branch. Keep A independently recoverable.

## Checkpoint B — automatic research capture

### PV-035 | Device and stand setup

Discover compatible formats for the active pipeline. Offer actual supported options, exploring 1080p/120, 1080p/240 and 4K/120 separately. Start at a known working mode. Display selected vs delivered FPS; explain unsupported modes and require explicit selection for changes. Record orientation, lens, zoom, stabilization, exposure, ISO and focus when available. Keep height optional, editable in inches or cm. Record measured visible distance behind and ahead of the ball. Preview a rehearsal to verify putter head and initial roll stay in frame. Treat framing limitations separately from measurement confidence. Invalidate calibration after geometry changes.

### PV-033 | Automatic clips

- Research mode is opt-in. Start bounded rolling history at session start, before Ready. Surface Warming up until sufficient pre-roll exists. Keep history running while searching, settling and saving. No per-putt taps.
- Pin history on first motion candidate; on confirmation preserve [estimated onset − 2 s, onset + 2 s], configurable. Account for decision latency, encoder keyframes and original presentation timestamps. Example: movement at 10.00 s, confirmation at 10.25 s → desired window 8.00–12.00 s. Preserve a mapping if encoded segments extend beyond these bounds. Log unavailable pre/post time explicitly. Do not claim exact contact timestamp.
- P0: protect the ±250 ms around estimated onset within each complete clip. Preserve BOTH putter head and ball, before and after contact, at source cadence with no UI, intentional downsampling or ball-only crop. Export frame mapping, timestamp gaps, exposure when available and missing-side flags. Verify the decoded sequence against capture timestamps; mark compromised windows unusable for impact analysis, still retain the attempt. Test a missing frame on each side and the 250 ms delayed decision above. Investigate lossless crops only if performance permits. No requirement for foil dots. Later fit approaching and departing putter motion separately; a strike can change rotation.
- Use a bounded encoded ring or rolling disk segments; if necessary use a time-limited continuous research file with automatic per-event ranges and extraction on export. Avoid full raw frame history in RAM. Keep the full scene clean, no burned-in UI. Saving must not block detection. Preserve overlapping windows separately by ID. Optional lossless impact crops only after stability.
- Support “Save recent attempt” independent of the detector, with enough retained history for a delayed manual tap; document the window. In diagnostic mode optionally retain rejected candidate clips under a storage cap. Do not label them as confirmed. A two-second history alone cannot reliably recover a missed putt after the owner walks back.
- Finalize atomically. Handle interruption, storage exhaustion, app backgrounding, end-session during pending post-roll, failed encoding and restart. Never silently discard a confirmed event. Show separate counts for confirmed, saved, incomplete and failed; announce Saved only after persistence. Preserve ordinary counting if recording fails.

### PV-034 and PV-038 | Hands-free session and Windows export

Implement Start → optional guided blocks of 10 slow, 10 medium, 10 firm → End → Export. Also allow free practice. Keep intended categories separate from measured truth. Prompt on block changes; use optional spoken Ready once per arming cycle, save/failure and progress. No repeated chatter. Keep manual correction, review and reclassification available after the session. Preserve original event IDs when correcting.

Export one local ZIP. Reuse existing schema where available. Include:
- manifest.json: schema version, session/build/config, actual camera mode, timing units, geometry and calibration validity, environment, thermal summary, file inventory.
- events.csv: IDs, intended block, onset/confirmation, decision/reason, count corrections, clip file and range, completeness and failure reason.
- frames.csv or JSONL: source index, original presentation time and timescale, clip/frame mapping, gaps/drops, crop/orientation, observed ball position/radius/confidence, available marker data. Distinguish frames never analyzed from detection misses.
- clips/ and references.csv: optional Mevo+ launch speed/direction/distance with units, instrument no-read, measured tape offset, notes. Pair by verified attempt ID, never blindly zip by row order. Missing values stay null. No manual data entry required during practice.
- README and a Windows-verifiable import command: decode clips, verify IDs, timestamps, gaps, durations and missing files. Keep private recordings outside Git.

### PV-040B | Integration proof

Test delayed confirmation, overlapping clips, inadequate history, rejected candidates, manual recovery, duplicate IDs, writer failure, full storage, interrupted export and session end. Run a deterministic fixture from capture input through count, clip decision, export and readback. Verify decodability separately from manifest integrity. Measure actual FPS, processing cadence, drops around impact, memory trend, disk per putt and heat on hardware when available. Record unsupported tests as pending. Commit checkpoint B, report artifact status and remaining risks.

## Checkpoint C — PV-041 | Secondary Windows replay foundation

After A and B are buildable and handed off, proceed without waiting for owner recordings. Do not delay either phone build. If a build fails fix it first. Keep C independent of iOS targets. PV-036/037: reuse existing ball observations outside the square. Preserve raw coordinates, target axis and calibration inputs. Use synthetic sessions if real data or calibration is missing.

1. Add a portable C++17 library, CMake build and CTest using repo conventions. Define timestamped observations, frame view with stride/format/lifetime, calibration, quality flags and typed results. Keep file decoding and platform APIs outside the core. Evaluate OpenCV for later pixel processing; avoid making it mandatory for math.
2. Extend B's reader with a Windows CLI over the extracted session. Use the same schema. Check IDs, monotonic timestamps, gaps, units and calibration. Report per-attempt interval speed, signed direction relative to the measured target, fit window, valid sample count and rejection reason. With no valid physical scale return diagnostics only. Never equate interval speed with Mevo+ launch speed. Coordinate replay tests the math, not the pixel detector. Label that distinction.
3. Test a calibrated straight 0.4 m roll over 0.2 s → 2 m/s and 0°, mirrored starts, irregular timestamps, invalid scale and duplicates. Add one end-to-end fixture from exported schema to machine-readable CSV/JSON. Compare against known expected values and prior baseline by ID, listing lost coverage and regressions. Exit nonzero on fixture failure. Document actual PowerShell configure/build/test/replay commands and results.
4. Document future Swift bridge, buffer ownership and parity tests on identical frames, timestamps and calibration before replacing Swift logic. No C++ integration into iOS tonight. Report C separately; if blocked leave a precise resume point.

PV-039 deferred to next research session: compare markerless vs three removable markers. Verify face geometry and strike with independent references. Preserve footage tonight.

Next: v0.4 compare modes and references on real sessions; v0.5 port proven math to shared C++ with iOS/Windows replay parity; v0.6 practice beta; v0.7 validated putter metrics; v0.8–0.9 simulator and setup; v2 independent accuracy report. These are backlog, not authorization to expand this sprint.

## Chris's physical test and release decision

A / Duo: check corners of square and circle alignment; toggle diagnostics. Try 10 adjustments before Ready, 10 after Ready, 10 pickups and 10 practice strokes. Target zero false counts. Putt 10 soft, 10 medium and 10 firm including off-line starts; target 30 counts, no return duplicates. Record misses and extras separately; net total alone cannot pass.

B / Duo then 17 Pro Max: smoke test three putts on each, export and inspect first, middle and last before collecting more. On the best stable mode run 20 consecutive hands-free putts; target 20 matched, playable complete clips with actual pre/post history and visible club and ball. Verify a manual rescue separately. Record device, height, framing, effective FPS, failures and Windows decode result. No Mevo+ required for either build.

Callback after inspection, A, B, C and any blocker: SHA, changed behavior, tests actually run, build link/status, physical checks pending, next action. Keep going on independent work. Finish with a short pass/fail/pending matrix, exact Windows and install commands, rollback SHA and next test for Chris. Never label pending hardware checks passed.
