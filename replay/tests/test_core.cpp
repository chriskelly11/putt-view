// Core math tests on synthetic coordinates (no files, no pixels).
#include <cmath>
#include <cstdint>
#include <vector>

#include "check.hpp"
#include "puttreplay/core.hpp"

using namespace puttreplay;

namespace {
constexpr double kPi = 3.14159265358979323846;

// Ball at rest at `start` until onset, then moving at `speedPxS` along `angleDeg` (y down).
AttemptInput track(double onset, Vec2 start, double speedPxS, double angleDeg, double fps,
                   const std::vector<double>& jitter = {}) {
    AttemptInput a;
    a.attemptId = "1";
    a.clipId = "A1";
    a.estimatedOnset = onset;
    const double ang = angleDeg * kPi / 180.0;
    const double dt = 1.0 / fps;
    int idx = 0;
    for (int k = -20; k <= 40; ++k) {
        double t = onset + k * dt;
        if (!jitter.empty() && k != 0) t += jitter[static_cast<std::size_t>(idx) % jitter.size()];
        const double tau = t > onset ? t - onset : 0;
        Observation o;
        o.t = t;
        o.sourceIndex = idx++;
        o.hasBall = true;
        o.p = Vec2{start.x + std::cos(ang) * speedPxS * tau, start.y + std::sin(ang) * speedPxS * tau};
        o.diameterPx = 42.67;
        a.observations.push_back(o);
    }
    return a;
}

Calibration measured(double ppm, Vec2 target = {1, 0}) {
    Calibration c;
    c.source = ScaleSource::Measured;
    c.pxPerMeter = ppm;
    c.targetDirection = target;
    return c;
}
}  // namespace

int main() {
    // 1. Calibrated straight roll: 0.4 m over 0.2 s -> 2 m/s and 0 degrees.
    {
        auto a = track(5.0, {100, 300}, 2000, 0, 60);  // 1000 px/m -> 2000 px/s = 2 m/s
        auto r = computeInterval(a, measured(1000));
        CHECK(r.status == ResultStatus::Ok);
        CHECK(r.intervalSpeedMps.has_value());
        CHECK_NEAR(r.intervalSpeedMps.value_or(-1), 2.0, 1e-9);
        CHECK_NEAR(r.directionDeg.value_or(99), 0.0, 1e-9);
        CHECK_NEAR(*r.fitEnd - *r.fitStart, 0.2, 1e-12);
        CHECK(r.validSamples == 13);  // 0, 1/60 .. 12/60 = 0.2 s
        // Displacement over the window is 0.4 m.
        const auto& w0 = a.observations[20];
        const auto& w1 = a.observations[32];
        CHECK_NEAR((w1.p.x - w0.p.x) / 1000.0, 0.4, 1e-9);
        CHECK(r.flags == kFlagNone);
    }
    // 2. Mirrored starts across the target axis: equal speed, opposite signed direction.
    {
        auto up = computeInterval(track(1.0, {200, 280}, 1500, 7, 60), measured(1000));
        auto dn = computeInterval(track(1.0, {200, 320}, 1500, -7, 60), measured(1000));
        CHECK_NEAR(up.directionDeg.value_or(0), 7.0, 1e-9);
        CHECK_NEAR(dn.directionDeg.value_or(0), -7.0, 1e-9);
        CHECK_NEAR(up.intervalSpeedMps.value_or(0), dn.intervalSpeedMps.value_or(-1), 1e-12);
        CHECK_NEAR(up.intervalSpeedMps.value_or(0), 1.5, 1e-9);
        // Target pointing the other way (putting right-to-left in the image) flips the axis too.
        auto left = computeInterval(track(1.0, {800, 300}, 1500, 180 - 7, 60), measured(1000, {-1, 0}));
        CHECK_NEAR(left.directionDeg.value_or(0), -7.0, 1e-9);
        CHECK_NEAR(signedAngleDegrees({1, 0}, {0, 1}), 90.0, 1e-12);  // y down: clockwise positive
    }
    // 3. Irregular timestamps: linear motion sampled at jittered times still fits exactly.
    {
        std::vector<double> jit = {0.003, -0.002, 0.0015, -0.0031, 0.0007, 0.0024, -0.0012};
        auto r = computeInterval(track(2.0, {100, 300}, 2000, 0, 120, jit), measured(1000));
        CHECK(r.status == ResultStatus::Ok);
        CHECK_NEAR(r.intervalSpeedMps.value_or(0), 2.0, 1e-9);
        CHECK((r.flags & kFlagIrregularTiming) != 0);
    }
    // 4. Invalid or missing scale -> diagnostics only, never m/s.
    {
        auto a = track(5.0, {100, 300}, 2000, 0, 60);
        for (double bad : {0.0, -5.0, std::nan("")}) {
            auto r = computeInterval(a, measured(bad));
            CHECK(r.status == ResultStatus::DiagnosticOnly);
            CHECK(r.diagnosticReason == "invalid_scale");
            CHECK(!r.intervalSpeedMps.has_value());
            CHECK_NEAR(r.intervalSpeedPxPerS.value_or(0), 2000.0, 1e-6);
        }
        Calibration none;
        none.targetDirection = Vec2{1, 0};
        auto r = computeInterval(a, none);
        CHECK(r.status == ResultStatus::DiagnosticOnly);
        CHECK(r.diagnosticReason == "no_valid_physical_scale");
        CHECK(!r.intervalSpeedMps.has_value());
    }
    // 5. Duplicates: exact repeated timestamps are dropped and flagged; result unchanged.
    {
        auto a = track(5.0, {100, 300}, 2000, 0, 60);
        a.observations.insert(a.observations.begin() + 25, a.observations[24]);
        auto r = computeInterval(a, measured(1000));
        CHECK(r.status == ResultStatus::Ok);
        CHECK(r.droppedDuplicates == 1);
        CHECK((r.flags & kFlagDuplicateTimestampDropped) != 0);
        CHECK_NEAR(r.intervalSpeedMps.value_or(0), 2.0, 1e-9);
        CHECK(r.validSamples == 13);
    }
    // 6. Non-monotonic timestamps are rejected, not reordered.
    {
        auto a = track(5.0, {100, 300}, 2000, 0, 60);
        std::swap(a.observations[24], a.observations[25]);
        auto r = computeInterval(a, measured(1000));
        CHECK(r.status == ResultStatus::Rejected);
        CHECK(r.rejectionReason == "non_monotonic_timestamps");
    }
    // 7. Too few samples (ball lost) and no onset.
    {
        auto a = track(5.0, {100, 300}, 2000, 0, 60);
        for (std::size_t i = 22; i < a.observations.size(); ++i) a.observations[i].hasBall = false;
        auto r = computeInterval(a, measured(1000));
        CHECK(r.status == ResultStatus::Rejected);
        CHECK(r.rejectionReason == "too_few_samples");
        CHECK(r.validSamples == 2);
        auto b = track(5.0, {100, 300}, 2000, 0, 60);
        b.estimatedOnset.reset();
        auto rb = computeInterval(b, measured(1000));
        CHECK(rb.rejectionReason == "no_onset");
        b.firstMotion = 5.0;  // falls back to first motion
        CHECK(computeInterval(b, measured(1000)).status == ResultStatus::Ok);
    }
    // 8. Stride frames (analyzed = false) are not misses; gaps are flagged.
    {
        auto a = track(5.0, {100, 300}, 2000, 0, 60);
        for (std::size_t i = 21; i < a.observations.size(); i += 2) a.observations[i].analyzed = false;
        auto r = computeInterval(a, measured(1000));
        CHECK(r.status == ResultStatus::Ok);
        CHECK(r.validSamples == 7);
        CHECK((r.flags & kFlagGapInWindow) == 0);
        auto g = track(5.0, {100, 300}, 2000, 0, 60);
        g.observations.erase(g.observations.begin() + 25, g.observations.begin() + 29);
        auto rg = computeInterval(g, measured(1000));
        CHECK((rg.flags & kFlagGapInWindow) != 0);
        CHECK_NEAR(rg.intervalSpeedMps.value_or(0), 2.0, 1e-9);
    }
    // 9. No target: speed, no direction. Ball-diameter estimate is labelled.
    {
        Calibration c = measured(1000);
        c.targetDirection.reset();
        auto r = computeInterval(track(5.0, {100, 300}, 2000, 3, 60), c);
        CHECK(!r.directionDeg.has_value());
        CHECK((r.flags & kFlagNoTarget) != 0);
        Calibration est;
        est.source = ScaleSource::BallDiameterEstimate;
        est.targetDirection = Vec2{1, 0};
        auto re = computeInterval(track(5.0, {100, 300}, 2000, 0, 60), est);
        CHECK(re.status == ResultStatus::Ok);
        CHECK(re.scaleSource == ScaleSource::BallDiameterEstimate);
        CHECK((re.flags & kFlagScaleEstimated) != 0);
        CHECK_NEAR(re.pxPerMeter.value_or(0), 1000.0, 1e-6);  // 42.67 px / 0.04267 m
        CHECK_NEAR(re.intervalSpeedMps.value_or(0), 2.0, 1e-9);
    }
    // 10. FrameView honours row stride and does not read out of bounds.
    {
        std::vector<std::uint8_t> buf(4 * 8, 0);  // width 3, stride 8
        buf[1 * 8 + 2] = 200;
        FrameView v;
        v.data = buf.data();
        v.width = 3;
        v.height = 4;
        v.strideBytes = 8;
        CHECK(v.valid());
        CHECK(v.lumaAt(2, 1) == 200);
        CHECK(v.lumaAt(3, 1) == 0);
        CHECK(v.lumaAt(-1, 0) == 0);
        v.strideBytes = 2;
        CHECK(!v.valid());
    }
    return check::finish("test_core");
}
