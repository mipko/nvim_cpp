local M = {}

local model = require("core.project.model")

local app_header = [=[
#pragma once

namespace project_template
{

[[nodiscard]]
constexpr int square(int value) noexcept
{
    return value * value;
}

} // namespace project_template
]=]

local main_cpp = [=[
#include "app.hpp"

#include <iostream>

int main()
{
    const int result = project_template::square(6);

    std::cout << "Result: " << result << '\n';

    return result == 36 ? 0 : 1;
}
]=]

local test_cpp = [=[
#include "app.hpp"

#include <gtest/gtest.h>

TEST(ProjectTest, PositiveValue)
{
    EXPECT_EQ(project_template::square(6), 36);
}

TEST(ProjectTest, ZeroValue)
{
    EXPECT_EQ(project_template::square(0), 0);
}

TEST(ProjectTest, NegativeValue)
{
    EXPECT_EQ(project_template::square(-6), 36);
}
]=]

local benchmark_cpp = [=[
#include "app.hpp"

#include <benchmark/benchmark.h>

static void BM_Square(benchmark::State& state)
{
    int value = 6;

    for (auto _ : state)
    {
        benchmark::DoNotOptimize(value);

        const int result =
            project_template::square(value);

        benchmark::DoNotOptimize(result);
    }
}

BENCHMARK(BM_Square)
    ->Unit(benchmark::kNanosecond);

BENCHMARK_MAIN();
]=]

local clang_format = [=[
BasedOnStyle: LLVM
IndentWidth: 4
TabWidth: 4
UseTab: Never
ColumnLimit: 100
BreakBeforeBraces: Allman
PointerAlignment: Left
ReferenceAlignment: Left
DerivePointerAlignment: false
AllowShortFunctionsOnASingleLine: None
]=]

local clang_tidy = [=[
Checks: >
  -*,
  clang-analyzer-*,
  bugprone-*,
  performance-*,
  portability-*,
  modernize-use-nullptr,
  modernize-use-override,
  readability-redundant-*
WarningsAsErrors: ''
HeaderFilterRegex: '.*'
FormatStyle: file
]=]

local gitignore = [=[
# Build artifacts
/build/
/compile_commands.json
/CMakeUserPresets.json
/.cache/

# Object and library files
*.o
*.a
*.so
*.so.*

# Editor temporary files
*.swp
*.swo
*~

# Profiling data
perf.data
perf.data.*

# Project Manager recovery
/.project-trash-*/
]=]

-- ==========================================
-- Initial project files
-- ==========================================

function M.files(p)
    model.validate(p)

    local files = {
        ["main.cpp"] = main_cpp,
        ["app.hpp"] = app_header,

        [".clang-format"] = clang_format,
        [".clang-tidy"] = clang_tidy,
        [".gitignore"] = gitignore,
    }

    if p.features.testing then
        files[
            "tests/" .. p.name .. "_test.cpp"
        ] = test_cpp
    end

    if p.features.benchmarking then
        files[
            "benchmarks/"
            .. p.name
            .. "_benchmark.cpp"
        ] = benchmark_cpp
    end

    return files
end
-- ==========================================
-- Individual item templates
-- ==========================================

function M.header()
    return [=[
#pragma once

// Declarations
]=]
end

function M.source(header)
    if header then
        return '#include "'
            .. header
            .. '"\n\n'
            .. "// Implementation\n"
    end

    return "// Implementation\n"
end

function M.executable(name)
    assert(model.valid_name(name),
        "Invalid executable name")

    return string.format([=[
#include <iostream>

int main()
{
    std::cout << "Hello from %s" << '\n';

    return 0;
}
]=], name)
end

return M
