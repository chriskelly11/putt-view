// Tiny test harness (no third-party framework): CHECK records failures, main returns nonzero.
#pragma once
#include <cmath>
#include <cstdio>
#include <string>

namespace check {
inline int& failures() { static int f = 0; return f; }
inline int& passes() { static int p = 0; return p; }
inline void report(bool ok, const char* expr, const char* file, int line, const std::string& extra = "") {
    if (ok) { ++passes(); return; }
    ++failures();
    std::printf("FAIL %s:%d  %s %s\n", file, line, expr, extra.c_str());
}
inline int finish(const char* suite) {
    std::printf("%s: %d checks passed, %d failed\n", suite, passes(), failures());
    return failures() == 0 ? 0 : 1;
}
}  // namespace check

#define CHECK(expr) ::check::report(static_cast<bool>(expr), #expr, __FILE__, __LINE__)
#define CHECK_NEAR(a, b, tol)                                                                        \
    do {                                                                                             \
        const double va_ = static_cast<double>(a), vb_ = static_cast<double>(b);                    \
        ::check::report(std::fabs(va_ - vb_) <= (tol), #a " ~= " #b, __FILE__, __LINE__,           \
                        "(" + std::to_string(va_) + " vs " + std::to_string(vb_) + ")");             \
    } while (0)
