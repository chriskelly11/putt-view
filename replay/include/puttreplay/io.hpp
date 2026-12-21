// puttreplay I/O: reads an extracted Putt Counter export (schema 1, same files as
// tools/Verify-PuttSession.ps1 checks) and writes machine-readable results. File access lives
// here, never in core.
#pragma once

#include <map>
#include <optional>
#include <string>
#include <utility>
#include <vector>

#include "puttreplay/core.hpp"

namespace puttreplay {

// ---- Minimal JSON (enough for manifest.json and calibration.json) -------------------------
struct Json {
    enum class Type { Null, Bool, Number, String, Array, Object };
    Type type = Type::Null;
    bool b = false;
    double num = 0;
    std::string str;
    std::vector<Json> arr;
    std::vector<std::pair<std::string, Json>> obj;

    const Json* get(const std::string& key) const;  ///< object member or nullptr
    const Json* path(std::initializer_list<const char*> keys) const;
    std::optional<double> number() const;
    std::optional<std::string> string() const;
};
/// Throws std::runtime_error with a position on malformed input.
Json parseJson(const std::string& text);

// ---- CSV (the app writes plain comma-separated fields; commas in text become ';') ---------
struct CsvTable {
    std::vector<std::string> header;
    std::vector<std::map<std::string, std::string>> rows;
};
CsvTable parseCsv(const std::string& text);

std::optional<std::string> readFile(const std::string& path);
bool writeFile(const std::string& path, const std::string& text);

// ---- Session ---------------------------------------------------------------------------
struct SessionCheck {
    std::vector<std::string> errors;    ///< schema problems (exit nonzero)
    std::vector<std::string> warnings;  ///< data-quality notes
    int framesRead = 0;
    int clips = 0;
};

struct Session {
    std::string sessionID;
    Calibration calibration;              ///< target axis + setup validity from the manifest
    std::vector<AttemptInput> attempts;   ///< events.csv order
    std::map<std::string, std::string> presetRejections;  ///< attemptId -> reason (duplicates, units)
    SessionCheck check;
};

/// Reads manifest.json, events.csv and frames.csv from an extracted export folder.
Session readSession(const std::string& dir);

/// calibration.json: {"px_per_m": <number>, "source": "<text>"}. Returns false + reason if invalid.
bool applyCalibrationFile(const std::string& path, Calibration& cal, std::string& error);

std::vector<AttemptResult> replaySession(const Session& s, const FitOptions& opt);

// ---- Output ------------------------------------------------------------------------------
extern const char* const kReplayNotice;
std::string resultsCsv(const std::vector<AttemptResult>& results);
std::string resultsJson(const Session& s, const std::vector<AttemptResult>& results, const FitOptions& opt);

// ---- Baseline comparison by attempt ID ---------------------------------------------------
struct Tolerances {
    double speedMps = 1e-3;
    double directionDeg = 0.05;
};
struct CompareRow {
    std::string attemptId;
    std::string change;  ///< unchanged, regression, lost_coverage, missing_attempt, new_attempt, gained_coverage
    std::string detail;
};
struct CompareReport {
    std::vector<CompareRow> rows;
    int regressions = 0;
    int lostCoverage = 0;
    int gained = 0;
    bool failed() const { return regressions > 0 || lostCoverage > 0; }
    std::string csv() const;
};
/// Baseline = a previous results.csv (or a fixture's expected_results.csv).
CompareReport compareWithBaseline(const CsvTable& baseline, const std::vector<AttemptResult>& current, const Tolerances& tol = {});

}  // namespace puttreplay
