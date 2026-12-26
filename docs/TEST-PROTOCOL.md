# Phone test protocol (v0.3, camera check added in v0.5, putter check in v0.6, speed check in v0.7)

How to collect test data Claude can actually analyse. Each block below is a separate session with one export, so every result maps to a known test. Build and install steps are in `README.md`.

**The golden rule:** when the app gets something wrong, keep evidence of it.
- A putt that wasn't counted: tap **More → Save recent attempt** right away (within ~10 s).
- A count that shouldn't have happened: write down its number.

Counted putts save their own clips. Misses don't unless you do this.

## Before you start (once per day / per phone)

1. Phone charged above 50%, Do Not Disturb on, Low Power Mode off, lens wiped.
2. Mount the phone on the stand looking down at the mat. Measure **lens to mat** with a tape, in inches. Don't move the stand during a block; if you do, note it.
3. Steady lighting (no sun patches moving across the mat). Use a plain white ball.
4. Open the app → **More → Setup**:
   - Capture mode: the best mode Block 0 confirmed (1080p / 240 if it held ≈240 delivered and analyzed; otherwise **1080p / 30 fps**, the known-working mode) → **Apply**. The choice is remembered between launches.
   - Exposure: **1/1000** (or the fastest setting without a Low light warning).
   - **Record research clips**: on. **Keep rejected/diagnostic clips**: on, so near-misses are kept too.
   - **Spoken prompts**: on if you want them.
   - Measurements: type lens height, and the distances **visible behind** and **ahead of** the ball (lay a tape on the mat and read the screen edges), then **Mark measurements current**.
   - **Show tracking area**: on. Roll one slow and one firm putt; if the ball stays inside the dashed box the whole way, turn on **Rehearsal: whole roll stays in view**, then turn the guide off.
   - Practice: **Free** for blocks 1–2, **Guided** for block 3.
5. Drag the square onto your ball spot, about 2–3 ball widths wide. Leave the **arrow** on **any**. After 3 counted putts, tap **Use it** on the aim offer if the arrow it draws points the way your putts roll (**Flip** if it points back at you).
6. Start a notes file for the day (template at the bottom).

## Block 0: Camera check (v0.5, 5 minutes, no export needed)

Screenshots are enough here. Don't run blocks 1–5 until 240 fps holds.
1. **More → Setup** → Capture mode **1080p / 240 fps** → **Apply**. Exposure: **1/1000**. Under the list, check **Requested 240 · delivered ≈240 · analyzed ≈240**.
2. Back on the camera: the small line under REC should read about `240 fps · A 240 · 1/1000` in white. If it is orange, tap it and screenshot the **Camera** section.
3. Force-quit the app and reopen it: within a few seconds the line should show 240 and 1/1000 again (the mode and exposure are remembered).
4. Try **1/2000**, then **Auto**. Note whether a **Low light** warning appears and what the A number does.
5. Putt 5 firm putts at 1/1000 with research clips off. Note how many counted, plus the A number and **load %** from the Camera section.

Write the numbers in the notes template (Block 0 line).

**Between blocks:** **More → End & export**. That finishes the clips, saves one ZIP and starts a fresh session. Wait for the "Exported …" message (a share sheet opens; you can close it) before starting the next block.

## Block 1: Alignment (2 minutes)

1. Ball in the square, wait for **Ready**.
2. Take a phone **screenshot** (side button + volume up).
3. Tap **ⓘ**, screenshot the details drawer (shows fps, mapping %, state).
4. **More → Save snapshot**.
5. Note in your notes whether the cyan circle sits on the ball and the square corners look right.
6. **End & export**.

## Block 2: False-count test (target 0 counts)

Free mode. Do each part in order, about 3 s pause between actions. After each part, write down the count on screen.

| Part | Action ×10 | Expected count |
|---|---|---|
| 2a | Adjust the ball inside/near the square **before** Ready appears | 0 |
| 2b | Wait for **Ready**, then nudge/adjust the ball | 0 |
| 2c | Pick the ball up and put it back | 0 |
| 2d | Practice strokes over a ball at address (don't hit it) | 0 |

If something counts, note **part + action number** (e.g. "2b #6 counted"), then fix it with **−** (long-press → choose the reason). **End & export**.

Optional but very useful for this block: start an iOS **screen recording** (Control Centre) before it, so the status labels are visible. Note if the app felt slower with it on.

## Block 3: Putting test (target 30 counts)

Setup → Practice → **Guided** (10 slow, 10 medium, 10 firm; the top bar shows progress).

- In each speed group, start **3 of the 10** noticeably off-line (left or right of the arrow) and note which numbers.
- Let each ball roll out of view; don't stop it by hand in the frame.
- **Missed count** → **More → Save recent attempt**, then **+** (long-press → Missed putt). Note the number.
- **Double or extra count** → note the number, then **−** with the reason.

Write down per group: putts hit, count shown, misses (numbers), extras (numbers). **End & export**.

## Block 4: Hands-free run (target 20/20 clips)

Best stable mode (1080p/30 unless an earlier test showed a better one). Free mode. Putt 20 in a row without touching the phone, except Save recent attempt if one is missed. **End & export**.

Then separately: one putt, then **More → Save recent attempt** to check manual saves. **End & export**.

## Block 5: Mode comparison (only after blocks 1–4 look good)

For each mode the Setup list allows (e.g. 1080p / 60, 1080p / 120, 1080p / 240, 4K / 30): **Apply**, wait for **REC**, putt **5 medium** putts, **End & export**. In your notes, write the mode and the requested / delivered / analyzed fps from the small line under REC or the **Camera** section of **ⓘ**.

## Block 6: v0.6 putter check (about 30 minutes)

Build 0.6.0 (4) (check it in iPhone Settings → General → iPhone Storage → the app, or in the export manifest `appVersion`). Settings: REC on, exposure 1/1000, aim set (tap "Use it" when the app suggests one, or set it yourself).
1. 10 normal 6-foot putts with your usual putter. Target: 10 counts, straight line each time.
2. 10 putts with a different putter (white or chrome heads and white alignment lines are the interesting ones). Target: 10 counts.
3. 10 fake moves, then let the ball sit: set the putter head over the back of the ball and hold it there 2 s; waggle behind the ball; nudge the ball an inch with the putter; pick the ball up and put it back; step onto the mat in view. Target: 0 counts.
4. Note any miss or extra count with the putt number shown on screen.
5. Export and send only: frames.csv, events.csv, attempts.csv, decisions.csv, tracks.csv, manifest.json. Videos only if asked.

## Block 7: v0.7 speed and direction check (about 30 minutes)

Build 0.7.0 (5). Put a lamp over the mat so the top bar shows about 240 fps at 1/1000 (if it stays near 135 fps, use Auto exposure instead). REC on.
1. ••• → **New session**. Set an aim pointing at the hole (aim button, or "Use it" on the suggestion).
2. ••• → **Ruler check (testing)**: tap the mat's 6 ft long tick, then the 5.5 ft long tick, enter 6, Save. Note the toast ("ball scale is X% larger/smaller").
3. Mevo (if used): set up behind the ball per its manual, out of the camera view.
4. Hit about 20 putts from 6 ft. If the Mevo misses one, note its number.
5. Roll 5 balls by hand straight along one of the mat's long lines (true direction 0°).
6. Tap the putt count to open the table: check each row has a speed and a direction. Swipe "Not a putt" on any wrong count.
7. ••• → End & export. Send attempts.csv, events.csv, decisions.csv, tracks.csv, shots.csv, manifest.json, plus a screenshot of the Mevo shot list.

## Getting the data to the PC

1. On the phone: Files → On My iPhone → **Putt Counter** → **exports**. Select the ZIPs → Share → AirDrop to the PC (or copy over USB/iCloud). Send screenshots and any screen recordings the same way.
2. On the PC, put everything for one day in a folder **outside the repo**, for example:
   `C:\Users\ichri\Documents\PuttData\2026-12-21-duo\`
   with the ZIPs, screenshots and your `notes.txt`. Recordings never go into Git.
3. Optional self-check:
   ```powershell
   powershell -ExecutionPolicy Bypass -File tools\Verify-PuttSession.ps1 -Path "C:\Users\ichri\Documents\PuttData\2026-12-21-duo\PuttSession-<stamp>.zip" -Decode
   ```
4. Tell Claude the folder path. Claude will verify every export, line it up with your notes by block and putt number, replay it, and report misses, extras and clip quality.

## Notes template (copy into notes.txt)

```
Date / time:
Phone model + iOS:            App version (from manifest, or "today's build"):
Lens to mat (in):             Visible behind / ahead of ball (in):
Mat / surface:                Lighting:
Ball:                         Putting distance (ft):

Block 0 camera: delivered __ analyzed __ exposure __ load % __ low-light warning at 1/2000? (y/n) restored after relaunch? (y/n) firm putts counted __ of 5
Block 1 alignment: circle on ball? (y/n)   corners OK? (y/n)   mapping % in drawer:
Block 2 counts after each part: 2a __  2b __  2c __  2d __   which actions counted:
Block 3 slow:   hit __ count __ misses # __ extras # __ off-line # __
        medium: hit __ count __ misses # __ extras # __ off-line # __
        firm:   hit __ count __ misses # __ extras # __ off-line # __
Block 4: putts __  counted __  clips that looked right __  manual save worked? (y/n)
Block 5: mode __ requested fps __ delivered fps __ analyzed fps __ (repeat per mode)
Stand moved / phone got hot / app crashed or froze / anything odd:
Export ZIP names in order:
```
