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

1. Code is edited on the PC and pushed to GitHub.
2. GitHub Actions (`.github/workflows/build.yml`) runs on a cloud Mac. It generates the Xcode project from `project.yml` with XcodeGen, compiles an unsigned iPhone build, and uploads it as the artifact **PuttingSim-unsigned-ipa**. The same workflow also runs the Swift tests (`test-core`) and the Windows/Linux C++ replay tests (`replay-cpp`).
3. On the PC, Sideloadly signs the IPA with a free Apple ID and installs it over USB.

There's no `.xcodeproj` in the repo; it's generated from `project.yml` on every build.

**When does a build run?** Automatically on every push to `main`. Any other branch (currently `feature/v0.3-research-alpha`) builds only when started by hand:

```powershell
gh workflow run build.yml --repo chriskelly11/putt-view --ref feature/v0.3-research-alpha
```

Check on it (or open GitHub → Actions):

```powershell
gh run list --repo chriskelly11/putt-view --workflow build.yml --limit 5
```

Use only a run whose four jobs are all green: build, test-core, and the two replay-cpp jobs.

## Install on your iPhone (free Apple ID)

### One-time setup on the PC

1. Install Apple's device drivers: **iTunes for Windows** from apple.com (not the Microsoft Store version), or **Apple Devices** from the Microsoft Store. Plug in the iPhone and tap **Trust** on the phone.
2. Install **Sideloadly** from https://sideloadly.io.
3. Install the GitHub CLI and sign in once: `winget install GitHub.cli`, then `gh auth login`. (Optional; the GitHub website works too.)
4. Use a separate free Apple ID for signing (recommended, so your main one isn't entered into a third-party tool).

### Each new build

1. Download the IPA from the latest green run of the branch you're testing. In PowerShell:

   ```powershell
   $branch = "feature/v0.3-research-alpha"
   $id = gh run list --repo chriskelly11/putt-view --workflow build.yml --branch $branch --status success --limit 1 --json databaseId --jq '.[0].databaseId'
   $dest = "$env:USERPROFILE\Downloads\putt-ipa-$id"
   gh run download $id --repo chriskelly11/putt-view -n PuttingSim-unsigned-ipa -D $dest
   explorer $dest
   ```

   Without the CLI: GitHub → **Actions** → the latest green run for the branch → **Artifacts** → **PuttingSim-unsigned-ipa**, then unzip it. Either way you get `PuttingSim-unsigned.ipa`.
2. Open Sideloadly, pick the iPhone, drag in `PuttingSim-unsigned.ipa`, enter the signing Apple ID and click **Start**. Installing over the existing app keeps its sessions, because the bundle ID (`com.chriskelly.puttingsim`) never changes.
3. First install only, on the iPhone:
   - Settings → General → VPN & Device Management → tap the Apple ID → **Trust**.
   - If asked, turn on Settings → Privacy & Security → **Developer Mode** and restart.
4. Open **Putt Counter** and allow camera access. The app version is recorded in `manifest.json` (research export) and `meta.json` (event log).
5. Free signing expires after 7 days. To renew, run Sideloadly again with the same IPA and Apple ID. Don't delete the app first, or you'll lose its saved sessions and clips.

**Rollback:** install the IPA from an older green run (a `main` run for v0.2, baseline `261ee40`). Inside the app, More → Counting → **v0.2 fallback** switches back to the old counter without reinstalling.

## Testing a build on the phone

For a full data-collection session, follow **`docs/TEST-PROTOCOL.md`** (blocks, notes template, how to hand the data to Claude). Quick version below; current open checks and known risks are in `docs/PUTTING-STATUS.md`. Write down misses and extra counts separately: a correct net total alone is not a pass.

**1. Counting (research recording off)**
- Square corners and the cyan ball circle line up on the real ball. Open **ⓘ** and check the mapping line is well under 2%.
- 10 adjustments before **Ready**, 10 after Ready, 10 pickups, 10 practice strokes: target 0 counts.
- 10 soft, 10 medium, 10 firm putts, including some started off-line: target 30 counts, no double count when the ball comes back.
- Note the line under **REC** (delivered fps · A analyzed fps · exposure); tap it for the Camera details. More → **Export event log** and send the files.
- v0.5 builds: run **Block 0: Camera check** in `docs/TEST-PROTOCOL.md` first (240 fps, 1/1000 exposure, restored after relaunch).

**2. Research clips and export**
- More → **Setup** → pick a mode → **Apply**, and turn on **Record research clips**. Wait for **REC** in the top bar.
- Putt 3 times, then More → **End & export**. The ZIP lands in Files → On My iPhone → Putt Counter → exports. AirDrop or copy it to the PC.
- On the PC, from the repo folder:

  ```powershell
  powershell -ExecutionPolicy Bypass -File tools\Verify-PuttSession.ps1 -Path "$env:USERPROFILE\Downloads\PuttSession-<stamp>.zip" -Decode
  ```

  `-Decode` needs ffmpeg (`winget install Gyan.FFmpeg`). Look for `RESULT: PASS`, then open the first, middle and last clip's segments.
- If those look right: 20 consecutive hands-free putts on the best stable mode. Target 20 matching, playable clips with the club and ball visible before and after. Test **Save recent attempt** separately.
- Record the device, phone height, framing, selected vs delivered fps, any failures and the verifier result.

**3. Replay on Windows (optional)**: see `replay/README.md`.

## Phase 1: using the putt counter (v0.3)

The screen is the camera. The top edge shows the state (word + color), recording health and the count; the bottom edge has the controls. Nothing default sits on the square or one ball-width around it.

1. Mount the phone looking down at the mat and keep it still. If the phone moves, the app shows **Hold still**, pauses counting, and relearns the mat once it settles.
2. Wait for **Searching**. It shows **Learning mat** first: the camera settles exposure (about ½–2 s), applies the exposure chosen in Setup, locks focus and white balance, then learns the empty mat under that final exposure.
3. Drag the square over your ball spot; drag the yellow handle to resize it to about 2–3 ball widths. The square can't be dragged under the bars.
4. Leave the **arrow** button on **any** (four-way arrows) to start. After 3 counted putts the app offers **"Use that as the aim?"**: **Use it** sets the aim to the median direction your putts rolled, **Flip** sets the opposite, **Not now** keeps "any". You can also tap the button to cycle any → up → right → down → left (→ learned). With an aim set, a roll more than 60° off it is **Needs review** with its angle (never counted, never silently dropped); a roll backwards is not counted. **More → Clear learned aim** removes a learned aim. The phone can be mounted either way round: the aim is converted with the same conversion as the square.
5. Set a ball down. **Settling** → after about 0.7 s of stillness, a tick and **Ready** (green).
6. Putt. **Tracking** follows the ball out of the square; once it has rolled about 1¼ ball widths forward on a steady path it counts (+1, **Counted**). Nudges, pickups, a hand or putter covering the ball, and practice strokes don't count; the status says why (**Not counted: ball adjusted**, **…hidden or picked up**, **…72° off aim**). After a nudge it settles again where the ball stopped.
   After a count the ball is still followed until it stops or leaves the tracking area. Its path stays on screen (cyan; orange for needs review) with a start dot and an end arrow until the next ball is Ready, or fades out over 5 s. A card under the status bar shows **Putt N · direction vs aim (or vs the nearest screen direction when aim is any) · distance tracked in pixels and ≈ cm by ball size · speed: not calibrated**. Following the ball never changes the count.
7. Use **+ / −** for any miscount. Long-press either for a reason (missed putt, adjustment counted, pickup counted, counted twice). Corrections are added to the log, never edited into it.
8. **Needs review** means something left the address but the app couldn't be sure it was a putt. It is not counted. A card stays on screen until you answer it: **Count it** adds the putt (through the correction log), **Not a putt** dismisses it. Only the latest one is shown; earlier ones are in **More → Review attempts**. Long-pressing **+** still works too.

**More** (…) holds Setup, Save recent attempt, Review attempts, End & export, History, Export event log, Snapshot, Relearn mat, Sound, Counting engine (v0.3 classifier or v0.2 fallback) and New session. **ⓘ** opens the details drawer (Camera section with fps, exposure, timing and warnings; detector numbers, last attempt, ball brightness slider). The small line under **REC** shows delivered fps · A analyzed fps · exposure, turns orange with ⚠ when something needs a look, and opens the drawer when tapped. **Pause** stops counting without ending the session.

**Export event log** writes `decisions.csv`, `attempts.csv`, `ledger.csv`, `tracks.csv` and `meta.json` to Files > On My iPhone > Putt Counter > logs and opens the share sheet.


### Research recording, setup and export (v0.3 B)

- **More → Setup:** pick a capture mode from the list this camera actually reports (unsupported modes are greyed out with the reason) and tap **Apply**. Requested, delivered and analyzed fps are shown. The applied mode is remembered and restored at launch; if it can't be, the app uses 1080p / 30 and says why. **Exposure**: Auto, 1/500, 1/1000 or 1/2000 (shorter freezes a fast ball; ISO rises to compensate, and a Low light warning appears if it can't). Changing it relearns the mat. Turn on **Record research clips** (off by default), optional diagnostic clips, **Spoken prompts**, measurements (inches or cm, with "Mark measurements current"), **Show tracking area** for a rehearsal roll, and **Guided** practice (10 slow / 10 medium / 10 firm).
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
