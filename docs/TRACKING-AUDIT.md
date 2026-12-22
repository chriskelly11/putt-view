# Tracking audit: why normal putts are missed

Branch audited: `feature/v0.4-field-fixes` (built on `feature/v0.3-research-alpha`). Code was read, not changed.
Line numbers refer to that branch at the time of writing.

Field evidence used: two screen recordings from 2026-12-21. Both are recordings of the preview, not of the
analysis buffer. The preview comes from the same sensor exposure, so blur seen there exists in the analysis
buffer too, but sizes measured from a screen recording are not measurements.

Labels used below:
- **Confirmed (code)**: follows directly from the code cited.
- **Confirmed (field)**: seen in the recordings.
- **Hypothesis**: plausible, needs the runtime data listed in section 6.

---

## 1. Executive summary

The failures on normal putts are explained by the code without needing anything exotic. Four causes stack:

1. **The ball has to look like a still ball to be found.** The detector only accepts near-round blobs
   (bounding-box aspect 0.6–1.67) of about the address size (±35%). Exposure is left on auto and then locked,
   so under indoor light a moving ball is captured as a streak. A streak longer than about 0.67 ball
   diameters fails these checks. Nothing in the pipeline accepts a streak.
2. **The departure has to be seen within a small ring.** While Ready, the ball must be seen once between
   the jitter radius (0.3–0.6 diameters) and 4 diameters from the address. Detections further out are
   ignored. If the ball never shows up inside that ring, the app waits 1 s and then rejects the attempt as
   **"ball hidden or picked up"**. If the first sighting works but a later frame is blurred, the
   blurred (bigger) blob fails the size check and the attempt is rejected as **"ball lifted"**. Both
   messages appeared on putts in the field recording.
3. **The putter's white stripes pass every ball check.** The detector uses brightness only (the Y plane).
   A stripe segment of roughly ball size is a valid candidate. Near the address it can keep the app "Ready"
   after the ball has gone, end a real attempt as "ball back at address", or become the tracked object.
   That is also the likely cause of the one suspicious count in the second recording (putt 3).
4. **The camera often isn't running at the rate you think.** The capture mode resets to 1080p/30 on every
   launch (it is never saved or re-applied). At high frame rates the app may analyse only every 2nd–8th
   frame. The cost of the research recorder isn't counted when that is decided, so late frames are dropped
   instead.

**How fast can the current code follow a ball** (section 4), assuming every frame is analysed and the
exposure lasts the whole frame (worst case):

| Capture rate | Worst-case limit | What limits it |
| --- | --- | --- |
| 30 fps | about 0.86 m/s | blur |
| 60 fps | about 1.7 m/s | blur |
| 120 fps | about 3.4 m/s | blur |
| 240 fps | about 6.4 m/s | the speed cap (150 diameters/s) |

A six-foot putt that would finish about 17 in past the hole starts at roughly **1.4–1.8 m/s**, depending
on mat speed (section 4.6). **At 30 fps that is about twice the worst-case blur limit**, and only 5–25%
under the limit for the second sighting, which fails as soon as one frame is missed. At 60 fps it's
borderline. At 120/240 fps it is comfortable, but only if every frame is analysed. At 240 fps analysing
every 8th frame, following is as limited as at 30 fps; blur is not, because exposure stays short.

**No rewrite is justified.** The cost is in the thresholds, the departure logic, the exposure policy and
the missing putter rejection, not in Swift or in compute. Accelerate/vImage is already used and the
analysis grid is at most 160 cells on a side. OpenCV, Metal and a C++ vision core don't fix any of the
four causes. A constant-velocity Kalman (or alpha-beta) tracker is worth adding, but after the exposure
and departure fixes.

**The biggest gap for long-term accuracy is offline replay.** The research recorder keeps good video, but
the C++ replay library only re-runs the math on coordinates the phone already wrote down. Detector changes
can't be tested on recorded putts yet.

---

## 2. Ranked likely root causes

| # | Cause | Effect in the field | Status |
| --- | --- | --- | --- |
| 1 | Auto exposure, locked after learning; no cap on exposure time | moving ball becomes a streak | Confirmed (code). Field: streaks about 3 ball lengths in clip 1. The exposure value itself is a hypothesis until logged |
| 2 | Round and size-matched blobs only (aspect, fill, ±35% size, 0.6–1.6× expected size) | streak rejected; "ball lifted" on later frames | Confirmed (code) |
| 3 | Departure only looked for between the jitter radius and 4 diameters; beyond that it's ignored; 1 s later "hidden or picked up" | real putts reported as "ball hidden or picked up" | Confirmed (code + field) |
| 4 | No putter rejection; detector is luma only | cyan circle on the stripes; Ready kept after the ball left; "ball back at address"; possible false count | Confirmed (code + field). How often each happens is a hypothesis |
| 5 | First speed estimate uses the last frame the ball was seen at address; 2-point velocity; gate 1.5 diameters plus half the predicted step | second sighting missed on fast putts, worse when a frame is missed at impact | Confirmed (code math) |
| 6 | Capture mode not persisted; analysis stride up to 8; recorder cost outside the timed section | runs at 30 fps after relaunch; at high rates analysis may drop to fps/8; late frames dropped | Confirmed (code). Runtime values unknown |
| 7 | Learning counted in frames (12 + 20), not seconds | at 240 fps exposure locks about 50 ms after relearn starts, possibly before auto exposure settles | Hypothesis |
| 8 | Vision trajectory request on the full frame during Ready/Tracking at ≤60 fps | extra work exactly during the putt; may cause drops | Confirmed (code). Cost is a hypothesis |
| 9 | The tracking area is the square plus 2 square widths, clamped to the frame; grid ≤160 cells | short follow (~30 cm seen in the field); a large square makes the ball few cells wide | Confirmed (code + field) |

---

## 3. Findings by area, with source references

### 3.1 Camera pipeline

**Default resolution and frame rate.** `session.sessionPreset = .hd1920x1080` at
`PuttingSim/Camera/CameraController.swift:109`. No frame duration is set, so the device default is used.
The field recording's Setup sheet showed "Delivered now: 30.0 fps · 1920x1080 · analysis every 1 frame(s)".
The requested mode is `CaptureMode.knownWorking` (1080p/30), at
`Packages/PuttCore/Sources/PuttCore/SetupModels.swift:47` and `CameraController.swift:99`. Confirmed.

**What determines the active format.** Only an explicit Setup choice. `CaptureModeCatalog.options`
(`SetupModels.swift:59-95`) offers 1080p 30/60/120/240 and 4K 30/60/120. It filters the device's formats
by size, by a 4:2:0 analysis pixel format and by max fps ≥ requested (`:81`), then prefers unbinned, then
the lowest max fps, then the widest view (`:87-92`). Confirmed.

**Is 240 fps configured correctly?** Mechanically yes. `applyCaptureMode`
(`CameraController.swift:255-296`) sets `.inputPriority` (`:266`), `activeFormat` (`:268`), and min = max
frame duration = 1/fps (`:269-270`) inside one session configuration, then relearns the mat. Gaps:
- **Not persisted.** `activeModeID` starts as `knownWorking` (`PuttingSim/Views/CounterViewModel.swift:151`).
  `geometry.captureModeID` is written (`CounterViewModel+Research.swift:96`) but never read back to
  re-apply the mode. Every launch returns to 1080p/30. Confirmed (code).
- **Binning and field of view aren't recorded.** If the phone only has a binned 1080p/240 format, it is
  picked. Binning lowers effective resolution and raises noise, and the field of view can differ between
  formats. `cameraDescription` (`:299-319`) records width, height, zoom, exposure, ISO, lens position and
  whether exposure was locked, but not `isVideoBinned`, field of view or the format's fps range.
- **Whether the field session really ran at 240 isn't known.** The Setup sheet in the recording was read
  before Apply. The ⓘ line after Apply is needed (section 6).

**Fallback.** Unsupported modes are disabled with a reason (`SetupModels.swift:74-86`). A failed apply
leaves the previous mode and shows "Not changed: …" (`CounterViewModel+Research.swift:92-93`). Nothing
reacts automatically when delivered fps falls below requested (for example under thermal throttling); it
only shows in the stats. Confirmed.

**Exposure, ISO, focus and white balance.** Unlocked when learning starts
(`BallDetector.swift:191`, `cameraLock: false`). Locked when learning ends (`:218`, `cameraLock: true`)
by `setCameraLocked` (`CameraController.swift:325-346`): `exposureMode = .locked`,
`whiteBalanceMode = .locked`, `focusMode = .locked`. There is no `setExposureModeCustom`, no cap on
exposure duration and no ISO policy. Exposure is whatever auto exposure picked when the lock happened.
Confirmed.

**Brightness over motion clarity?** Yes, implicitly. Auto exposure aims for a mid-grey image and under
indoor light lengthens exposure up to the frame duration (≤33 ms at 30 fps, ≤4.2 ms at 240 fps). Nothing
asks for a short exposure. Confirmed (policy). The actual value is runtime data: `exposureSeconds` is
written to the export manifest (`SessionExport.swift:90`) and to snapshots (`CameraController.swift:564`).
A field export gives the number.

**Can we see AVFoundation dropping frames?** Partly. `alwaysDiscardsLateVideoFrames = true` (`:123`).
`captureOutput(_:didDrop:)` counts drops (`:450-454`); they show in ⓘ and in the recorder's
`dropped_before` column. **Not logged:** the drop reason (`kCMSampleBufferAttachmentKey_DroppedFrameReason`:
late frame, out of buffers or discontinuity) and the drop timestamps. Confirmed.

Also noted: video stabilisation is turned off (`:128-130`), which is correct.

### 3.2 Frame processing

**Is every frame analysed?** Not necessarily. `analyze = frameCounter % analysisStride == 0` (`:360-361`).
Every 60 frames the stride is recalculated as `ceil(avgProcess / (0.8 × 1/requestedFPS))`, clamped to
1…8 (`:412-416`). Confirmed.

**Throttling and skipping.** Intentional skipping as above. Each analysed or skipped frame is logged as
`analyzed` in `frames.csv` (`ResearchRecorder.swift:147-155`). Two problems:
- `avgProcessSeconds` only times the analysis (`:364` to `:409-410`). The recorder append (`:357`), the
  stats copy (`:425-443`) and the frame bookkeeping (`:419-422`) all run on the same serial queue but
  aren't counted. When those push a frame past its slot, AVFoundation drops frames rather than the stride
  rising. Confirmed (code). Size of the effect is a hypothesis.
- The stride uses the requested fps, not the delivered fps (`:413`). Minor.

**Synchronous or asynchronous?** Synchronous. The sample-buffer delegate runs on one serial
`userInitiated` queue (`:70`, `:124`). Detection, the classifier and Vision's `perform` (`:403-406`) all
run inline. Snapshot writing (`:568`) and recorder file I/O (`ResearchRecorder.swift:216`, `:343`) are
asynchronous. Confirmed.

**Conversions, allocations, main thread.** No colour conversion; the luma plane is read directly (`:365-373`).
The ROI is downscaled with `vImageScale_Planar8` (`BallDetector.swift:243-253`), the median comes from a
vImage histogram (`:255-274`), and morphology uses vImage min/max (`:288-300`). The scalar loops (threshold
`:276-285`, flood fill `:305-337`) cover at most 160×160 cells.

Small per-frame allocations: the histogram `counts` array (`:257`), region and candidate arrays, and
`Set<Int32>` while learning. These are minor. Nothing on the frame path touches the main thread; stats
(about 10 Hz) and decisions are dispatched to main. Confirmed.

The one heavy step is **`VNDetectTrajectoriesRequest` on the full 1080p frame**, run while Ready or
Tracking at ≤60 fps (`CameraController.swift:401-406`). It is logged only and never decides anything, but
it runs during exactly the frames that matter. Confirmed (code). Cost is a hypothesis.

**Maximum processing rate.** Requires runtime data. Formula: the analysis rate is
`min(delivered fps, delivered fps / stride)` with `stride = ceil(processMs / (0.8 × 1000 / fps))`, at
most 8. The floor is fps/8; above that, frames are dropped. `processMs` is shown in ⓘ and exported with the stride
(`CounterViewModel+Research.swift:201-202`). Work per analysed frame grows with the ROI's source pixel count
(the vImage scale) plus a fixed ≤25,600-cell grid.

**Does SwiftUI rendering affect processing?** Not directly: separate queue, and the preview layer is
composited by the system. Indirect CPU/GPU contention is a hypothesis, measurable by comparing `processMs`
with the drawer open and closed.

### 3.3 Ball tracking algorithm, end to end

**Detector, per analysed frame** (`BallDetector.swift:109-177`):
1. A 32×18 whole-frame sample checks for scene change. A phone-motion pause covers 1 s after CoreMotion
   detects movement (`:116`). A big lasting change triggers a relearn (`:126-134`).
2. The ROI is the square plus `roiPadding = 2` square widths on each side (`:47`), clamped to the frame
   (`:139-146`). It is resampled to a grid with longest side `maxGridSide = 160` (`:61`, `:231-241`).
3. Background = median of the grid. Threshold = median + `brightnessDelta` (50) (`:38`, `:273`).
4. A cell is "on" if brighter than the threshold **and** more than `diffDelta = 30` above the learned
   empty-mat image (`:40`, `:276-285`).
5. A 3×3 opening removes specks (`:288-300`). Then 4-connected regions (`:305-337`).
6. A region is ball-like (`isBallLike`, `:345-355`) if:
   - area ≥ 9 cells;
   - area between 0.008 and 0.55 of the square's area (`:42-43`);
   - fill ≥ 0.5 (`:44`);
   - bounding-box aspect between 0.6 and 1.67 (`:45`);
   - once Ready, mean bounding-box side between 0.6 and 1.6× the expected diameter (`:350-353`).
7. The candidate centre is the bounding-box centre and its diameter is the mean of the box sides
   (`:358-367`).
8. Learning: 12 frames to let exposure settle, then 20 frames averaged into the empty-mat image (`:194-221`).

**Classifier** (`Packages/PuttCore/Sources/PuttCore/StrokeClassifier.swift`; all distances in address
diameters *D*, from `ClassifierConfig.swift`):
- **Search** (`:313-322`): the *largest* candidate inside the square starts settling. A putter stripe
  bigger than the ball wins.
- **Settling** (`:335-368`): nearest candidate within 1.5 D of the anchor. Restarts on drift > 0.35 D,
  size change > 35%, or > 0.15 D movement over 0.1 s. Ready after 0.7 s (`ClassifierConfig.swift:8-17`).
- **Arming** (`:370-383`): address = median centre and diameter; jitter = clamp(4 × noise, 0.3 D, 0.6 D)
  (`ClassifierConfig.swift:20-22`).
- **Ready** (`:389-428`): only same-size candidates (±35%, `:392`, `:385-387`).
  1. One within the jitter radius means the ball is still at address (`:396-401`). *Any* same-size blob
     counts, putter stripes included.
  2. Otherwise, the nearest within `searchRadiusDiameters = 4` D starts an attempt (`:403-413`,
     `ClassifierConfig.swift:56`).
  3. Otherwise nothing happens. After `armedLossTimeout = 1.0` s without a sighting
     (`ClassifierConfig.swift:54`) the attempt is rejected as `lostAtAddress` (`:415-427`), shown as
     **"ball hidden or picked up"** (`CounterViewModel.swift:627`).
- **Tracking** (`:430-491`): velocity from the last two track points (`:437-442`). The first track point is
  the address at `lastAddressTime`. The prediction is `last + v·dt`. The gate is
  `1.5 D + 0.5·|v|·dt` (`:444`), with step cap `150 D/s × dt` (`:445`, `ClassifierConfig.swift:44`).
  - The nearest candidate in the gate is taken, with no size filter at this step (`:447-449`).
  - A same-size candidate back within jitter of the address gives **"ball back at address"** (`:452-471`).
  - A wrong size gives `sizeChange`, shown as **"ball lifted"** (`:498-501`).
  - Unseen for `candidateLossTimeout = 0.4` s ends the attempt (`:472-485`).
- **Confirm** (`:527-533`): forward ≥ 1.25 D, ≥ 2 displaced observations, straightness ≥ 0.7. With aim
  "any", forward is just the net distance in any direction (`:652`). Also: off-target goes to Needs review
  (`:517-522`), reversal is rejected (`:523-526`), and backwards with an aim set is rejected (`:510-514`).
- **Follow-through** (`:569-605`): the same gate, only after the decision, never changes the count.

**Questions answered:**

| Question | Answer |
| --- | --- |
| Maximum displacement between consecutive analysed frames | First sighting: ≤ 4 D from address (Ready). Afterwards: within `1.5 D + 0.5·\|v\|·dt` of the prediction **and** ≤ 150 D/s × dt from the last point |
| Search radius in pixels | Runtime: D in pixels is the address diameter (`ball_diameter_px` in `frames.csv`). Settling 1.5 D; at address 0.3–0.6 D; first motion 4 D; tracking gate above |
| Missed frames before the track is abandoned | Time-based, not frame-based. Ready: 1.0 s; tracking: 0.4 s; follow-through: 0.5 s. At 30 fps that is 30 / 12 / 15 analysed frames; at 240 fps with stride 1, 240 / 96 / 120. Constant-velocity extrapolation over a gap makes a re-sighting unlikely well before then |
| Circularity required? | Yes, through the box aspect (0.6–1.67) and fill (≥ 0.5), plus the size checks. There is no true circularity measure |
| Can it detect motion-blurred balls? | Only short blur: streak ≲ 0.67 D along an axis, ≲ 0.49 D diagonally (section 4.4) |
| Velocity prediction? | Yes. Constant velocity from the last two points; the first estimate uses the last at-address frame time |
| Can putter markings become candidates? | Yes. Brightness and shape only, no colour or context test. Seen in the field (cyan circle on the stripes) |
| What triggers "ball hidden or picked up"? | In Ready, no same-size candidate within jitter and none within 4 D for more than 1.0 s (`StrokeClassifier.swift:415-427`). A real putt whose ball is never found inside the 0.6–4 D ring (blur, merged with the putter or shaft, too fast for the analysis rate, outside the ROI) ends exactly this way. Sightings beyond 4 D are ignored |

### 3.4 Putter interference (detail)

- The stripes are bright, and they aren't in the empty-mat image, so they pass both brightness tests.
  A stripe segment that is clipped, partly hidden or shortened by the grid can pass the aspect, fill and
  size checks. Confirmed (code).
- **At address** a same-size stripe within jitter keeps "ball at address" true (`:396-401`). If the putter
  head ends up over the address spot after impact, the departure is never seen. When the putter leaves,
  the 1 s timer gives "hidden or picked up". Hypothesis consistent with the field recording.
- **During tracking**, a same-size stripe near the address gives "ball back at address" (`:452-471`).
  The field recording shows this message. Hypothesis that it was a real putt.
- **Merging**: the white shaft or stripes touching the ball in the 4-connected mask make one region that
  fails the ball checks, so the ball vanishes at impact. That also skews the first speed estimate (5 in
  section 2). Hypothesis; needs per-region logging.
- **False count**: with aim "any", forward = net distance in any direction. A stripe blob tracked through
  the follow-through can reach 1.25 D. Putt 3 in the second recording ("31° right of aim, tracked
  107 px ≈ 6 cm", ball apparently still in the square) fits this. Hypothesis.

### 3.5 Research recording

| Question | Answer |
| --- | --- |
| Original camera frames kept? | The full frame, at full resolution of the active format and at source cadence, re-encoded as **lossy** H.264, or HEVC for 4K above 60 fps. Bitrate 0.2 bits/pixel/frame: about 12 Mbps at 1080p/30, about 100 Mbps at 1080p/240, capped at 160 Mbps. Keyframe every 0.5 s, no frame reordering (`ResearchRecorder.swift:183-205`). Not raw |
| FPS and resolution saved | Whatever the camera delivers. Frames are appended before analysis (`CameraController.swift:357`) |
| Rejected putts kept? | **Only with "Keep rejected/diagnostic clips" on** (`retainRejectedClips = false` by default, `ResearchCapture.swift:20`, `:211-212`), capped at 500 MB. By default the missed putts we most need are not saved as clips; "Save recent attempt" keeps the last 12 s manually |
| Footage before impact? | Yes. 12 s rolling history on disk (`ResearchCapture.swift:11`); clip window = estimated onset ±2 s (`:6-7`); ±250 ms impact window checked (`:9`). For `lostAtAddress` the onset is the last at-address frame, so the window still covers the putt |
| Original timestamps? | Yes. Writer session starts at the source PTS (`ResearchRecorder.swift:258`); `frames.csv` stores PTS seconds, value and timescale per frame (`SessionExport.swift:137-139`) |
| Offline replay to improve the algorithm? | **Only the math, not the detector.** `replay/` reads `frames.csv` coordinates (`replay/README.md`). Changing detection or blur handling can't be tested on recorded putts without a video-reading replay (`docs/replay-bridge.md`) |
| Does recording slow tracking? | Possibly. Appends run on the frame queue before analysis and aren't in the stride timing (`CameraController.swift:357`, `:364-410`). At 240 fps the encoder holds pixel buffers, which can exhaust the pool and cause drops. Hypothesis; compare drops and `processMs` with REC on and off |
| Missing diagnostics | Section 6 |

---

## 4. Mathematical tracking limits

### 4.1 Notation and assumptions

- *D* = detected ball diameter in pixels at address, the local scale. Physical conversions use the rules'
  minimum diameter, 42.67 mm. That is an assumption: perspective, lens distortion and the ball's height
  above the mat are ignored, so it's a rough guide.
- *f* = delivered frame rate; *k* = analysis stride; Δ = *k*/*f* = time between analysed frames.
- *T* = exposure time (runtime; ≤ 1/*f*). *v* = ball speed.
- *j* = jitter radius, 0.3–0.6 D (runtime, from settling noise).
- *s* = placement-square side in diameters (runtime, set by the user).
- *τ* = the detection threshold as a fraction of ball contrast: roughly (threshold − local mat
  brightness) / (ball brightness − local mat brightness). Runtime, depends on light and mat.
- Deceleration is ignored over the first few frames (a few cm of roll).
- The ball rolls roughly along an image axis. The diagonal case is stated separately.

### 4.2 Constraint A: the first sighting has to land in the departure ring

The ball moves *v*Δ between analysed frames. It must be detected at least once while between *j* and 4 D
from the address (`StrokeClassifier.swift:396-403`). That is guaranteed for any onset timing only if
*v*Δ ≤ (4 − *j*) D:

    v_A = (4 − j) · D / Δ     (worst case j = 0.6 → 3.4 D/Δ)

### 4.3 Constraint B: the second sighting has to fall inside the gate

After the first sighting at time *t₁* the velocity estimate is *v̂* = *x₁*/(*t₁* − *t_addr*), where
*t_addr* is the last frame the ball was seen at address. If onset happened just before *t₁*, *v̂* → 0.
The prediction error at the next analysed frame is then (*v* − *v̂*)Δ and the gate is
1.5 D + 0.5 *v̂* Δ. Worst case:

    v_B = 1.5 · D / Δ

With a missed frame (putter occlusion, blur) the gap is 2Δ and the worst case halves:
*v* ≤ 0.75 D/Δ. When the onset falls late in the interval, *v̂* is close to *v* and much more is
tolerated, so this is a guaranteed bound, not the typical one.

### 4.4 Constraint C: step cap

    v_C = 150 D/s     (ClassifierConfig.swift:44)  ≈ 6.40 m/s, independent of f

### 4.5 Constraint D: motion blur

During exposure the ball smears over *L* = *v*·*T*. For *L* ≤ D, the threshold keeps a blob of length
*D* + *L*(1 − 2τ) along the motion. The binding checks are:
- aspect ≤ 1.67, so *L*(1 − 2τ) ≤ 0.67 D;
- the ±35% size check uses the mean box side, *D* + *L*(1 − 2τ)/2 ≤ 1.35 D, so ≤ 0.70 D (looser);
- for a diagonal roll, the box grows on both sides, so the size check binds at *L*(1 − 2τ) ≤ 0.49 D.

For *L* > D the peak coverage is *D*/*L*, and the blob disappears entirely once *D*/*L* < τ.

    v_D = 0.67 · D / (T · (1 − 2τ))     (axis-aligned; 0.49 D for a diagonal roll)

Worst case (τ → 0, exposure equal to the frame): *v_D* = 0.67 D·*f*. With moderate contrast (τ near 0.5)
the blur hardly changes the blob size until it vanishes at *L* ≈ D/τ ≈ 2 D. So the real limit sits
between these, and it **depends on exposure time and contrast, both runtime values**.

### 4.6 Constraint E: the ball must still be in the ROI

The ROI extends (0.5 + 2)·*s* D ahead of the square's centre, less if clamped by the frame edge. A
region cut by the ROI edge fails the shape checks, so the usable reach is about (2.5*s* − 0.5) D. The
second sighting is at up to about 2*v*Δ, so:

    v_E ≈ (2.5 s − 0.5) · D / (2Δ)     (s = 3 → 3.5 D/Δ; not binding unless the square is small or near an edge)

Grid resolution: the ball spans about 160/(5*s*) = 32/*s* cells without clamping. At *s* ≈ 10 it's
about 3 cells and the 3×3 opening plus the 9-cell minimum remove it. The 0.008 area fraction also caps
*s* at about 9.9. **A bigger square gives more ROI but a coarser ball.** About 3–4 D is a reasonable
range.

### 4.7 Limits per frame rate (stride 1; 1 D = 42.67 mm)

| f | A: departure ring (3.4 D/Δ) | B: second sighting, worst (1.5 D/Δ) | C: step cap | D: blur, worst (T = 1/f, τ = 0) | Guaranteed limit |
| --- | --- | --- | --- | --- | --- |
| 30 | 4.35 m/s | 1.92 m/s | 6.40 m/s | 0.86 m/s | **0.86 m/s** (1.92 if exposure is short) |
| 60 | 8.71 | 3.84 | 6.40 | 1.71 | **1.71** (3.84) |
| 120 | 17.4 | 7.68 | 6.40 | 3.43 | **3.43** (6.40) |
| 240 | 34.8 | 15.4 | 6.40 | 6.86 | **6.40** |

With stride *k*, replace *f* with *f*/*k* in A, B and E, but not in D (exposure is per captured frame) or
C. At 240 fps and *k* = 8: B = 1.92 m/s, the same as 30 fps, though blur stays small.

### 4.8 Can a normal six-foot putt exceed these thresholds?

There's no runtime speed data yet, so this uses a rolling model. On a surface of Stimp *S* (feet), a ball
released at the stimpmeter speed of about 1.83 m/s rolls *S* feet, so the deceleration is
*a* = 1.83²/(2·0.3048·*S*). To roll a total of *d*: *v₀* = 1.83·√(*d*/*S*).

Assumptions:
- The putt finishes 17 in (0.43 m) past the hole, a common coaching target, so *d* ≈ 7.4 ft.
- The mat's Stimp is unknown; 8–12 is shown. A roll test on the mat would pin it down.
- The initial skid makes the true launch speed slightly higher than this.

| Mat Stimp | *v₀* | *v₀* in D/s | Per frame at 30 / 60 / 120 / 240 fps |
| --- | --- | --- | --- |
| 8 | 1.76 m/s | 41 D/s | 1.37 / 0.69 / 0.34 / 0.17 D |
| 10 | 1.58 m/s | 37 D/s | 1.23 / 0.62 / 0.31 / 0.15 D |
| 12 | 1.44 m/s | 34 D/s | 1.12 / 0.56 / 0.28 / 0.14 D |

Compared with the limits:
- **Blur, 30 fps:** if exposure is near 1/30 s, the smear is 1.1–1.4 D, against a 0.67 D axis limit
  (0.49 D diagonal). **Exceeded** unless the contrast happens to be just right. At 60 fps it's 0.56–0.69 D:
  **borderline**. At 120/240 fps it's well inside.
- **Second sighting, 30 fps:** 1.12–1.37 D per frame against 1.5 D in the worst case. It passes only if no
  frame is missed. One missed frame at impact (putter over the ball, shaft merge) makes it 2.2–2.7 D:
  **exceeded** when the onset falls early in the interval.
- **Departure ring:** about 2–3 analysed chances at 30 fps; about 20 at 240 fps.
- **240 fps analysing every 8th frame:** same geometry as 30 fps.

**Conclusion:** at 30 fps, a normal six-foot putt exceeds the blur threshold under typical indoor auto
exposure and sits right at the edge of the tracking gate. That matches "slow putts work, normal putts
don't". At 120/240 fps with stride 1 and short exposure, all current thresholds have a large margin, so if
fast putts still fail there, look first at exposure, stride/drops and putter interference.

**Limitations of this section:** it uses an ideal axis-aligned roll, ignores rolling-shutter skew
(significant for a fast ball at long frame readout), lens distortion, the ball's height and the grid
quantisation of about 0.03–0.1 D per cell. Exposure, τ, *j*, *s*, D in pixels and stride all come from
runtime.

---

## 5. Confirmed findings versus hypotheses

**Confirmed (code)**
- Default 1080p at the device-default 30 fps. The capture mode is not persisted between launches.
- No exposure cap; exposure, white balance and focus are locked at whatever auto chose after learning.
- Analysis stride 1–8, timed on analysis only; recorder and stats work isn't counted.
- Ball candidates must be near-round and size-matched; no streak model.
- Departure must be seen inside the jitter–4 D ring; sightings beyond 4 D are ignored while Ready.
  1 s later → "ball hidden or picked up".
- Wrong-size blob during tracking → "ball lifted"; same-size blob near the address → "ball back at address".
- No putter rejection; luma-only detection; the largest candidate in the square starts settling.
- With aim "any", forward means any direction.
- Velocity is initialised from the last at-address frame; 2-point constant-velocity prediction.
- Learning is counted in frames, not seconds.
- The Vision trajectory request runs on the full frame at ≤60 fps during Ready/Tracking.
- Research clips: lossy H.264 at the source rate and resolution, original PTS kept, ±2 s windows from a
  12 s history; rejected attempts are kept only in diagnostic mode.
- The C++ replay re-runs coordinates only, never the detector.

**Confirmed (field)**
- Slow putts count and draw the path (putts 4–6 in clip 2, about 30 cm followed before leaving the ROI).
- Fast putts show streaks several ball lengths long (clip 1).
- "Ball hidden or picked up", "ball lifted" and "ball back at address" all appear during putting.
- The cyan circle sits on the putter stripes at times.
- Setup showed 1080p/30 delivered before 240 was applied.

**Hypotheses (need runtime data)**
- Actual exposure time in the field (expected near the frame duration at 30 fps).
- That 240 fps was actually delivered and analysed at stride 1 after Apply.
- That recording or the Vision request causes drops.
- How often putter stripes or shaft merging hide the ball at impact.
- That putt 3 in clip 2 was a false count on the putter.
- That the exposure lock at 240 fps happens before auto exposure settles.
- That SwiftUI rendering has a measurable effect on processing time.

---

## 6. Missing runtime telemetry

Already available and needed from a field session (ask for these first):
- ⓘ line: delivered fps, stride, `processMs`, camera drops.
- Export manifest: `exposureSeconds`, `iso`, `exposureLocked`, requested vs delivered fps.
- `frames.csv`: `analyzed`, ball position and diameter, candidate count, `dropped_before`.

Not logged today:
1. **Per-frame exposure and ISO** from each sample buffer's metadata (only a single value is taken at export).
2. **Drop reason and time** for every dropped frame.
3. **Per-frame timing:** processing time, queue latency (now − PTS), recorder append time.
4. **Active format details:** binned, field of view, fps range, HDR state, session preset.
5. **Every region the detector considered**, accepted or not: centre, box, area, fill, aspect, peak and
   mean brightness, and the reason for rejection (area, fill, aspect, expected size). This is the single
   most useful addition for blur and putter work.
6. **Classifier internals per frame while Ready or Tracking:** predicted point, gate radius, velocity
   estimate, candidates inside and outside the gate, and why none matched.
7. **Contrast at address:** ball peak brightness, local mat brightness, threshold, giving τ.
8. **Stride changes over time**; thermal state; Low Power Mode.
9. **Capture mode in effect for each attempt** (requested and actual), in `attempts.csv`.
10. **Recorder back-pressure:** times when `isReadyForMoreMediaData` was false.

---

## 7. Recommended fixes, ranked by impact and effort

| # | Fix | Impact | Effort | Notes |
| --- | --- | --- | --- | --- |
| 1 | **Short exposure policy**: custom exposure with a maximum duration (for example 1/1000–1/2000 s, chosen in Setup) and ISO raised to keep brightness; set it before the lock; log it per frame | High | Low–Med | Removes most blur at any fps. Needs enough light; the stand's shadow over the square matters more once exposure is short |
| 2 | **Persist and re-apply the capture mode**; show delivered fps and stride on the main screen; warn when delivered < requested or stride > 1 | High | Low | Makes field tests trustworthy |
| 3 | **Departure logic**: when the address empties, accept a moving ball anywhere in the ROI that is consistent with motion from the address, with a search radius scaled by Δ (≥ *v_max*·Δ); keep looking beyond 4 D; send a `lostAtAddress` with motion evidence to Needs review instead of a silent reject | High | Med | Fixes "hidden or picked up" on real putts |
| 4 | **Putter rejection**: a mat-coloured ring test around each candidate (the chroma plane is already in the buffer), reject candidates attached to or inside a large moving non-mat region, track the putter blob separately, prefer the ball over stripes at the address | High | Med | Also needed later for putter speed and path |
| 5 | **Blur-tolerant candidates while Tracking**: accept elongated regions whose minor axis ≈ D and whose major axis lines up with the predicted motion; use the minor axis for the size check | Med–High | Med | Streak length / exposure time gives a second speed estimate |
| 6 | **Tracker**: constant-velocity Kalman or alpha-beta filter with explicit handling of missed frames; initialise speed with an upper-bound prior, not from the address time | Med | Med | Do after 3 and 5 |
| 7 | **Stride and drops**: time the whole callback, not just analysis; remove the Vision trajectory request or move it off the frame queue | Med | Low | |
| 8 | **Learning in seconds** (≥0.4 s for auto exposure to settle) | Low–Med | Low | Matters at 120/240 |
| 9 | **Telemetry** in section 6 | Enabler | Low–Med | Do first |
| 10 | **Offline detector replay** on recorded clips (a Swift CLI in macOS CI, or the Windows bridge) with a regression set of Chris's putts | Enabler for accuracy | Med–High | Required before tuning thresholds with confidence |

Not recommended now:
- **OpenCV on iOS**: adds size and solves nothing listed. It is useful in the Windows replay lab for video
  decoding and prototyping.
- **Metal**: no evidence that compute is the bottleneck; the grid is at most 25,600 cells. Revisit only
  for full-resolution putter-face work at 240 fps.
- **A C++ vision core now**: follow CLAUDE.md (portable math first, iOS integration after parity). Move
  the detector to shared code only once offline video replay exists to prove parity.

---

## 8. Proposed v0.3.1 implementation plan

Named v0.3.1 as requested. It would be built on `feature/v0.4-field-fixes`, because the v0.4 overlay and
aim fixes are already validated in the field. Each phase is a separate commit with synthetic tests and a
CI build, and the count logic changes only in phases 3–4.

**Phase 0: telemetry and trust (no behaviour change)**
- Log per-frame exposure, ISO, timing, drop reasons, region list, gate internals and format details
  (section 6), into `frames.csv`, a new `regions.csv` and the manifest.
- Persist and re-apply the capture mode; show fps and stride on the main screen.
- Tests: export schema round-trip, mode persistence, the parser in `replay/` still passes.

**Phase 1: capture**
- Exposure cap setting with custom exposure and ISO; time-based learning; whole-callback stride timing;
  Vision trajectory request removed from the frame queue.
- Tests: stride maths with the recorder cost included; learning duration at 30 and 240 fps (synthetic
  timestamps).
- Device: confirm `exposureSeconds` ≤ the chosen cap and stride 1 at 240 fps.

**Phase 2: departure and association**
- Search radius scaled by Δ; address-vacated logic; sightings beyond 4 D accepted when consistent with
  motion; `lostAtAddress` with motion evidence → Needs review; velocity prior.
- Tests: synthetic putts at 1.0–3.0 m/s, 30/60/120/240 fps, strides 1/2/4/8, with 0–2 missed frames at
  impact, every onset phase. Counts must match the table in section 4.7 or better.

**Phase 3: putter rejection and blur**
- Ring test, putter blob exclusion, streak candidates.
- Tests: synthetic putter stripes at the address during and after impact (must never count or keep
  Ready alive); streaks 0.5–2 D at every angle.

**Phase 4: tracker**
- Kalman or alpha-beta filter with missed-frame handling.
- Tests: same scenarios with noise; follow-through track error.

**Phase 5: offline replay**
- Run the detector on recorded research clips; build a labelled regression set from field sessions; CI
  runs it on every change.

---

## 9. Physical device testing procedure

Build, install and the general notes template are in the README and `docs/TEST-PROTOCOL.md`; this adds
the blocks for this audit.

**Setup, once per session**
1. Stand at about 25 in, phone flat, long side along the mat. Measure and note the lens height and the
   visible mat length ahead of the ball.
2. Light the square (a lamp so the stand's shadow isn't over the ball). Note the lighting.
3. Square about 3–4 ball widths. Aim "any".
4. More → Setup → turn on **Record research clips** and **Keep rejected/diagnostic clips**.
5. Pick the capture mode for the block, tap Apply, then open ⓘ and screenshot the fps · stride · ms ·
   drops line **after** about 5 s. Repeat the screenshot at the end of each block.

**Blocks** (run each at 30 fps and at 240 fps, or 120 if 240 isn't offered)

| Block | What | Count | What it tests |
| --- | --- | --- | --- |
| A | Ball at rest, no putter, 30 s | 1 | stability, noise, stride at rest |
| B | Putter waggles and sets down near the ball, no stroke, then rests the putter head over the ball for 2 s | 10 | putter false candidates; must give 0 counts |
| C | Slow putts (finish about 1–2 ft past the square's edge) | 10 | baseline |
| D | Normal six-foot putts at a hole or a target 6 ft away | 20 | the failing case |
| E | Firm putts (as for 10–15 ft) | 10 | the upper limit |
| F | Pick the ball up by hand, put it back | 5 | correct rejections |

**Record per block**
- Your own tally: putts hit, putts counted, Needs review, and each "Not counted" reason shown.
- The ⓘ screenshot (fps, stride, ms, drops).
- End & export after each mode, so each export covers one capture mode.

**Optional ground truth**: a second phone filming Slo-mo from the side for speed checks, or a roll-test
Stimp reading of the mat (needed to tighten section 4.8).

**What we'll look at from the exports**: exposure time and ISO, stride and drops during each putt, the
first frame each putt was seen and at what distance, the clips of every missed putt (diagnostic mode),
and whether the cyan circle locked onto the putter.
