#ifndef VESPERA_TESTS_SUPPORT_CHECK_HPP
#define VESPERA_TESTS_SUPPORT_CHECK_HPP

#include <chrono>
#include <cstdio>
#include <exception>
#include <functional>
#include <initializer_list>
#include <source_location>
#include <stdexcept>
#include <string>
#include <thread>

namespace test_support {

inline int failures = 0;
inline const char *current_test = "";

// Counts a failed condition against the current test and continues.
#define CHECK(condition)                                                                           \
  do {                                                                                             \
    if (!(condition)) {                                                                            \
      std::fprintf(stderr, "%s:%d: [%s] check failed: %s\n", __FILE__, __LINE__,                   \
                   ::test_support::current_test, #condition);                                      \
      ++::test_support::failures;                                                                  \
    }                                                                                              \
  } while (false)

// Throws on the first failed condition, naming it.
#define REQUIRE(...)                                                                               \
  do {                                                                                             \
    if (!(__VA_ARGS__)) {                                                                          \
      throw std::runtime_error(std::string(__FILE__) + ":" + std::to_string(__LINE__) +            \
                               ": " #__VA_ARGS__);                                                 \
    }                                                                                              \
  } while (false)

// Throws on a failed condition, naming the caller's location.
inline void check(bool condition, std::source_location location = std::source_location::current()) {
  if (!condition) {
    throw std::runtime_error(std::string("check failed at ") + location.file_name() + ":" +
                             std::to_string(location.line()));
  }
}

// Polls `ready` until it holds, failing as a check at the caller's location once `limit` passes.
template <typename Predicate>
void eventually(Predicate ready, std::chrono::milliseconds limit = std::chrono::seconds(5),
                std::source_location location = std::source_location::current()) {
  const auto deadline = std::chrono::steady_clock::now() + limit;
  while (!ready()) {
    check(std::chrono::steady_clock::now() < deadline, location);
    std::this_thread::sleep_for(std::chrono::milliseconds(1));
  }
}

// True when `action` throws `Exception` whose message contains `fragment`; any other outcome is
// reported against the current test.
template <typename Exception, typename Action>
bool throws(Action &&action, const std::string &fragment = {}) {
  try {
    action();
  } catch (const Exception &error) {
    if (std::string(error.what()).find(fragment) != std::string::npos) {
      return true;
    }
    std::fprintf(stderr, "[%s] message lacks '%s': %s\n", current_test, fragment.c_str(),
                 error.what());
    return false;
  } catch (const std::exception &error) {
    std::fprintf(stderr, "[%s] unexpected exception type: %s\n", current_test, error.what());
    return false;
  } catch (...) {
    std::fprintf(stderr, "[%s] unexpected non-standard exception\n", current_test);
    return false;
  }
  return false;
}

// Runs `test`, counting an escaping exception as one failure of the current test.
inline void guard(const std::function<void()> &test) {
  try {
    test();
  } catch (const std::exception &error) {
    std::fprintf(stderr, "[%s] unexpected exception: %s\n", current_test, error.what());
    ++failures;
  }
}

// Reports the suite outcome and returns the process exit status.
inline int summary(const char *suite) {
  if (failures != 0) {
    std::fprintf(stderr, "%d %s check(s) failed\n", failures, suite);
    return 1;
  }
  std::printf("%s tests passed\n", suite);
  return 0;
}

struct TestCase {
  const char *name;
  std::function<void()> run;
};

// Runs each test under its name after `before_each`, then reports the suite outcome.
inline int run_tests(const char *suite, std::initializer_list<TestCase> tests,
                     const std::function<void()> &before_each = {}) {
  for (const auto &test : tests) {
    current_test = test.name;
    guard([&] {
      if (before_each) {
        before_each();
      }
      test.run();
    });
  }
  return summary(suite);
}

}

#endif
