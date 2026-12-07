// A test runner small enough to read in one go: TEST(name) { CHECK(...); }
#pragma once

#include <cstdio>
#include <functional>
#include <string>
#include <vector>

namespace test {

struct Case {
    const char* name;
    std::function<void()> run;
};

inline std::vector<Case>& cases() {
    static std::vector<Case> all;
    return all;
}

inline int& failures() {
    static int n = 0;
    return n;
}

struct Register {
    Register(const char* name, std::function<void()> run) { cases().push_back({name, std::move(run)}); }
};

inline void fail(const char* file, int line, const std::string& what) {
    failures()++;
    std::printf("    FAILED %s:%d: %s\n", file, line, what.c_str());
}

inline int run_all() {
    int failed_cases = 0;
    for (const Case& c : cases()) {
        int before = failures();
        c.run();
        bool ok = failures() == before;
        if (!ok) failed_cases++;
        std::printf("%s %s\n", ok ? "ok  " : "FAIL", c.name);
    }
    std::printf("\n%zu tests, %d failed\n", cases().size(), failed_cases);
    return failed_cases == 0 ? 0 : 1;
}

}  // namespace test

#define TEST(name)                                                    \
    static void test_##name();                                        \
    static test::Register register_##name(#name, test_##name);        \
    static void test_##name()

#define CHECK(condition)                                              \
    do {                                                              \
        if (!(condition)) test::fail(__FILE__, __LINE__, #condition); \
    } while (0)

#define CHECK_EQ(a, b)                                                                  \
    do {                                                                                \
        if (!((a) == (b))) test::fail(__FILE__, __LINE__, std::string(#a " == " #b));   \
    } while (0)
