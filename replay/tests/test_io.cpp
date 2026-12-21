// Reader / writer / baseline tests over the synthetic exported-schema fixtures.
#include <cstdio>
#include <filesystem>
#include <map>
#include <string>

#include "check.hpp"
#include "puttreplay/io.hpp"

using namespace puttreplay;
namespace fs = std::filesystem;

#ifndef PUTTREPLAY_FIXTURES
#error "PUTTREPLAY_FIXTURES must point at replay/tests/fixtures"
#endif

namespace {
const AttemptResult* find(const std::vector<AttemptResult>& rs, const std::string& id) {
    for (const auto& r : rs) if (r.attemptId == id) return &r;
    return nullptr;
}

std::string tempDir(const char* name) {
    fs::path p = fs::temp_directory_path() / (std::string("puttreplay-") + name);
    fs::remove_all(p);
    fs::create_directories(p);
    return p.string();
}

void copySession(const std::string& from, const std::string& to) {
    for (const char* f : {"manifest.json", "events.csv", "frames.csv", "references.csv", "README.txt"}) {
        fs::copy_file(fs::path(from) / f, fs::path(to) / f, fs::copy_options::overwrite_existing);
    }
}
}  // namespace

int main() {
    const std::string fx = PUTTREPLAY_FIXTURES;
    const std::string basic = fx + "/session_basic";

    // JSON parser basics and failure.
    {
        Json j = parseJson(R"({"a": {"b": [1, 2.5, -3e2]}, "s": "x\"y\u00e9", "t": true, "n": null})");
        CHECK(j.path({"a", "b"}) && j.path({"a", "b"})->arr.size() == 3);
        CHECK_NEAR(j.path({"a", "b"})->arr[2].num, -300.0, 1e-12);
        CHECK(j.get("s") && j.get("s")->str == "x\"y\xC3\xA9");
        CHECK(j.get("t") && j.get("t")->b);
        bool threw = false;
        try { parseJson("{\"a\": }"); } catch (const std::exception&) { threw = true; }
        CHECK(threw);
    }

    // Calibrated fixture: values match the independently computed expected file.
    {
        Session s = readSession(basic);
        CHECK(s.check.errors.empty());
        for (const auto& e : s.check.errors) std::printf("  unexpected error: %s\n", e.c_str());
        CHECK(s.attempts.size() == 7);
        CHECK(s.calibration.targetDirection.has_value());
        std::string err;
        CHECK(applyCalibrationFile(basic + "/calibration.json", s.calibration, err));
        CHECK_NEAR(s.calibration.pxPerMeter, 1000.0, 1e-12);
        auto rs = replaySession(s, FitOptions{});
        const auto* r1 = find(rs, "1");
        CHECK(r1 && r1->status == ResultStatus::Ok);
        if (r1) {
            CHECK_NEAR(r1->intervalSpeedMps.value_or(0), 2.0, 1e-4);  // CSV rounding to 0.01 px
            CHECK_NEAR(r1->directionDeg.value_or(9), 0.0, 1e-6);
            CHECK(r1->validSamples == 13);
        }
        const auto* r2 = find(rs, "2");
        const auto* r3 = find(rs, "3");
        CHECK(r2 && r3);
        if (r2 && r3) {
            CHECK_NEAR(r2->directionDeg.value_or(0), 5.0, 1e-4);
            CHECK_NEAR(r3->directionDeg.value_or(0), -5.0, 1e-4);
            CHECK_NEAR(r2->intervalSpeedMps.value_or(0), r3->intervalSpeedMps.value_or(-1), 1e-9);
        }
        const auto* r4 = find(rs, "4");
        CHECK(r4 && r4->status == ResultStatus::Ok && (r4->flags & kFlagIrregularTiming));
        const auto* r5 = find(rs, "5");
        CHECK(r5 && r5->droppedDuplicates == 1);
        const auto* r6 = find(rs, "6");
        CHECK(r6 && r6->rejectionReason == "too_few_samples");
        const auto* r7 = find(rs, "7");
        CHECK(r7 && r7->rejectionReason == "no_clip_frames");

        auto expected = readFile(basic + "/expected_results.csv");
        CHECK(expected.has_value());
        if (expected) {
            CompareReport rep = compareWithBaseline(parseCsv(*expected), rs);
            CHECK(!rep.failed());
            for (const auto& row : rep.rows) if (row.change != "unchanged") std::printf("  %s %s %s\n", row.attemptId.c_str(), row.change.c_str(), row.detail.c_str());
        }

        // Output is machine-readable and round-trips through the CSV reader.
        CsvTable out = parseCsv(resultsCsv(rs));
        CHECK(out.rows.size() == 7);
        CHECK(out.rows[0]["interval_speed_mps"] == "2.000004");
        Json j = parseJson(resultsJson(s, rs, FitOptions{}));
        CHECK(j.get("attempts") && j.get("attempts")->arr.size() == 7);
        CHECK(j.get("notice") && j.get("notice")->str.find("not Mevo+") != std::string::npos);

        // Regressions and lost coverage are detected by ID.
        CsvTable base = parseCsv(*expected);
        base.rows[0]["interval_speed_mps"] = "2.100000";   // regression on 1
        base.rows[1]["direction_deg"] = "6.000000";        // regression on 2
        std::map<std::string, std::string> ghost = base.rows[0];
        ghost["attempt_id"] = "99";                         // missing now
        base.rows.push_back(ghost);
        CompareReport bad = compareWithBaseline(base, rs);
        CHECK(bad.regressions == 2);
        CHECK(bad.lostCoverage == 1);
        CHECK(bad.failed());
    }

    // Invalid calibration file -> refused; without scale, diagnostics only.
    {
        const std::string d = tempDir("badcal");
        CHECK(writeFile(d + "/zero.json", "{\"px_per_m\": 0}"));
        CHECK(writeFile(d + "/text.json", "{\"px_per_m\": \"a lot\"}"));
        CHECK(writeFile(d + "/broken.json", "{px_per_m: 1000"));
        for (const char* f : {"/zero.json", "/text.json", "/broken.json", "/absent.json"}) {
            Calibration c;
            std::string err;
            CHECK(!applyCalibrationFile(d + f, c, err));
            CHECK(c.source == ScaleSource::None);
            CHECK(!err.empty());
        }
        Session s = readSession(fx + "/session_noscale");
        CHECK(s.check.errors.empty());
        CHECK(!s.calibration.setupCalibrationCurrent);
        auto rs = replaySession(s, FitOptions{});
        CHECK(rs.size() == 1 && rs[0].status == ResultStatus::DiagnosticOnly);
        CHECK(rs.size() == 1 && !rs[0].intervalSpeedMps && rs[0].intervalSpeedPxPerS);
        CHECK(rs.size() == 1 && (rs[0].flags & kFlagSetupCalibrationNotCurrent));
        fs::remove_all(d);
    }

    // Duplicate attempt IDs and unit mismatches are schema errors; affected attempts are rejected.
    {
        const std::string d = tempDir("dups");
        copySession(basic, d);
        auto ev = *readFile(d + "/events.csv");
        auto line2 = ev.substr(ev.find('\n') + 1);
        line2 = line2.substr(0, line2.find('\n') + 1);  // attempt 1 row
        CHECK(writeFile(d + "/events.csv", ev + line2));
        auto fr = *readFile(d + "/frames.csv");
        const std::string needle = "A2,2,5,";        // one frame of clip A2: break pts_s vs value/timescale
        auto pos = fr.find(needle);
        CHECK(pos != std::string::npos);
        if (pos != std::string::npos) {
            auto c1 = fr.find(',', pos + needle.size());  // end of pts_s
            fr.replace(pos + needle.size(), c1 - (pos + needle.size()), "99.000000");
            CHECK(writeFile(d + "/frames.csv", fr));
        }
        Session s = readSession(d);
        bool dupErr = false, unitErr = false;
        for (const auto& e : s.check.errors) {
            dupErr = dupErr || e.find("duplicate attempt_id 1") != std::string::npos;
            unitErr = unitErr || e.find("A2: pts_s differs") != std::string::npos;
        }
        CHECK(dupErr);
        CHECK(unitErr);
        auto rs = replaySession(s, FitOptions{});
        const auto* r1 = find(rs, "1");
        const auto* r2 = find(rs, "2");
        CHECK(r1 && r1->rejectionReason == "duplicate_attempt_id");
        CHECK(r2 && r2->rejectionReason == "timestamp_unit_mismatch");
        fs::remove_all(d);
    }

    // Missing files are reported, not crashed on.
    {
        const std::string d = tempDir("empty");
        Session s = readSession(d);
        CHECK(s.check.errors.size() >= 3);
        CHECK(s.attempts.empty());
        fs::remove_all(d);
    }

    return check::finish("test_io");
}
