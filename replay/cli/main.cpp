// putt-replay: Windows (and any desktop) CLI over an extracted Putt Counter export.
//
//   putt-replay <export-folder> [--out DIR] [--calibration calibration.json | --scale ball-diameter]
//               [--window SECONDS] [--min-samples N] [--baseline results.csv] [--fail-on-regression]
//
// Exit codes: 0 ok; 1 usage or I/O error; 2 session check errors (schema, IDs, units);
//             3 baseline regressions or lost coverage (with --fail-on-regression).
#include <cstdio>
#include <cstdlib>
#include <filesystem>
#include <iostream>
#include <string>

#include "puttreplay/io.hpp"

using namespace puttreplay;
namespace fs = std::filesystem;

static int usage() {
    std::cerr << "usage: putt-replay <export-folder> [--out DIR] [--calibration FILE | --scale ball-diameter]\n"
                 "                   [--window S] [--min-samples N] [--baseline results.csv] [--fail-on-regression]\n";
    return 1;
}

int main(int argc, char** argv) {
    if (argc < 2) return usage();
    std::string dir, outDir = "replay-out", calibrationPath, baselinePath;
    bool ballScale = false, failOnRegression = false;
    FitOptions opt;
    for (int i = 1; i < argc; ++i) {
        std::string a = argv[i];
        auto next = [&](const char* name) -> std::string {
            if (i + 1 >= argc) { std::cerr << name << " needs a value\n"; std::exit(1); }
            return argv[++i];
        };
        if (a == "--out") outDir = next("--out");
        else if (a == "--calibration") calibrationPath = next("--calibration");
        else if (a == "--scale") {
            std::string v = next("--scale");
            if (v != "ball-diameter") { std::cerr << "--scale accepts only ball-diameter\n"; return 1; }
            ballScale = true;
        } else if (a == "--window") opt.windowSeconds = std::atof(next("--window").c_str());
        else if (a == "--min-samples") opt.minSamples = std::atoi(next("--min-samples").c_str());
        else if (a == "--baseline") baselinePath = next("--baseline");
        else if (a == "--fail-on-regression") failOnRegression = true;
        else if (a == "-h" || a == "--help") return usage();
        else if (!a.empty() && a[0] == '-') { std::cerr << "unknown option " << a << "\n"; return usage(); }
        else dir = a;
    }
    if (dir.empty()) return usage();
    if (!(opt.windowSeconds > 0) || opt.minSamples < 2) { std::cerr << "window must be > 0 and min-samples >= 2\n"; return 1; }
    if (!calibrationPath.empty() && ballScale) { std::cerr << "use either --calibration or --scale, not both\n"; return 1; }

    std::error_code ec;
    if (!fs::is_directory(dir, ec)) {
        std::cerr << dir << " is not a folder. Extract the ZIP first (Expand-Archive).\n";
        return 1;
    }

    Session s = readSession(dir);
    if (!calibrationPath.empty()) {
        std::string err;
        if (!applyCalibrationFile(calibrationPath, s.calibration, err)) {
            s.check.warnings.push_back("calibration ignored (" + err + "): diagnostics only");
            s.calibration.source = ScaleSource::None;
        }
    } else if (ballScale) {
        s.calibration.source = ScaleSource::BallDiameterEstimate;
        s.check.warnings.push_back("scale estimated from ball diameter in pixels (labelled per attempt)");
    }

    auto results = replaySession(s, opt);

    fs::create_directories(outDir, ec);
    if (ec) { std::cerr << "cannot create " << outDir << ": " << ec.message() << "\n"; return 1; }
    const std::string csvPath = (fs::path(outDir) / "results.csv").string();
    const std::string jsonPath = (fs::path(outDir) / "results.json").string();
    if (!writeFile(csvPath, resultsCsv(results)) || !writeFile(jsonPath, resultsJson(s, results, opt))) {
        std::cerr << "cannot write results in " << outDir << "\n";
        return 1;
    }

    std::cout << "puttreplay: " << (s.sessionID.empty() ? dir : s.sessionID) << "\n"
              << "NOTE: " << kReplayNotice << "\n"
              << "Scale: " << toString(s.calibration.source) << "   frames read: " << s.check.framesRead
              << "   clips: " << s.check.clips << "\n\n";
    std::printf("%-8s %-6s %-16s %-24s %10s %10s %8s  %s\n", "attempt", "clip", "status", "reason", "speed_m/s", "dir_deg", "samples", "flags");
    int ok = 0, diag = 0, rej = 0;
    for (const auto& r : results) {
        char sp[32] = "", dirs[32] = "";
        if (r.intervalSpeedMps) std::snprintf(sp, sizeof sp, "%.4f", *r.intervalSpeedMps);
        else if (r.intervalSpeedPxPerS) std::snprintf(sp, sizeof sp, "(%.0fpx/s)", *r.intervalSpeedPxPerS);
        if (r.directionDeg) std::snprintf(dirs, sizeof dirs, "%+.2f", *r.directionDeg);
        std::printf("%-8s %-6s %-16s %-24s %10s %10s %8d  %s\n", r.attemptId.c_str(), r.clipId.c_str(), toString(r.status),
                    (r.rejectionReason + r.diagnosticReason).c_str(), sp, dirs, r.validSamples, flagsToString(r.flags).c_str());
        ok += r.status == ResultStatus::Ok;
        diag += r.status == ResultStatus::DiagnosticOnly;
        rej += r.status == ResultStatus::Rejected;
    }
    std::cout << "\nok " << ok << "  diagnostic-only " << diag << "  rejected " << rej << "\n";
    for (const auto& w : s.check.warnings) std::cout << "WARN  " << w << "\n";
    for (const auto& e : s.check.errors) std::cout << "ERROR " << e << "\n";
    std::cout << "Wrote " << csvPath << " and " << jsonPath << "\n";

    int code = s.check.errors.empty() ? 0 : 2;
    if (!baselinePath.empty()) {
        auto text = readFile(baselinePath);
        if (!text) { std::cerr << "cannot read baseline " << baselinePath << "\n"; return 1; }
        CompareReport rep = compareWithBaseline(parseCsv(*text), results);
        const std::string cmpPath = (fs::path(outDir) / "compare.csv").string();
        writeFile(cmpPath, rep.csv());
        std::cout << "Baseline " << baselinePath << ": regressions " << rep.regressions << ", lost coverage " << rep.lostCoverage
                  << ", gained " << rep.gained << " (" << cmpPath << ")\n";
        for (const auto& row : rep.rows) {
            if (row.change != "unchanged") std::cout << "  " << row.attemptId << " " << row.change << " " << row.detail << "\n";
        }
        if (failOnRegression && rep.failed() && code == 0) code = 3;
    }
    std::cout << (code == 0 ? "RESULT: PASS" : "RESULT: FAIL (exit " + std::to_string(code) + ")") << "\n";
    return code;
}
