#ifndef VESPERA_TESTS_SUPPORT_FIXTURE_CONTROL_HPP
#define VESPERA_TESTS_SUPPORT_FIXTURE_CONTROL_HPP

#include "../fixtures/probe_control.h"
#include "check.hpp"

#include <dlfcn.h>

#include <cstdio>
#include <cstring>
#include <filesystem>

namespace test_support {

// Returns the control block that the fixture library's `symbol` entry point exposes, or nullptr
// after reporting why. The library is never closed, so the block stays valid for the whole run.
template <typename Control>
Control *open_control(const std::filesystem::path &path, const char *symbol) {
  void *library = dlopen(path.c_str(), RTLD_NOW | RTLD_LOCAL);
  if (library == nullptr) {
    std::fprintf(stderr, "cannot open %s: %s\n", path.c_str(), dlerror());
    return nullptr;
  }
  const auto entry = reinterpret_cast<Control *(*)()>(dlsym(library, symbol));
  if (entry == nullptr) {
    std::fprintf(stderr, "%s lacks %s\n", path.c_str(), symbol);
    return nullptr;
  }
  return entry();
}

// Checks that no probe instance outlived the previous test, then restores the probe's defaults.
inline void reset_probe(probe_control &probe) {
  CHECK(probe.live_instances == 0);
  std::memset(&probe, 0, sizeof(probe));
  probe.fail_prepare_instance = -1;
  probe.fault_instance = -1;
}

}

#endif
