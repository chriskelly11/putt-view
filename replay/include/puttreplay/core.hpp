// puttreplay core: portable C++17, no file I/O, no platform APIs, no OpenCV.
//
// Coordinate replay. This library recomputes per-attempt metrics from ball observations that
// the phone already exported (frames.csv). It tests the math, not the pixel detector: a result
// here says nothing about whether the detector found the ball correctly in the video.
//
// "Interval speed" is the least-squares ball speed over a fixed window after the estimated
// onset. It is NOT Mevo+ (or any launch monitor's) launch speed and must never be reported as one.
#pragma once

#include <cstddef>
#include <cstdint>
#include <optional>
#include <string>
#include <vector>

namespace puttreplay {

struct Vec2 {
    double x = 0;
    double y = 0;
};

/// Quality flags (bitmask). Flags never change a number; rejection reasons do.
enum QualityFlag : std::uint32_t {
    kFlagNone = 0,
    kFlagDuplicateTimestampDropped = 1u << 0,  ///< identical PTS rows; first kept
    kFlagGapInWindow = 1u << 1,                ///< a frame interval in the fit window > gapFactor x median
    kFlagNoTarget = 1u << 2,                   ///< no measured target direction: no signed direction
    kFlagScaleEstimated = 1u << 3,             ///< scale from ball diameter in pixels, not a measurement
    kFlagSetupCalibrationNotCurrent = 1u << 4, ///< the phone said its setup measurements were stale
    kFlagIrregularTiming = 1u << 5,            ///< frame intervals vary > 25% of the median
    kFlagDiameterUnstable = 1u << 6,           ///< ball diameter varies > 15% in the window
};

std::string flagsToString(std::uint32_t flags);

/// One frame's ball observation, in camera-buffer pixels (x right, y down), at capture time.
struct Observation {
    double t = 0;                ///< seconds, capture presentation time
    std::int64_t ptsValue = 0;   ///< original integer PTS (t = ptsValue / timescale)
    std::int32_t timescale = 0;
    std::int64_t sourceIndex = -1;
    bool analyzed = true;        ///< false = the detector skipped this frame (stride), not a miss
    bool hasBall = false;
    Vec2 p;
    double diameterPx = 0;
};

/// Pixel formats a future frame source may hand over. Core math never reads pixels.
enum class PixelFormat { Gray8, BGRA8, NV12Luma };

/// Non-owning view of one decoded frame for later pixel processing (OpenCV may wrap this
/// without copying). Lifetime: valid only for the duration of the call that receives it; the
/// producer (decoder, or on iOS the CVPixelBuffer lock) owns the memory. Copy what you keep.
struct FrameView {
    const std::uint8_t* data = nullptr;
    int width = 0;
    int height = 0;
    std::ptrdiff_t strideBytes = 0;  ///< may exceed width x bytesPerPixel (row padding)
    PixelFormat format = PixelFormat::Gray8;
    double t = 0;
    bool valid() const;
    int bytesPerPixel() const;
    /// Luma/gray value at (x, y); BGRA returns an integer Rec.601 approximation.
    std::uint8_t lumaAt(int x, int y) const;
};

enum class ScaleSource { None, Measured, BallDiameterEstimate };
const char* toString(ScaleSource s);

struct Calibration {
    ScaleSource source = ScaleSource::None;
    double pxPerMeter = 0;               ///< used when source == Measured
    std::optional<Vec2> targetDirection; ///< measured target axis in buffer pixels
    bool setupCalibrationCurrent = true; ///< from the export's notes.calibrationValid
    bool scaleValid() const;
};

struct FitOptions {
    double windowSeconds = 0.2;
    int minSamples = 3;
    double gapFactor = 1.5;
    double ballDiameterMeters = 0.04267;  ///< regulation minimum, used only for the estimate
};

enum class ResultStatus { Ok, DiagnosticOnly, Rejected };
const char* toString(ResultStatus s);

struct AttemptInput {
    std::string attemptId;
    std::string clipId;
    std::optional<double> estimatedOnset;
    std::optional<double> firstMotion;
    std::vector<Observation> observations;  ///< in export order
};

struct AttemptResult {
    std::string attemptId;
    std::string clipId;
    ResultStatus status = ResultStatus::Rejected;
    std::string rejectionReason;   ///< set when Rejected
    std::string diagnosticReason;  ///< set when DiagnosticOnly (e.g. no_valid_physical_scale)
    ScaleSource scaleSource = ScaleSource::None;
    std::optional<double> pxPerMeter;
    std::optional<double> intervalSpeedMps;    ///< only with a valid physical scale
    std::optional<double> intervalSpeedPxPerS;
    std::optional<double> directionDeg;        ///< signed, relative to the measured target
    std::optional<double> fitStart;
    std::optional<double> fitEnd;
    int validSamples = 0;
    int droppedDuplicates = 0;
    std::uint32_t flags = kFlagNone;
};

/// Signed angle from `from` to `to` in degrees, (-180, 180]. Positive = clockwise as seen in
/// the camera buffer (x right, y down). Mirroring a track across the target axis negates it.
double signedAngleDegrees(Vec2 from, Vec2 to);

/// Least-squares velocity (px/s) of (t, p). Requires >= 2 samples with distinct times.
std::optional<Vec2> leastSquaresVelocity(const std::vector<Observation>& samples);

/// Per-attempt interval metrics. Pure function: same input, same output, no I/O.
AttemptResult computeInterval(const AttemptInput& in, const Calibration& cal, const FitOptions& opt = {});

}  // namespace puttreplay
