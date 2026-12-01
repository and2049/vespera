#ifndef VESPERA_SDK_PLUGIN_LIFECYCLE_HPP
#define VESPERA_SDK_PLUGIN_LIFECYCLE_HPP

#include <mutex>
#include <string>

#if defined(__APPLE__) || defined(__linux__)
#include <cerrno>
#include <fcntl.h>
#include <sys/file.h>
#include <unistd.h>
#endif

namespace vespera::sdk {

namespace lifecycle_detail {

// Opens a new description of this process's lock file `name`, or returns -1.
inline int open_lock_file(const char *name) noexcept {
#if defined(__APPLE__) || defined(__linux__)
  try {
#if defined(VESPERA_PLUGIN_LIFECYCLE_DIRECTORY)
    const std::string base = VESPERA_PLUGIN_LIFECYCLE_DIRECTORY;
#elif defined(__APPLE__)
    char buffer[1024];
    const size_t length = confstr(_CS_DARWIN_USER_TEMP_DIR, buffer, sizeof(buffer));
    const std::string base =
        length > 0 && length <= sizeof(buffer) ? std::string(buffer) : std::string();
#else
    const std::string base = "/tmp/";
#endif
    if (base.empty()) {
      return -1;
    }
    const std::string path = base + (base.back() == '/' ? "" : "/") + "vespera-plugin-" + name +
                             "-" + std::to_string(getpid()) + ".lock";
    return open(path.c_str(), O_RDWR | O_CREAT | O_CLOEXEC, 0600);
  } catch (...) {
    return -1;
  }
#else
  static_cast<void>(name);
  return -1;
#endif
}

}

/*
 * Process-wide lock serializing hosted plugin lifecycle calls: creating, configuring,
 * initializing, uninitializing and disposing instances. Some plugins crash when these overlap on
 * different threads, and they can be issued by independently built module libraries, by host
 * code and by host UI catalogs, none of which share a C++ static.
 *
 * Each library holds an exclusive flock(2) on a per-process lock file in the user's private
 * temporary directory while it holds the lock. flock conflicts between separate open file
 * descriptions even within one process, so separately loaded libraries exclude each other; the
 * kernel releases it when the process exits. A library-local recursive mutex serializes threads
 * within the library and makes the lock reentrant on one thread inside one library. Code holding
 * the lock must not call into another library that takes it on the same thread.
 *
 * Acquisition can fail, for example when the lock file cannot be opened. The lock is then not
 * held and converts to false; callers must not make lifecycle calls. Preparation reports an
 * error, and release abandons the instance rather than disposing it unserialized.
 *
 * Constructed with std::try_to_lock it never waits: acquisition() is busy while another thread
 * or library holds the lock, so a thread that must stay responsive can retry later.
 */
class PluginLifecycleLock {
public:
  enum class Acquisition { held, busy, failed };

  PluginLifecycleLock() {
    State &s = state();
    s.mutex.lock();
    finish(s, s.depth > 0 ? Attempt::held : s.acquire_file(true));
  }
  explicit PluginLifecycleLock(std::try_to_lock_t) {
    State &s = state();
    if (!s.mutex.try_lock()) {
      acquisition_ = Acquisition::busy;
      return;
    }
    finish(s, s.depth > 0 ? Attempt::held : s.acquire_file(false));
  }
  ~PluginLifecycleLock() {
    if (acquisition_ != Acquisition::held) {
      return;
    }
    State &s = state();
    if (--s.depth == 0) {
      s.release_file();
    }
    s.mutex.unlock();
  }
  PluginLifecycleLock(const PluginLifecycleLock &) = delete;
  PluginLifecycleLock &operator=(const PluginLifecycleLock &) = delete;

  explicit operator bool() const noexcept { return acquisition_ == Acquisition::held; }
  Acquisition acquisition() const noexcept { return acquisition_; }

private:
  enum class Attempt { held, busy, failed };

  struct State {
    std::recursive_mutex mutex;
    int depth = 0;
    int descriptor = -1;

    Attempt acquire_file(bool wait) noexcept {
#if defined(__APPLE__) || defined(__linux__)
      try {
        if (descriptor < 0) {
          descriptor = lifecycle_detail::open_lock_file("lifecycle");
          if (descriptor < 0) {
            return Attempt::failed;
          }
        }
      } catch (...) {
        return Attempt::failed;
      }
      while (flock(descriptor, LOCK_EX | (wait ? 0 : LOCK_NB)) != 0) {
        if (errno == EWOULDBLOCK && !wait) {
          return Attempt::busy;
        }
        if (errno != EINTR) {
          return Attempt::failed;
        }
      }
      return Attempt::held;
#else
      static_cast<void>(wait);
      return Attempt::failed;
#endif
    }
    void release_file() {
#if defined(__APPLE__) || defined(__linux__)
      flock(descriptor, LOCK_UN);
#endif
    }
  };
  // Function-local and never destroyed, so it outlives static destructors that dispose plugins.
  static State &state() {
    static State *instance = new State;
    return *instance;
  }

  void finish(State &s, Attempt attempt) noexcept {
    if (attempt != Attempt::held) {
      s.mutex.unlock();
      acquisition_ = attempt == Attempt::busy ? Acquisition::busy : Acquisition::failed;
      return;
    }
    ++s.depth;
    acquisition_ = Acquisition::held;
  }

  Acquisition acquisition_ = Acquisition::failed;
};

/*
 * Marks a hosted plugin instance as starting, from before its creation until its preparation
 * has finished. Some plugins crash when another instance is disposed while one is starting, and
 * preparation runs outside the lifecycle lock so that the main thread stays available to it.
 * Disposal, holding the lifecycle lock, asks in_progress() and retries later while it is true.
 *
 * Every mark holds a shared flock(2) on its own description of a per-process file, so marks from
 * separately loaded libraries are all seen; in_progress() tries an exclusive lock on another
 * description. When the file cannot be opened nothing is marked and nothing is seen.
 */
class PluginStartup {
public:
  PluginStartup() noexcept : descriptor_(lifecycle_detail::open_lock_file("startup")) {
#if defined(__APPLE__) || defined(__linux__)
    while (descriptor_ >= 0 && flock(descriptor_, LOCK_SH) != 0) {
      if (errno != EINTR) {
        close(descriptor_);
        descriptor_ = -1;
      }
    }
#endif
  }
  ~PluginStartup() {
#if defined(__APPLE__) || defined(__linux__)
    if (descriptor_ >= 0) {
      close(descriptor_);
    }
#endif
  }
  PluginStartup(const PluginStartup &) = delete;
  PluginStartup &operator=(const PluginStartup &) = delete;

  static bool in_progress() noexcept {
#if defined(__APPLE__) || defined(__linux__)
    static const int probe = lifecycle_detail::open_lock_file("startup");
    if (probe < 0) {
      return false;
    }
    while (flock(probe, LOCK_EX | LOCK_NB) != 0) {
      if (errno != EINTR) {
        return errno == EWOULDBLOCK;
      }
    }
    flock(probe, LOCK_UN);
#endif
    return false;
  }

private:
  int descriptor_ = -1;
};

/*
 * Marks one live instance of a hosted plugin component for as long as the mark exists, so that a
 * disposal can tell whether other instances of the same component are alive in the process, from
 * any library. Every mark holds a shared flock(2) on its own description of a per-process file
 * named after the component. Marks are created and asked on the main thread, where the instances
 * they mark are created and disposed, so the answer cannot change before the caller acts on it.
 * When the file cannot be opened the mark is empty and never reports being alone.
 */
class PluginInstanceMark {
public:
  explicit PluginInstanceMark(std::string component) noexcept : component_(std::move(component)) {
    descriptor_ = open_shared();
  }
  ~PluginInstanceMark() {
#if defined(__APPLE__) || defined(__linux__)
    if (descriptor_ >= 0) {
      close(descriptor_);
    }
#endif
  }
  PluginInstanceMark(const PluginInstanceMark &) = delete;
  PluginInstanceMark &operator=(const PluginInstanceMark &) = delete;

  // True when no other mark of the component exists.
  bool alone() noexcept {
#if defined(__APPLE__) || defined(__linux__)
    if (descriptor_ < 0) {
      return false;
    }
    close(descriptor_);
    descriptor_ = -1;
    bool result = false;
    try {
      const int probe = lifecycle_detail::open_lock_file(("instances-" + component_).c_str());
      if (probe >= 0) {
        int locked;
        while ((locked = flock(probe, LOCK_EX | LOCK_NB)) != 0 && errno == EINTR) {
        }
        result = locked == 0;
        close(probe);
      }
    } catch (...) {
    }
    descriptor_ = open_shared();
    return result && descriptor_ >= 0;
#else
    return false;
#endif
  }

private:
  int open_shared() const noexcept {
#if defined(__APPLE__) || defined(__linux__)
    try {
      int descriptor = lifecycle_detail::open_lock_file(("instances-" + component_).c_str());
      while (descriptor >= 0 && flock(descriptor, LOCK_SH) != 0) {
        if (errno != EINTR) {
          close(descriptor);
          descriptor = -1;
        }
      }
      return descriptor;
    } catch (...) {
      return -1;
    }
#else
    return -1;
#endif
  }

  std::string component_;
  int descriptor_ = -1;
};

}

#endif
