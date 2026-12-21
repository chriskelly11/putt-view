#include "puttreplay/core.hpp"

#include <algorithm>
#include <cmath>

namespace puttreplay {

namespace {
constexpr double kPi = 3.14159265358979323846;

double median(std::vector<double> v) {
    if (v.empty()) return 0;
    std::sort(v.begin(), v.end());
    const std::size_t n = v.size();
    return n % 2 ? v[n / 2] : 0.5 * (v[n / 2 - 1] + v[n / 2]);
}
}  // namespace

std::string flagsToString(std::uint32_t f) {
    static const std::pair<std::uint32_t, const char*> names[] = {
        {kFlagDuplicateTimestampDropped, "duplicate_timestamp_dropped"},
        {kFlagGapInWindow, "gap_in_window"},
        {kFlagNoTarget, "no_target"},
        {kFlagScaleEstimated, "scale_estimated_from_ball_diameter"},
        {kFlagSetupCalibrationNotCurrent, "setup_calibration_not_current"},
        {kFlagIrregularTiming, "irregular_timing"},
        {kFlagDiameterUnstable, "diameter_unstable"},
    };
    std::string out;
    for (const auto& n : names) {
        if (f & n.first) {
            if (!out.empty()) out += '|';
            out += n.second;
        }
    }
    return out;
}

bool FrameView::valid() const {
    return data != nullptr && width > 0 && height > 0 && strideBytes >= static_cast<std::ptrdiff_t>(width) * bytesPerPixel();
}

int FrameView::bytesPerPixel() const { return format == PixelFormat::BGRA8 ? 4 : 1; }

std::uint8_t FrameView::lumaAt(int x, int y) const {
    if (!valid() || x < 0 || y < 0 || x >= width || y >= height) return 0;
    const std::uint8_t* row = data + static_cast<std::ptrdiff_t>(y) * strideBytes;
    if (format != PixelFormat::BGRA8) return row[x];
    const std::uint8_t* px = row + 4 * x;
    return static_cast<std::uint8_t>((29 * px[0] + 150 * px[1] + 77 * px[2]) >> 8);
}

const char* toString(ScaleSource s) {
    switch (s) {
        case ScaleSource::Measured: return "measured";
        case ScaleSource::BallDiameterEstimate: return "ball_diameter_estimate";
        default: return "none";
    }
}

const char* toString(ResultStatus s) {
    switch (s) {
        case ResultStatus::Ok: return "ok";
        case ResultStatus::DiagnosticOnly: return "diagnostic_only";
        default: return "rejected";
    }
}

bool Calibration::scaleValid() const {
    if (source == ScaleSource::Measured) return std::isfinite(pxPerMeter) && pxPerMeter > 0;
    return source == ScaleSource::BallDiameterEstimate;
}

double signedAngleDegrees(Vec2 a, Vec2 b) {
    const double cross = a.x * b.y - a.y * b.x;
    const double dot = a.x * b.x + a.y * b.y;
    return std::atan2(cross, dot) * 180.0 / kPi;
}

std::optional<Vec2> leastSquaresVelocity(const std::vector<Observation>& s) {
    if (s.size() < 2) return std::nullopt;
    double tm = 0, xm = 0, ym = 0;
    for (const auto& o : s) { tm += o.t; xm += o.p.x; ym += o.p.y; }
    const double n = static_cast<double>(s.size());
    tm /= n; xm /= n; ym /= n;
    double stt = 0, stx = 0, sty = 0;
    for (const auto& o : s) {
        const double d = o.t - tm;
        stt += d * d;
        stx += d * (o.p.x - xm);
        sty += d * (o.p.y - ym);
    }
    if (!(stt > 1e-18)) return std::nullopt;
    return Vec2{stx / stt, sty / stt};
}

AttemptResult computeInterval(const AttemptInput& in, const Calibration& cal, const FitOptions& opt) {
    AttemptResult r;
    r.attemptId = in.attemptId;
    r.clipId = in.clipId;
    if (!cal.setupCalibrationCurrent) r.flags |= kFlagSetupCalibrationNotCurrent;

    auto reject = [&r](const char* why) {
        r.status = ResultStatus::Rejected;
        r.rejectionReason = why;
        return r;
    };

    if (in.observations.empty()) return reject("no_clip_frames");

    // Timestamps: strictly increasing, except exact duplicates which are dropped (first kept).
    std::vector<Observation> obs;
    obs.reserve(in.observations.size());
    for (const auto& o : in.observations) {
        if (!std::isfinite(o.t)) return reject("unreadable_timestamp");
        if (!obs.empty()) {
            const double prev = obs.back().t;
            const bool samePts = o.timescale > 0 && o.timescale == obs.back().timescale && o.ptsValue == obs.back().ptsValue;
            if (samePts || o.t == prev) {
                ++r.droppedDuplicates;
                r.flags |= kFlagDuplicateTimestampDropped;
                continue;
            }
            if (o.t < prev) return reject("non_monotonic_timestamps");
        }
        obs.push_back(o);
    }

    const std::optional<double> start = in.estimatedOnset ? in.estimatedOnset : in.firstMotion;
    if (!start) return reject("no_onset");
    const double t0 = *start, t1 = *start + opt.windowSeconds;
    r.fitStart = t0;
    r.fitEnd = t1;

    std::vector<Observation> w;
    std::vector<double> times;  // all analysed frames in the window, for gap checks
    for (const auto& o : obs) {
        if (o.t < t0 - 1e-9 || o.t > t1 + 1e-9) continue;
        if (o.analyzed) times.push_back(o.t);
        if (o.analyzed && o.hasBall && std::isfinite(o.p.x) && std::isfinite(o.p.y)) w.push_back(o);
    }
    r.validSamples = static_cast<int>(w.size());
    if (r.validSamples < opt.minSamples) return reject("too_few_samples");

    if (times.size() >= 3) {
        std::vector<double> dts;
        for (std::size_t i = 1; i < times.size(); ++i) dts.push_back(times[i] - times[i - 1]);
        const double med = median(dts);
        const auto [mn, mx] = std::minmax_element(dts.begin(), dts.end());
        if (med > 0) {
            if (*mx > opt.gapFactor * med) r.flags |= kFlagGapInWindow;
            if ((*mx - *mn) > 0.25 * med) r.flags |= kFlagIrregularTiming;
        }
    }
    // A gap between the last ball sample and the window end also matters (ball lost early).
    if (!w.empty() && w.back().t < t1 - 0.5 * opt.windowSeconds) r.flags |= kFlagGapInWindow;

    const auto v = leastSquaresVelocity(w);
    if (!v) return reject("degenerate_time_span");
    const double speedPx = std::hypot(v->x, v->y);
    if (!(speedPx > 1e-9)) return reject("no_motion");
    r.intervalSpeedPxPerS = speedPx;

    if (cal.targetDirection && std::hypot(cal.targetDirection->x, cal.targetDirection->y) > 1e-12) {
        r.directionDeg = signedAngleDegrees(*cal.targetDirection, *v);
    } else {
        r.flags |= kFlagNoTarget;
    }

    r.scaleSource = cal.source;
    if (cal.source == ScaleSource::Measured && cal.scaleValid()) {
        r.pxPerMeter = cal.pxPerMeter;
    } else if (cal.source == ScaleSource::BallDiameterEstimate) {
        std::vector<double> d;
        for (const auto& o : w) if (o.diameterPx > 0 && std::isfinite(o.diameterPx)) d.push_back(o.diameterPx);
        const double md = median(d);
        if (md > 0 && opt.ballDiameterMeters > 0) {
            r.pxPerMeter = md / opt.ballDiameterMeters;
            r.flags |= kFlagScaleEstimated;
            const auto [mn, mx] = std::minmax_element(d.begin(), d.end());
            if ((*mx - *mn) > 0.15 * md) r.flags |= kFlagDiameterUnstable;
        }
    }

    if (r.pxPerMeter) {
        r.intervalSpeedMps = speedPx / *r.pxPerMeter;
        r.status = ResultStatus::Ok;
    } else {
        r.status = ResultStatus::DiagnosticOnly;
        r.diagnosticReason = (cal.source == ScaleSource::None) ? "no_valid_physical_scale" : "invalid_scale";
        r.scaleSource = ScaleSource::None;
    }
    return r;
}

}  // namespace puttreplay
