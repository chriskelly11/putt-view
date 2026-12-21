# Putting Sim

A native iOS putting simulator that uses the iPhone camera. It's built in phases, and each phase is tested on a real iPhone before the next one starts.

| Phase | Goal | Status |
| --- | --- | --- |
| 0 | Dev environment: write on Windows, build on GitHub's cloud Mac, install over USB | In progress |
| 1 | Putt counter: count putts as each ball leaves a start box | v0.3 testing |
| 2 | 240 fps capture, dropped-frame and thermal logging | Planned |
| 3 | Ball speed and launch direction | Planned |
| 4 | Putter tracking (markers) | Planned |
| 5 | Simulator (greens, slopes, cup) | Planned |

## How the build works (no Mac needed)

1. Edit the Swift code on your PC (VS Code works) and push to `main`.
2. GitHub Actions runs on a cloud Mac. It generates the Xcode project from `project.yml` with XcodeGen, compiles a real iPhone build with Xcode, and uploads `PuttingSim-unsigned.ipa`.
3. On your PC, Sideloadly signs the IPA with a free Apple ID and installs it on the iPhone over USB.

There's no `.xcodeproj` in the repo; it's generated from `project.yml` on every build.

## Install on your iPhone (free Apple ID)

One-time setup on the PC:

1. Install Apple's device drivers: install **iTunes for Windows** from apple.com (not the Microsoft Store version), or **Apple Devices** from the Microsoft Store. Plug in the iPhone and tap **Trust** on the phone.
2. Install **Sideloadly** from https://sideloadly.io.
3. Create a separate free Apple ID for signing (recommended, so your main one isn't entered into a third-party tool).

Each time there's a new build:

1. On GitHub: **Actions** → latest green run → download **PuttingSim-unsigned-ipa** and unzip it to get `PuttingSim-unsigned.ipa`.
2. Open Sideloadly, pick your iPhone, drag the IPA in, enter the signing Apple ID, and click **Start**.
3. First install only, on the iPhone:
   - Settings → General → VPN & Device Management → tap the Apple ID → **Trust**.
   - If asked, turn on Settings → Privacy & Security → **Developer Mode** and restart.
4. Free signing expires after 7 days. Re-run Sideloadly with the same IPA and Apple ID to renew it. Don't delete the app first, or you'll lose its saved sessions.

## Phase 1: using the putt counter (v0.3)

The screen is the camera. The top edge shows the state (word + color), recording health and the count; the bottom edge has the controls. Nothing default sits on the square or one ball-width around it.

1. Mount the phone looking down at the mat and keep it still. If the phone moves, the app shows **Hold still**, pauses counting, and relearns the mat once it settles.
2. Wait for **Searching** (it shows **Learning mat** first, then locks exposure, focus and white balance).
3. Drag the square over your ball spot; drag the yellow handle to resize it to about 2–3 ball widths. The square can't be dragged under the bars.
4. Optional: tap the **arrow** button to set the target direction (any → up → right → down → left). With a direction set, rolls the wrong way are rejected.
5. Set a ball down. **Settling** → after about 0.7 s of stillness, a tick and **Ready** (green).
6. Putt. **Tracking** follows the ball out of the square; once it has rolled about 1¼ ball widths forward on a steady path it counts (+1, **Counted**). Nudges, pickups, a hand or putter covering the ball, and practice strokes don't count. After a nudge it settles again where the ball stopped.
7. Use **+ / −** for any miscount. Long-press either for a reason (missed putt, adjustment counted, pickup counted, counted twice). Corrections are added to the log, never edited into it.
8. **Needs review** means something left the address but the app couldn't be sure it was a putt. It is not counted; long-press **+** to add it if it was.

**More** (…) holds Setup, Save recent attempt, Review attempts, End & export, History, Export event log, Snapshot, Relearn mat, Sound, Counting engine (v0.3 classifier or v0.2 fallback) and New session. **ⓘ** opens the details drawer (fps, detector numbers, last attempt, ball brightness slider). **Pause** stops counting without ending the session.

**Export event log** writes `decisions.csv`, `attempts.csv`, `ledger.csv` and `meta.json` to Files > On My iPhone > Putt Counter > logs and opens the share sheet.


### Research recording, setup and export (v0.3 B)

- **More → Setup:** pick a capture mode from the list this camera actually reports (unsupported modes are greyed out with the reason) and tap **Apply**; the selected and delivered fps are both shown and exported. Turn on **Record research clips** (off by default), optional diagnostic clips, **Spoken prompts**, measurements (inches or cm, with "Mark measurements current"), **Show tracking area** for a rehearsal roll, and **Guided** practice (10 slow / 10 medium / 10 firm).
- With recording on, every counted or needs-review putt is saved automatically with about 2 s before and after, from the camera's original frames. The top bar shows **REC** health. "Saved" is said only after the clip is on disk. Counting never waits for recording; if storage runs low, recording stops and counting continues.
- **More → Save recent attempt** keeps the last ~12 s by hand (works even when nothing counted).
- **More → Review attempts:** swipe right "was a putt", left "not a putt" (both go through the correction log); long-press to change the block.
- **More → End & export:** finishes clips and writes one ZIP to Files > On My iPhone > Putt Counter > exports, then opens the share sheet and starts a new session. On Windows, check it with:
  `powershell -ExecutionPolicy Bypass -File tools\Verify-PuttSession.ps1 -Path <the .zip>` (add `-Decode` with ffmpeg installed), and replay it with `replay/` (see `replay/README.md`).

### When it doesn't work

- **No cyan circle on the ball:** lower **Ball brightness** in the drawer. If the circle shows up on mat lines or the putter, raise it.
- **Cyan circle appears somewhere other than the ball:** open the drawer and read the mapping line. Save a snapshot and share it.
- **Lights changed:** More → **Relearn mat**.
- **Snapshots:** More → Save snapshot. Files land in Files > On My iPhone > Putt Counter > snapshots: `frame.png` (whole view; square in white, tracking area in grey), `box.png`, `box-mask.png` and `info.json`.
- If v0.3 misbehaves, More → Counting → **v0.2 fallback** restores the old counter.

Known limits: a hand roll that looks like a putt counts. A white or chrome putter head the size of a ball can be mistaken for the ball.

## Development

- Counting logic lives in `Packages/PuttCore` (pure Swift, no UIKit/AVFoundation). CI runs `swift test` there on every build; the tests use synthetic traces only.
- Windows replay (C++17, CMake/CTest, `putt-replay` CLI): `replay/README.md`; future Swift bridge: `docs/replay-bridge.md`.
- Status, results and the next ticket: `docs/PUTTING-STATUS.md`.
