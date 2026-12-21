# Future Swift ↔ C++ bridge (design note, not implemented)

Status: **design only.** The sprint forbids C++ integration into iOS. The app keeps its Swift
logic (`Packages/PuttCore`). This note says how `replay/` could later back both platforms,
and what must be proven before any Swift logic is replaced.

## Shape

- Build `puttreplay_core` only (never `puttreplay_io`, which does file I/O) as a static library in
  an XCFramework (iOS device + simulator + macOS), wrapped by a SwiftPM binary target.
- Expose a **C ABI** (`extern "C"`, POD structs, no exceptions or STL across the boundary):
  `pr_compute_interval(const pr_observation* obs, size_t n, const pr_attempt_meta*, const pr_calibration*, const pr_fit_options*, pr_attempt_result* out)`.
  The Swift wrapper maps these to `AttemptRecord`-like structs. This avoids depending on Swift/C++
  interop modes and keeps MSVC, clang and the Swift toolchain independent.
- Errors come back as status codes plus a fixed-size reason string, never as exceptions.

## Buffer ownership

- **Observations:** the caller owns the array. C++ reads it during the call only and keeps no pointer.
- **Frames (`FrameView`):** non-owning. On iOS the producer locks the `CVPixelBuffer` base address,
  builds a `FrameView` (luma plane of `420YpCbCr8BiPlanarFullRange`, `bytesPerRow` as
  `strideBytes`), calls C++ synchronously, then unlocks. C++ must copy anything it keeps. Never
  retain a `FrameView` across frames or threads.
- **Results:** written into caller-allocated structs; no heap memory crosses the boundary.
- **Threading:** core functions are pure and re-entrant. Stateful pieces (a future C++ classifier)
  get an opaque handle created and destroyed by the caller, used from one queue at a time
  (the frame queue).

## Parity before replacement (gate for v0.5)

Nothing in Swift is replaced until a parity suite passes on **identical** inputs:

1. **Same frames:** recorded segments plus `frames.csv` from real exports (kept outside Git), and the
   synthetic traces from `TraceBuilder.swift` exported to the schema-1 format.
2. **Same timestamps:** integer `pts_value`/`timescale`, not rounded seconds.
3. **Same calibration:** identical target axis, scale source and `px_per_m`.
4. Compare per attempt ID: outcome, reason, onset, decision time, interval speed and direction, within
   stated tolerances (e.g. 1e-9 s timestamps, 1e-6 m/s, 1e-4°). Any lost coverage or regression blocks it.
5. Run on both CI hosts (macOS `swift test` + Windows CTest) from the same fixture files.

## OpenCV evaluation (for later pixel processing)

- Useful later for decoding-independent pixel work (blob detection, sub-pixel centroiding, lens
  undistortion from a calibration target). `FrameView` maps directly onto
  `cv::Mat(h, w, CV_8UC1, data, stride)` with no copy.
- **Not** needed for the math. It is large (tens of MB) on iOS and adds licence and maintenance
  surface. Keep it optional, behind a separate target (`puttreplay_cv`) that the core never depends on.
- Video decoding on Windows should stay outside the core (Media Foundation or FFmpeg in a tool),
  feeding `FrameView`s.
