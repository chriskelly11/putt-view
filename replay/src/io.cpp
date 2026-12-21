#include "puttreplay/io.hpp"

#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <fstream>
#include <set>
#include <sstream>
#include <stdexcept>

namespace puttreplay {

// ================================ JSON ======================================================

const Json* Json::get(const std::string& key) const {
    if (type != Type::Object) return nullptr;
    for (const auto& kv : obj) if (kv.first == key) return &kv.second;
    return nullptr;
}

const Json* Json::path(std::initializer_list<const char*> keys) const {
    const Json* cur = this;
    for (const char* k : keys) {
        cur = cur ? cur->get(k) : nullptr;
        if (!cur) return nullptr;
    }
    return cur;
}

std::optional<double> Json::number() const {
    if (type == Type::Number) return num;
    return std::nullopt;
}

std::optional<std::string> Json::string() const {
    if (type == Type::String) return str;
    return std::nullopt;
}

namespace {

struct JsonParser {
    const std::string& s;
    std::size_t i = 0;

    [[noreturn]] void fail(const char* what) const {
        throw std::runtime_error(std::string("JSON: ") + what + " at offset " + std::to_string(i));
    }
    void ws() { while (i < s.size() && (s[i] == ' ' || s[i] == '\n' || s[i] == '\r' || s[i] == '\t')) ++i; }
    bool lit(const char* w) {
        std::size_t n = std::char_traits<char>::length(w);
        if (s.compare(i, n, w) == 0) { i += n; return true; }
        return false;
    }
    static void appendUtf8(std::string& out, unsigned cp) {
        if (cp < 0x80) out += static_cast<char>(cp);
        else if (cp < 0x800) { out += static_cast<char>(0xC0 | (cp >> 6)); out += static_cast<char>(0x80 | (cp & 0x3F)); }
        else if (cp < 0x10000) {
            out += static_cast<char>(0xE0 | (cp >> 12)); out += static_cast<char>(0x80 | ((cp >> 6) & 0x3F));
            out += static_cast<char>(0x80 | (cp & 0x3F));
        } else {
            out += static_cast<char>(0xF0 | (cp >> 18)); out += static_cast<char>(0x80 | ((cp >> 12) & 0x3F));
            out += static_cast<char>(0x80 | ((cp >> 6) & 0x3F)); out += static_cast<char>(0x80 | (cp & 0x3F));
        }
    }
    unsigned hex4() {
        if (i + 4 > s.size()) fail("short \\u escape");
        unsigned v = 0;
        for (int k = 0; k < 4; ++k) {
            char c = s[i++];
            v <<= 4;
            if (c >= '0' && c <= '9') v |= static_cast<unsigned>(c - '0');
            else if (c >= 'a' && c <= 'f') v |= static_cast<unsigned>(c - 'a' + 10);
            else if (c >= 'A' && c <= 'F') v |= static_cast<unsigned>(c - 'A' + 10);
            else fail("bad \\u escape");
        }
        return v;
    }
    std::string str() {
        if (s[i] != '"') fail("expected string");
        ++i;
        std::string out;
        while (true) {
            if (i >= s.size()) fail("unterminated string");
            char c = s[i++];
            if (c == '"') break;
            if (c != '\\') { out += c; continue; }
            if (i >= s.size()) fail("bad escape");
            char e = s[i++];
            switch (e) {
                case '"': out += '"'; break;
                case '\\': out += '\\'; break;
                case '/': out += '/'; break;
                case 'b': out += '\b'; break;
                case 'f': out += '\f'; break;
                case 'n': out += '\n'; break;
                case 'r': out += '\r'; break;
                case 't': out += '\t'; break;
                case 'u': {
                    unsigned cp = hex4();
                    if (cp >= 0xD800 && cp <= 0xDBFF && lit("\\u")) {
                        unsigned lo = hex4();
                        cp = 0x10000 + ((cp - 0xD800) << 10) + (lo - 0xDC00);
                    }
                    appendUtf8(out, cp);
                    break;
                }
                default: fail("bad escape");
            }
        }
        return out;
    }
    Json value(int depth) {
        if (depth > 64) fail("nesting too deep");
        ws();
        if (i >= s.size()) fail("unexpected end");
        Json j;
        char c = s[i];
        if (c == '{') {
            j.type = Json::Type::Object;
            ++i; ws();
            if (i < s.size() && s[i] == '}') { ++i; return j; }
            while (true) {
                ws();
                std::string k = str();
                ws();
                if (i >= s.size() || s[i] != ':') fail("expected ':'");
                ++i;
                j.obj.emplace_back(std::move(k), value(depth + 1));
                ws();
                if (i < s.size() && s[i] == ',') { ++i; continue; }
                if (i < s.size() && s[i] == '}') { ++i; break; }
                fail("expected ',' or '}'");
            }
        } else if (c == '[') {
            j.type = Json::Type::Array;
            ++i; ws();
            if (i < s.size() && s[i] == ']') { ++i; return j; }
            while (true) {
                j.arr.push_back(value(depth + 1));
                ws();
                if (i < s.size() && s[i] == ',') { ++i; continue; }
                if (i < s.size() && s[i] == ']') { ++i; break; }
                fail("expected ',' or ']'");
            }
        } else if (c == '"') {
            j.type = Json::Type::String;
            j.str = str();
        } else if (lit("true")) { j.type = Json::Type::Bool; j.b = true; }
        else if (lit("false")) { j.type = Json::Type::Bool; j.b = false; }
        else if (lit("null")) { j.type = Json::Type::Null; }
        else {
            const char* begin = s.c_str() + i;
            char* end = nullptr;
            double v = std::strtod(begin, &end);
            if (end == begin) fail("unexpected character");
            i += static_cast<std::size_t>(end - begin);
            j.type = Json::Type::Number;
            j.num = v;
        }
        return j;
    }
};

std::optional<double> parseNum(const std::string& s) {
    if (s.empty()) return std::nullopt;
    char* end = nullptr;
    double v = std::strtod(s.c_str(), &end);
    if (end == s.c_str() || *end != '\0' || !std::isfinite(v)) return std::nullopt;
    return v;
}

std::optional<long long> parseInt(const std::string& s) {
    if (s.empty()) return std::nullopt;
    char* end = nullptr;
    long long v = std::strtoll(s.c_str(), &end, 10);
    if (end == s.c_str() || *end != '\0') return std::nullopt;
    return v;
}

std::string fmt(const std::optional<double>& v, int places = 6) {
    if (!v) return "";
    char buf[64];
    std::snprintf(buf, sizeof buf, "%.*f", places, *v);
    std::string out = buf;
    if (out == "-0.000000") out = "0.000000";
    return out;
}

std::string jsonEscape(const std::string& s) {
    std::string out = "\"";
    for (char c : s) {
        switch (c) {
            case '"': out += "\\\""; break;
            case '\\': out += "\\\\"; break;
            case '\n': out += "\\n"; break;
            case '\r': out += "\\r"; break;
            case '\t': out += "\\t"; break;
            default:
                if (static_cast<unsigned char>(c) < 0x20) {
                    char buf[8];
                    std::snprintf(buf, sizeof buf, "\\u%04x", c);
                    out += buf;
                } else {
                    out += c;
                }
        }
    }
    return out + "\"";
}

std::string jnum(const std::optional<double>& v) { return v ? fmt(v, 9) : "null"; }

std::string field(const std::map<std::string, std::string>& row, const char* key) {
    auto it = row.find(key);
    return it == row.end() ? std::string() : it->second;
}

}  // namespace

Json parseJson(const std::string& text) {
    JsonParser p{text};
    Json j = p.value(0);
    p.ws();
    if (p.i != text.size()) p.fail("trailing characters");
    return j;
}

// ================================ CSV / files ===============================================

CsvTable parseCsv(const std::string& text) {
    CsvTable t;
    std::istringstream in(text);
    std::string line;
    auto split = [](const std::string& l) {
        std::vector<std::string> cols;
        std::string cur;
        for (char c : l) {
            if (c == ',') { cols.push_back(cur); cur.clear(); }
            else if (c != '\r') cur += c;
        }
        cols.push_back(cur);
        return cols;
    };
    bool first = true;
    while (std::getline(in, line)) {
        if (!line.empty() && line.back() == '\r') line.pop_back();
        if (line.empty()) continue;
        if (first) {
            if (line.size() >= 3 && static_cast<unsigned char>(line[0]) == 0xEF) line = line.substr(3);  // UTF-8 BOM
            t.header = split(line);
            first = false;
            continue;
        }
        auto cols = split(line);
        std::map<std::string, std::string> row;
        for (std::size_t k = 0; k < t.header.size(); ++k) row[t.header[k]] = k < cols.size() ? cols[k] : "";
        t.rows.push_back(std::move(row));
    }
    return t;
}

std::optional<std::string> readFile(const std::string& path) {
    std::ifstream f(path, std::ios::binary);
    if (!f) return std::nullopt;
    std::ostringstream ss;
    ss << f.rdbuf();
    return ss.str();
}

bool writeFile(const std::string& path, const std::string& text) {
    std::ofstream f(path, std::ios::binary | std::ios::trunc);
    if (!f) return false;
    f << text;
    return static_cast<bool>(f);
}

// ================================ Session ===================================================

Session readSession(const std::string& dir) {
    Session s;
    auto& chk = s.check;
    const std::string sep = (!dir.empty() && (dir.back() == '/' || dir.back() == '\\')) ? "" : "/";

    auto manifestText = readFile(dir + sep + "manifest.json");
    if (!manifestText) {
        chk.errors.push_back("missing manifest.json");
    } else {
        try {
            Json m = parseJson(*manifestText);
            auto ver = m.path({"schemaVersion"});
            if (!ver || !ver->number() || *ver->number() != 1) chk.errors.push_back("unexpected schemaVersion (expected 1)");
            if (auto u = m.path({"timing", "units"}); u && u->string() && *u->string() != "seconds") {
                chk.errors.push_back("unsupported time units: " + *u->string());
            }
            if (auto id = m.path({"session", "sessionID"}); id && id->string()) s.sessionID = *id->string();
            auto tx = m.path({"session", "geometry", "targetDirectionBuffer", "x"});
            auto ty = m.path({"session", "geometry", "targetDirectionBuffer", "y"});
            if (tx && ty && tx->number() && ty->number()) {
                s.calibration.targetDirection = Vec2{*tx->number(), *ty->number()};
            } else {
                chk.warnings.push_back("no measured target direction in manifest: direction not reported");
            }
            if (auto cv = m.path({"session", "notes", "calibrationValid"}); cv && cv->string()) {
                s.calibration.setupCalibrationCurrent = *cv->string() == "yes";
                if (!s.calibration.setupCalibrationCurrent) chk.warnings.push_back("phone reported setup measurements not current");
            }
        } catch (const std::exception& e) {
            chk.errors.push_back(std::string("manifest.json unreadable: ") + e.what());
        }
    }

    auto eventsText = readFile(dir + sep + "events.csv");
    auto framesText = readFile(dir + sep + "frames.csv");
    if (!eventsText) chk.errors.push_back("missing events.csv");
    if (!framesText) chk.errors.push_back("missing frames.csv");
    if (!eventsText || !framesText) return s;

    CsvTable events = parseCsv(*eventsText);
    CsvTable frames = parseCsv(*framesText);
    for (const char* col : {"clip_id", "attempt_id", "estimated_onset_s", "first_motion_s"}) {
        bool has = false;
        for (const auto& h : events.header) has = has || h == col;
        if (!has) chk.errors.push_back(std::string("events.csv lacks column ") + col);
    }
    for (const char* col : {"clip_id", "pts_s", "pts_value", "timescale", "analyzed", "ball_x_px", "ball_y_px"}) {
        bool has = false;
        for (const auto& h : frames.header) has = has || h == col;
        if (!has) chk.errors.push_back(std::string("frames.csv lacks column ") + col);
    }

    std::map<std::string, std::vector<Observation>> byClip;
    std::set<std::string> unitMismatchClips;
    for (const auto& row : frames.rows) {
        ++chk.framesRead;
        Observation o;
        const std::string clip = field(row, "clip_id");
        auto ptsS = parseNum(field(row, "pts_s"));
        auto val = parseInt(field(row, "pts_value"));
        auto ts = parseInt(field(row, "timescale"));
        if (val && ts && *ts > 0) {
            o.ptsValue = *val;
            o.timescale = static_cast<std::int32_t>(*ts);
            o.t = static_cast<double>(*val) / static_cast<double>(*ts);
            if (ptsS && std::fabs(*ptsS - o.t) > 1e-5) unitMismatchClips.insert(clip);
        } else if (ptsS) {
            o.t = *ptsS;
        } else {
            o.t = NAN;
        }
        if (auto si = parseInt(field(row, "source_index"))) o.sourceIndex = *si;
        o.analyzed = field(row, "analyzed") != "0";
        auto x = parseNum(field(row, "ball_x_px"));
        auto y = parseNum(field(row, "ball_y_px"));
        o.hasBall = x && y;
        if (o.hasBall) o.p = Vec2{*x, *y};
        if (auto d = parseNum(field(row, "ball_diameter_px"))) o.diameterPx = *d;
        byClip[clip].push_back(o);
    }
    for (const auto& c : unitMismatchClips) chk.errors.push_back(c + ": pts_s differs from pts_value/timescale (units)");

    std::set<std::string> seenAttempts, knownClips;
    for (const auto& row : events.rows) {
        const std::string id = field(row, "attempt_id");
        const std::string clip = field(row, "clip_id");
        if (!clip.empty()) knownClips.insert(clip);
        if (id.empty()) {
            if (!clip.empty()) chk.warnings.push_back(clip + ": clip without attempt ID (manual save) not replayed");
            continue;
        }
        if (!seenAttempts.insert(id).second) {
            chk.errors.push_back("duplicate attempt_id " + id + " in events.csv");
            s.presetRejections[id] = "duplicate_attempt_id";
            continue;
        }
        AttemptInput a;
        a.attemptId = id;
        a.clipId = clip;
        a.estimatedOnset = parseNum(field(row, "estimated_onset_s"));
        a.firstMotion = parseNum(field(row, "first_motion_s"));
        if (!clip.empty()) {
            ++chk.clips;
            auto it = byClip.find(clip);
            if (it != byClip.end()) a.observations = it->second;
            if (unitMismatchClips.count(clip)) s.presetRejections[id] = "timestamp_unit_mismatch";
            auto nf = parseInt(field(row, "frames"));
            if (nf && *nf != static_cast<long long>(a.observations.size())) {
                chk.errors.push_back(clip + ": frames.csv has " + std::to_string(a.observations.size()) + " rows, events says " +
                                     std::to_string(*nf));
            }
        }
        s.attempts.push_back(std::move(a));
    }
    for (const auto& kv : byClip) {
        if (!kv.first.empty() && !knownClips.count(kv.first)) chk.errors.push_back("frames.csv has rows for unknown clip " + kv.first);
    }
    return s;
}

bool applyCalibrationFile(const std::string& path, Calibration& cal, std::string& error) {
    auto text = readFile(path);
    if (!text) { error = "cannot read " + path; return false; }
    try {
        Json j = parseJson(*text);
        auto v = j.path({"px_per_m"});
        if (!v || !v->number()) { error = "calibration.json lacks numeric px_per_m"; return false; }
        double ppm = *v->number();
        if (!std::isfinite(ppm) || ppm <= 0) { error = "px_per_m must be a positive number"; return false; }
        cal.source = ScaleSource::Measured;
        cal.pxPerMeter = ppm;
        return true;
    } catch (const std::exception& e) {
        error = e.what();
        return false;
    }
}

std::vector<AttemptResult> replaySession(const Session& s, const FitOptions& opt) {
    std::vector<AttemptResult> out;
    for (const auto& a : s.attempts) {
        auto pre = s.presetRejections.find(a.attemptId);
        if (pre != s.presetRejections.end()) {
            AttemptResult r;
            r.attemptId = a.attemptId;
            r.clipId = a.clipId;
            r.status = ResultStatus::Rejected;
            r.rejectionReason = pre->second;
            out.push_back(r);
        } else {
            out.push_back(computeInterval(a, s.calibration, opt));
        }
    }
    return out;
}

// ================================ Output ====================================================

const char* const kReplayNotice =
    "Coordinate replay of device ball observations: tests the math, not the pixel detector. "
    "interval_speed is a least-squares speed over the fit window after estimated onset; it is not "
    "Mevo+ (or any launch monitor) launch speed. Direction is signed relative to the measured target "
    "axis, positive = clockwise in the camera buffer (x right, y down). Without a valid physical scale "
    "only diagnostics (pixel speed) are reported.";

std::string resultsCsv(const std::vector<AttemptResult>& results) {
    std::string out =
        "attempt_id,clip_id,status,rejection_reason,diagnostic_reason,scale_source,px_per_m,interval_speed_mps,"
        "interval_speed_px_s,direction_deg,fit_start_s,fit_end_s,valid_samples,dropped_duplicates,flags\n";
    for (const auto& r : results) {
        out += r.attemptId + "," + r.clipId + "," + toString(r.status) + "," + r.rejectionReason + "," + r.diagnosticReason + "," +
               toString(r.scaleSource) + "," + fmt(r.pxPerMeter, 4) + "," + fmt(r.intervalSpeedMps) + "," +
               fmt(r.intervalSpeedPxPerS, 3) + "," + fmt(r.directionDeg) + "," + fmt(r.fitStart) + "," + fmt(r.fitEnd) + "," +
               (r.status == ResultStatus::Rejected && r.validSamples == 0 && r.rejectionReason != "too_few_samples"
                    ? std::string()
                    : std::to_string(r.validSamples)) +
               "," + std::to_string(r.droppedDuplicates) + "," + flagsToString(r.flags) + "\n";
    }
    return out;
}

std::string resultsJson(const Session& s, const std::vector<AttemptResult>& results, const FitOptions& opt) {
    std::ostringstream o;
    o << "{\n  \"schema\": \"puttreplay-results-1\",\n";
    o << "  \"notice\": " << jsonEscape(kReplayNotice) << ",\n";
    o << "  \"sessionID\": " << jsonEscape(s.sessionID) << ",\n";
    o << "  \"fit\": {\"windowSeconds\": " << fmt(opt.windowSeconds) << ", \"minSamples\": " << opt.minSamples
      << ", \"gapFactor\": " << fmt(opt.gapFactor, 3) << "},\n";
    o << "  \"calibration\": {\"scaleSource\": " << jsonEscape(toString(s.calibration.source))
      << ", \"pxPerMeter\": " << (s.calibration.source == ScaleSource::Measured ? fmt(s.calibration.pxPerMeter, 4) : "null")
      << ", \"target\": ";
    if (s.calibration.targetDirection) o << "{\"x\": " << fmt(s.calibration.targetDirection->x) << ", \"y\": " << fmt(s.calibration.targetDirection->y) << "}";
    else o << "null";
    o << ", \"setupCalibrationCurrent\": " << (s.calibration.setupCalibrationCurrent ? "true" : "false") << "},\n";
    o << "  \"checks\": {\"errors\": [";
    for (std::size_t i = 0; i < s.check.errors.size(); ++i) o << (i ? ", " : "") << jsonEscape(s.check.errors[i]);
    o << "], \"warnings\": [";
    for (std::size_t i = 0; i < s.check.warnings.size(); ++i) o << (i ? ", " : "") << jsonEscape(s.check.warnings[i]);
    o << "], \"framesRead\": " << s.check.framesRead << "},\n";
    o << "  \"attempts\": [\n";
    for (std::size_t i = 0; i < results.size(); ++i) {
        const auto& r = results[i];
        o << "    {\"attemptId\": " << jsonEscape(r.attemptId) << ", \"clipId\": " << jsonEscape(r.clipId)
          << ", \"status\": " << jsonEscape(toString(r.status)) << ", \"rejectionReason\": " << jsonEscape(r.rejectionReason)
          << ", \"diagnosticReason\": " << jsonEscape(r.diagnosticReason) << ", \"scaleSource\": " << jsonEscape(toString(r.scaleSource))
          << ", \"pxPerMeter\": " << jnum(r.pxPerMeter) << ", \"intervalSpeedMps\": " << jnum(r.intervalSpeedMps)
          << ", \"intervalSpeedPxPerS\": " << jnum(r.intervalSpeedPxPerS) << ", \"directionDeg\": " << jnum(r.directionDeg)
          << ", \"fitStart\": " << jnum(r.fitStart) << ", \"fitEnd\": " << jnum(r.fitEnd) << ", \"validSamples\": " << r.validSamples
          << ", \"droppedDuplicates\": " << r.droppedDuplicates << ", \"flags\": " << jsonEscape(flagsToString(r.flags)) << "}"
          << (i + 1 < results.size() ? "," : "") << "\n";
    }
    o << "  ]\n}\n";
    return o.str();
}

// ================================ Baseline ==================================================

std::string CompareReport::csv() const {
    std::string out = "attempt_id,change,detail\n";
    for (const auto& r : rows) {
        std::string d = r.detail;
        for (auto& c : d) if (c == ',' || c == '\n') c = ';';
        out += r.attemptId + "," + r.change + "," + d + "\n";
    }
    return out;
}

CompareReport compareWithBaseline(const CsvTable& baseline, const std::vector<AttemptResult>& current, const Tolerances& tol) {
    CompareReport rep;
    std::map<std::string, const AttemptResult*> cur;
    for (const auto& r : current) cur[r.attemptId] = &r;
    std::set<std::string> seen;
    for (const auto& b : baseline.rows) {
        const std::string id = field(b, "attempt_id");
        if (id.empty()) continue;
        seen.insert(id);
        auto it = cur.find(id);
        if (it == cur.end()) {
            rep.rows.push_back({id, "missing_attempt", "in baseline, absent now"});
            ++rep.lostCoverage;
            continue;
        }
        const AttemptResult& r = *it->second;
        const std::string bStatus = field(b, "status");
        const std::string cStatus = toString(r.status);
        auto bSpeed = parseNum(field(b, "interval_speed_mps"));
        auto bDir = parseNum(field(b, "direction_deg"));
        std::vector<std::string> problems;
        if (bStatus != cStatus) {
            if (bStatus == "ok") {
                rep.rows.push_back({id, "lost_coverage", "status " + bStatus + " -> " + cStatus + " " + r.rejectionReason + r.diagnosticReason});
                ++rep.lostCoverage;
            } else if (cStatus == "ok") {
                rep.rows.push_back({id, "gained_coverage", "status " + bStatus + " -> ok"});
                ++rep.gained;
            } else {
                rep.rows.push_back({id, "regression", "status " + bStatus + " -> " + cStatus});
                ++rep.regressions;
            }
            continue;
        }
        const std::string bReason = field(b, "rejection_reason");
        if (!bReason.empty() && bReason != r.rejectionReason) problems.push_back("reason " + bReason + " -> " + r.rejectionReason);
        if (bSpeed && !r.intervalSpeedMps) problems.push_back("speed lost");
        if (bSpeed && r.intervalSpeedMps && std::fabs(*bSpeed - *r.intervalSpeedMps) > tol.speedMps) {
            problems.push_back("speed " + fmt(bSpeed) + " -> " + fmt(r.intervalSpeedMps));
        }
        if (bDir && !r.directionDeg) problems.push_back("direction lost");
        if (bDir && r.directionDeg && std::fabs(*bDir - *r.directionDeg) > tol.directionDeg) {
            problems.push_back("direction " + fmt(bDir) + " -> " + fmt(r.directionDeg));
        }
        auto bN = parseInt(field(b, "valid_samples"));
        if (bN && *bN != r.validSamples) problems.push_back("valid_samples " + std::to_string(*bN) + " -> " + std::to_string(r.validSamples));
        if (problems.empty()) {
            rep.rows.push_back({id, "unchanged", ""});
        } else {
            std::string d;
            for (const auto& p : problems) d += (d.empty() ? "" : "; ") + p;
            rep.rows.push_back({id, "regression", d});
            ++rep.regressions;
        }
    }
    for (const auto& r : current) {
        if (!seen.count(r.attemptId)) {
            rep.rows.push_back({r.attemptId, "new_attempt", toString(r.status)});
            if (r.status == ResultStatus::Ok) ++rep.gained;
        }
    }
    return rep;
}

}  // namespace puttreplay
