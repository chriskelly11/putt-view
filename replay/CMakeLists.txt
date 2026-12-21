# puttreplay: portable C++17 coordinate-replay library, Windows CLI and CTest suite.
# Independent of the iOS app (not referenced by project.yml). No third-party dependencies.
cmake_minimum_required(VERSION 3.16)
project(puttreplay VERSION 0.3.0 LANGUAGES CXX)

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_CXX_EXTENSIONS OFF)

if(MSVC)
  add_compile_options(/W4 /permissive- /utf-8 /EHsc)
  add_compile_definitions(_CRT_SECURE_NO_WARNINGS)
else()
  add_compile_options(-Wall -Wextra -Wpedantic)
endif()

# Core: math and typed results only. No file I/O, no platform APIs, no OpenCV.
add_library(puttreplay_core src/core.cpp)
target_include_directories(puttreplay_core PUBLIC include)

# I/O: exported-session reader (schema 1), JSON/CSV writers, baseline comparison.
add_library(puttreplay_io src/io.cpp)
target_link_libraries(puttreplay_io PUBLIC puttreplay_core)

add_executable(putt-replay cli/main.cpp)
target_link_libraries(putt-replay PRIVATE puttreplay_io)

include(CTest)
if(BUILD_TESTING)
  set(FIXTURES ${CMAKE_CURRENT_SOURCE_DIR}/tests/fixtures)

  add_executable(test_core tests/test_core.cpp)
  target_link_libraries(test_core PRIVATE puttreplay_core)
  add_test(NAME unit_core COMMAND test_core)

  add_executable(test_io tests/test_io.cpp)
  target_link_libraries(test_io PRIVATE puttreplay_io)
  target_compile_definitions(test_io PRIVATE PUTTREPLAY_FIXTURES="${FIXTURES}")
  add_test(NAME unit_io COMMAND test_io)

  # End to end: exported schema -> results.csv/json, compared by attempt ID with expected values.
  add_test(NAME e2e_basic_calibrated
           COMMAND putt-replay ${FIXTURES}/session_basic
                   --calibration ${FIXTURES}/session_basic/calibration.json
                   --out ${CMAKE_BINARY_DIR}/e2e/basic
                   --baseline ${FIXTURES}/session_basic/expected_results.csv --fail-on-regression)
  add_test(NAME e2e_noscale_diagnostics_only
           COMMAND putt-replay ${FIXTURES}/session_noscale
                   --out ${CMAKE_BINARY_DIR}/e2e/noscale
                   --baseline ${FIXTURES}/session_noscale/expected_results.csv --fail-on-regression)
  # Must fail: a baseline with a different speed, direction and an extra attempt.
  add_test(NAME e2e_detects_regression
           COMMAND putt-replay ${FIXTURES}/session_basic
                   --calibration ${FIXTURES}/session_basic/calibration.json
                   --out ${CMAKE_BINARY_DIR}/e2e/regression
                   --baseline ${FIXTURES}/regression_baseline.csv --fail-on-regression)
  set_tests_properties(e2e_detects_regression PROPERTIES WILL_FAIL TRUE)
  # Must fail: not a folder.
  add_test(NAME e2e_rejects_missing_folder COMMAND putt-replay ${FIXTURES}/does-not-exist)
  set_tests_properties(e2e_rejects_missing_folder PROPERTIES WILL_FAIL TRUE)
endif()
