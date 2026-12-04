#ifndef VESPERA_TESTS_SUPPORT_FAKE_SESSION_HPP
#define VESPERA_TESTS_SUPPORT_FAKE_SESSION_HPP

#include <vespera/audio_session.hpp>

#include "../fake_audio_engine.h"

#include <cstdint>
#include <vector>

namespace test_support {

// A mono-input stream on the fake backend's "dev-a", reading input 3 and writing outputs 2 and 1.
inline vespera::StreamConfig fake_stream_config(vespera::OutputMode mode) {
  vespera::StreamConfig result;
  result.backend_id = "fake";
  result.device_id = "dev-a";
  result.input_channel = 3;
  result.output_channels = {2, 1};
  result.output_mode = mode;
  return result;
}

// A rising input ramp and stereo outputs pre-filled with 9, so unwritten samples stand out.
struct FakeBuffers {
  std::vector<float> input;
  std::vector<float> left;
  std::vector<float> right;
  explicit FakeBuffers(uint32_t frames) : input(frames), left(frames, 9.0f), right(frames, 9.0f) {
    for (uint32_t i = 0; i < frames; ++i) {
      input[i] = 0.001f * static_cast<float>(i + 1);
    }
  }
  ae_process_result run(uint32_t frames, uint64_t position) {
    return fake_ae::invoke(input.data(), left.data(), right.data(), frames, position);
  }
};

}

#endif
