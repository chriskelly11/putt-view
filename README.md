# Putting Sim

A native iOS putting simulator that uses the iPhone camera. It's built in phases, and each phase is tested on a real iPhone before the next one starts.

| Phase | Goal | Status |
| --- | --- | --- |
| 0 | Dev environment: write on Windows, build on GitHub's cloud Mac, install over USB | In progress |
| 1 | Putt counter: count putts as each ball leaves a start box | In progress |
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

## Phase 1: using the putt counter

1. Mount the phone above the mat looking down, with nothing in the start box.
2. Open the app and wait for **Place a ball in the box** (it learns the empty mat first).
3. Drag the box over your ball position. Drag the yellow corner to resize it to about 2-3 ball widths.
4. Set a ball down. After about 0.6 s you'll hear a tick and the box turns green (**Ready**).
5. Putt. When the ball leaves the box, it counts +1 with a sound.
6. If it miscounts, use **+ / −**. Those corrections are logged and shown in History as the detector's accuracy.

Tips:

- Lots of even light works best. Tap **Relearn mat** after changing the lights.
- If it misses balls, lower **Sensitivity**. If it counts without a ball, raise it.
- Known limits: picking up the ball by hand also counts, and a shiny putter top can fool it.
