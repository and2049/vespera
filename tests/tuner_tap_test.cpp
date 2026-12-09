// The tuner tap copies the raw device input for pitch analysis, and the live output mute fades
// what reaches the device without touching meters or takes. Both are driven block by block
// through the fake audio engine.
#include <vespera/audio_session.hpp>

#include "fake_audio_engine.h"
#include "support/allocation_counter.hpp"
#include "support/check.hpp"
#include "support/fake_session.hpp"
#include "take_recorder.hpp"
#include "wav_file.hpp"

#include <unistd.h>

#include <algorithm>
#include <array>
#include <atomic>
#include <bit>
#include <cmath>
#include <cstdint>
#include <filesystem>
#include <limits>
#include <memory>
#include <span>
#include <string>
#include <thread>
#include <vector>

namespace {

namespace fs = std::filesystem;
using test_support::allocation_count;
using test_support::counting_allocations;

using vespera::AudioSession;
using vespera::CloseResult;
using vespera::OutputMode;
using vespera::OutputMute;
using vespera::TunerRead;
using vespera::TunerTap;

constexpr uint32_t sample_rate = 48000;
// output_mute_ramp_seconds at the fake backend's rate.
constexpr uint32_t ramp_frames = 480;
// tuner_buffer_seconds at the fake backend's rate; larger than two 256-frame maximum blocks.
constexpr uint32_t tuner_capacity = 24000;

vespera::StreamConfig mono_config(OutputMode mode = OutputMode::monitor) {
  return test_support::fake_stream_config(mode);
}

vespera::StreamConfig stereo_config(OutputMode mode = OutputMode::monitor) {
  auto result = mono_config(mode);
  result.input_mode = vespera::InputMode::stereo;
  result.second_input_channel = 1;
  return result;
}

// Input gain, gate and transpose all change what the graph receives, never what the tap sees.
vespera::StreamConfig conditioned(vespera::StreamConfig config) {
  config.core_io.input_gain_db = 12;
  config.core_io.gate_enabled = true;
  config.core_io.gate_threshold_db = -20;
  config.core_io.transpose_semitones = 3;
  return config;
}

// Drives a stream with one or two inputs and two outputs, continuing its timeline, and keeps
// every input sample as the tap should see it.
struct Driver {
  uint32_t channels;
  std::array<std::vector<float>, 2> expected;
  std::array<std::vector<float>, 2> output;
  uint32_t seed = 1;

  explicit Driver(uint32_t input_channels) : channels(input_channels) {}

  float next_sample(uint32_t channel) {
    seed = seed * 1664525u + 1013904223u;
    switch (seed % 97) {
    case 0:
      return std::numeric_limits<float>::quiet_NaN();
    case 1:
      return -std::numeric_limits<float>::infinity();
    case 2:
      return -0.0f;
    case 3:
      return std::numeric_limits<float>::denorm_min() * static_cast<float>(seed % 7 + 1);
    case 4:
      return 3.5f;
    default:
      return (static_cast<float>(seed >> 8) / 16777216.0f - 0.5f) * (channel == 0 ? 1.0f : 0.25f);
    }
  }

  // Renders one block of fresh input; returns the callback result.
  ae_process_result block(uint32_t frames, bool keep = true) {
    std::array<std::vector<float>, 2> input;
    for (uint32_t channel = 0; channel < channels; ++channel) {
      input[channel].resize(frames);
      for (float &sample : input[channel]) {
        sample = next_sample(channel);
      }
      if (keep) {
        for (const float sample : input[channel]) {
          expected[channel].push_back(std::isfinite(sample) ? sample : 0.0f);
        }
      }
    }
    return run(input, frames);
  }

  // Renders one block holding `value` on every input.
  ae_process_result constant(uint32_t frames, float value) {
    std::array<std::vector<float>, 2> input;
    for (uint32_t channel = 0; channel < channels; ++channel) {
      input[channel].assign(frames, value);
      expected[channel].insert(expected[channel].end(), frames, value);
    }
    return run(input, frames);
  }

  ae_process_result run(std::array<std::vector<float>, 2> &input, uint32_t frames) {
    std::array<std::vector<float>, 2> rendered{std::vector<float>(frames, 9.0f),
                                               std::vector<float>(frames, 9.0f)};
    const float *inputs[] = {input[0].data(), input[1].data()};
    float *outputs[] = {rendered[0].data(), rendered[1].data()};
    const auto result = fake_ae::invoke(inputs, channels, outputs, 2, frames,
                                        fake_ae::control().next_frame_position);
    for (uint32_t channel = 0; channel < 2; ++channel) {
      output[channel].insert(output[channel].end(), rendered[channel].begin(),
                             rendered[channel].end());
    }
    return result;
  }

  // Renders `blocks` blocks holding `value` on every input from buffers allocated beforehand,
  // checking that the callback allocates nothing, and returns the callback results.
  std::vector<ae_process_result> constant_without_allocating(uint32_t blocks, uint32_t frames,
                                                             float value) {
    const std::vector<float> input(frames, value);
    std::array<std::vector<float>, 2> rendered{std::vector<float>(blocks * frames),
                                               std::vector<float>(blocks * frames)};
    std::vector<ae_process_result> results(blocks);
    const float *inputs[] = {input.data(), input.data()};
    counting_allocations.store(true);
    allocation_count.store(0);
    for (uint32_t block = 0; block < blocks; ++block) {
      float *outputs[] = {rendered[0].data() + block * frames, rendered[1].data() + block * frames};
      results[block] = fake_ae::invoke(inputs, channels, outputs, 2, frames,
                                       fake_ae::control().next_frame_position);
    }
    counting_allocations.store(false);
    CHECK(allocation_count.load() == 0);
    for (uint32_t channel = 0; channel < 2; ++channel) {
      output[channel].insert(output[channel].end(), rendered[channel].begin(),
                             rendered[channel].end());
      if (channel < channels) {
        expected[channel].insert(expected[channel].end(), blocks * frames, value);
      }
    }
    return results;
  }

  void forget() {
    for (auto &channel : expected) {
      channel.clear();
    }
  }
};

// Reads the tap into destinations of `capacity` frames and appends what it returned to `into`.
TunerRead drain(AudioSession &session, std::array<std::vector<float>, 2> &into,
                size_t capacity = tuner_capacity) {
  std::array<std::vector<float>, 2> buffers{std::vector<float>(capacity),
                                            std::vector<float>(capacity)};
  const TunerRead read = session.read_tuner_input({buffers[0], buffers[1]});
  for (uint32_t channel = 0; channel < read.channels; ++channel) {
    into[channel].insert(into[channel].end(), buffers[channel].begin(),
                         buffers[channel].begin() + static_cast<std::ptrdiff_t>(read.frames));
  }
  return read;
}

bool same_bits(const std::vector<float> &a, const std::vector<float> &b) {
  return a.size() == b.size() && std::equal(a.begin(), a.end(), b.begin(), [](float x, float y) {
           return std::bit_cast<uint32_t>(x) == std::bit_cast<uint32_t>(y);
         });
}

bool all_equal(std::span<const float> samples, float value) {
  return std::all_of(samples.begin(), samples.end(), [&](float s) { return s == value; });
}

void tap_matches_raw_input(bool stereo) {
  AudioSession session;
  std::array<std::vector<float>, 2> captured;
  session.set_tuner_tap(TunerTap::on);
  const TunerRead before = drain(session, captured);
  CHECK(before.frames == 0 && before.channels == 0 && before.sample_rate == 0);

  session.prepare(conditioned(stereo ? stereo_config() : mono_config()));
  session.start();
  Driver driver(stereo ? 2 : 1);
  for (const uint32_t frames : {1u, 7u, 128u, 256u}) {
    CHECK(driver.block(frames) == AE_PROCESS_OK);
  }
  const TunerRead first = drain(session, captured);
  CHECK(first.channels == driver.channels && first.sample_rate == sample_rate);
  CHECK(first.discontinuity && first.frames == 392);
  for (const uint32_t frames : {33u, 200u, 5u, 255u, 64u}) {
    CHECK(driver.block(frames) == AE_PROCESS_OK);
  }
  const TunerRead second = drain(session, captured);
  CHECK(!second.discontinuity && second.frames == 557);
  const TunerRead empty = drain(session, captured);
  CHECK(!empty.discontinuity && empty.frames == 0);
  session.set_output_mute(OutputMute::muted);
  driver.constant_without_allocating(3, 256, 0.25f);
  CHECK(drain(session, captured).frames == 3 * 256);
  for (uint32_t channel = 0; channel < driver.channels; ++channel) {
    CHECK(same_bits(captured[channel], driver.expected[channel]));
  }
  // The graph did hear the conditioned signal.
  CHECK(!same_bits(std::vector<float>(driver.output[0].begin() + 400, driver.output[0].end()),
                   std::vector<float>(driver.expected[0].begin() + 400, driver.expected[0].end())));
  CHECK(session.close() == CloseResult::closed);
}

void tap_matches_mono_input() { tap_matches_raw_input(false); }

void tap_matches_stereo_input() { tap_matches_raw_input(true); }

void tap_off_captures_nothing() {
  AudioSession session;
  CHECK(session.tuner_tap() == TunerTap::off);
  session.prepare(mono_config());
  session.start();
  Driver driver(1);
  driver.block(128);
  std::array<std::vector<float>, 2> captured;
  const TunerRead off = drain(session, captured);
  CHECK(off.frames == 0 && off.channels == 0);

  session.set_tuner_tap(TunerTap::on);
  CHECK(drain(session, captured).frames == 0);
  driver.forget();
  driver.block(100);
  const TunerRead on = drain(session, captured);
  CHECK(on.frames == 100 && on.discontinuity);
  CHECK(same_bits(captured[0], driver.expected[0]));

  session.set_tuner_tap(TunerTap::off);
  driver.block(64);
  CHECK(drain(session, captured).frames == 0);
  // Audio from before the tap was enabled again is never returned.
  session.set_tuner_tap(TunerTap::on);
  captured[0].clear();
  driver.forget();
  driver.block(32);
  const TunerRead again = drain(session, captured);
  CHECK(again.discontinuity && again.frames == 32);
  CHECK(same_bits(captured[0], driver.expected[0]));
  CHECK(session.close() == CloseResult::closed);
}

// A full ring drops the incoming block whole; the reader learns of the gap and resumes with the
// first block accepted after it, discarding the older audio held before the gap.
void overflow_drops_the_newest_block_and_reports_it() {
  AudioSession session;
  session.set_tuner_tap(TunerTap::on);
  session.prepare(mono_config());
  session.start();
  Driver driver(1);
  std::array<std::vector<float>, 2> captured;
  CHECK(drain(session, captured).frames == 0);
  constexpr uint32_t fitting = tuner_capacity / 128;
  for (uint32_t block = 0; block < fitting + 3; ++block) {
    CHECK(driver.block(128) == AE_PROCESS_OK);
  }
  const TunerRead overflowed = drain(session, captured);
  CHECK(overflowed.discontinuity && overflowed.frames == 0);

  driver.forget();
  driver.block(128);
  driver.block(128);
  const TunerRead resumed = drain(session, captured);
  CHECK(resumed.discontinuity && resumed.frames == 256);
  driver.block(64);
  const TunerRead continued = drain(session, captured);
  CHECK(!continued.discontinuity && continued.frames == 64);
  CHECK(same_bits(captured[0], driver.expected[0]));

  // A read that cannot hold the backlog returns its newest frames and reports the skip.
  captured[0].clear();
  driver.forget();
  for (int block = 0; block < 10; ++block) {
    driver.block(128);
  }
  const TunerRead newest = drain(session, captured, 300);
  CHECK(newest.discontinuity && newest.frames == 300);
  CHECK(same_bits(captured[0], {driver.expected[0].end() - 300, driver.expected[0].end()}));
  captured[0].clear();
  driver.forget();
  driver.block(128);
  const TunerRead next = drain(session, captured, 300);
  CHECK(!next.discontinuity && next.frames == 128);
  CHECK(same_bits(captured[0], driver.expected[0]));
  CHECK(session.close() == CloseResult::closed);
}

void tap_and_mute_survive_a_crossfade() {
  AudioSession session;
  session.set_tuner_tap(TunerTap::on);
  session.prepare(mono_config());
  session.start();
  Driver driver(1);
  std::array<std::vector<float>, 2> captured;
  driver.constant(128, 0.5f);
  CHECK(drain(session, captured).discontinuity);
  session.set_output_mute(OutputMute::muted);
  for (int block = 0; block < 4; ++block) {
    driver.constant(128, 0.5f);
  }
  CHECK(drain(session, captured).frames == 512);
  const size_t muted_from = driver.output[0].size();
  session.request_graph_replacement(std::make_unique<vespera::Graph>(), 200);
  for (int block = 0; block < 4; ++block) {
    CHECK(driver.block(128) == AE_PROCESS_SILENCE);
  }
  CHECK(session.poll().transition.committed == 1);
  driver.block(77);
  const TunerRead after = drain(session, captured);
  CHECK(!after.discontinuity && after.frames == 4 * 128 + 77);
  CHECK(same_bits(captured[0], driver.expected[0]));
  CHECK(all_equal(std::span(driver.output[0]).subspan(muted_from), 0.0f));
  CHECK(session.output_mute() == OutputMute::muted);
  CHECK(session.close() == CloseResult::closed);
}

// The tap and mute belong to the session: a restart and a reopen with another layout keep both,
// and the reader learns that the audio does not continue.
void tap_and_mute_survive_restart_and_reopen() {
  AudioSession session;
  session.set_tuner_tap(TunerTap::on);
  session.set_output_mute(OutputMute::muted);
  session.prepare(mono_config());
  session.start();
  Driver driver(1);
  std::array<std::vector<float>, 2> captured;
  CHECK(driver.constant(128, 0.5f) == AE_PROCESS_SILENCE);
  CHECK(drain(session, captured).frames == 128);
  driver.block(64);
  session.stop();
  session.start();
  captured[0].clear();
  driver.forget();
  CHECK(driver.block(128) == AE_PROCESS_SILENCE);
  const TunerRead restarted = drain(session, captured);
  CHECK(restarted.discontinuity && restarted.frames == 128);
  CHECK(same_bits(captured[0], driver.expected[0]));

  CHECK(session.close() == CloseResult::closed);
  CHECK(session.tuner_tap() == TunerTap::on && session.output_mute() == OutputMute::muted);
  CHECK(drain(session, captured).channels == 0);
  session.prepare(stereo_config());
  session.start();
  Driver stereo(2);
  std::array<std::vector<float>, 2> reopened;
  CHECK(stereo.constant(128, 0.5f) == AE_PROCESS_SILENCE);
  CHECK(all_equal(stereo.output[0], 0.0f) && all_equal(stereo.output[1], 0.0f));
  const TunerRead read = drain(session, reopened);
  CHECK(read.channels == 2 && read.discontinuity && read.frames == 128);
  CHECK(same_bits(reopened[0], stereo.expected[0]) && same_bits(reopened[1], stereo.expected[1]));
  CHECK(session.close() == CloseResult::closed);
}

// The callback and the reader run on different threads. Each input sample is its own index, so
// every read must continue the previous one by exactly one unless it reports a discontinuity.
void reader_runs_concurrently_with_the_callback() {
  AudioSession session;
  session.set_tuner_tap(TunerTap::on);
  session.prepare(mono_config());
  session.start();
  constexpr uint32_t frames = 64;
  constexpr uint32_t blocks = 4000;
  std::atomic<bool> done{false};
  std::thread callback([&] {
    std::vector<float> input(frames), left(frames), right(frames);
    const float *inputs[] = {input.data()};
    float *outputs[] = {left.data(), right.data()};
    for (uint32_t block = 0; block < blocks; ++block) {
      for (uint32_t i = 0; i < frames; ++i) {
        input[i] = static_cast<float>(block * frames + i);
      }
      fake_ae::invoke(inputs, 1, outputs, 2, frames, static_cast<uint64_t>(block) * frames);
    }
    done.store(true, std::memory_order_release);
  });
  std::vector<float> buffer(1000), unused(1000);
  float previous = -1.0f;
  uint64_t received = 0;
  bool consistent = true;
  for (uint64_t reads = 0;; ++reads) {
    const bool finished = done.load(std::memory_order_acquire);
    session.set_output_mute(reads % 2 == 0 ? OutputMute::muted : OutputMute::audible);
    const TunerRead read = session.read_tuner_input({buffer, unused});
    for (size_t i = 0; i < read.frames; ++i) {
      const bool continues = buffer[i] == previous + 1.0f;
      const bool restarts = i == 0 && read.discontinuity && buffer[i] > previous;
      consistent = consistent && (continues || restarts);
      previous = buffer[i];
    }
    received += read.frames;
    if (finished && read.frames == 0) {
      break;
    }
  }
  callback.join();
  CHECK(consistent);
  CHECK(received > 0 && previous == static_cast<float>(blocks * frames - 1));
  CHECK(session.close() == CloseResult::closed);
}

// Checks samples[begin...] ramp linearly from `from` to `to` over ramp_frames, then hold `to`.
void check_ramp(const std::vector<float> &samples, size_t begin, float from, float to) {
  CHECK(samples.size() >= begin + ramp_frames);
  const float slope = 0.5f / ramp_frames;
  float previous = from;
  for (size_t i = begin; i < samples.size(); ++i) {
    const auto elapsed = static_cast<uint32_t>(std::min<size_t>(i - begin + 1, ramp_frames));
    const uint32_t level = from > to ? ramp_frames - elapsed : elapsed;
    const float expected = 0.5f * (static_cast<float>(level) / static_cast<float>(ramp_frames));
    CHECK(samples[i] == expected);
    CHECK(from > to ? samples[i] <= previous : samples[i] >= previous);
    CHECK(std::fabs(samples[i] - previous) <= slope * 1.0001f);
    previous = samples[i];
  }
  CHECK(samples[begin + ramp_frames - 1] == to);
}

void mute_ramps_out_and_back() {
  AudioSession session;
  session.set_tuner_tap(TunerTap::on);
  session.prepare(mono_config());
  session.start();
  Driver driver(1);
  CHECK(driver.constant(128, 0.5f) == AE_PROCESS_OK);
  CHECK(all_equal(driver.output[0], 0.5f) && all_equal(driver.output[1], 0.5f));
  CHECK(session.read_meters().outputs[0].peak == 0.5f);

  session.set_output_mute(OutputMute::muted);
  const size_t muting = driver.output[0].size();
  const auto muted = driver.constant_without_allocating(6, 100, 0.5f);
  CHECK(std::count(muted.begin(), muted.end(), AE_PROCESS_OK) == 5);
  CHECK(muted.back() == AE_PROCESS_SILENCE);
  check_ramp(driver.output[0], muting, 0.5f, 0.0f);
  CHECK(driver.output[0] == driver.output[1]);
  // The meters keep reading the signal ahead of the mute.
  const auto muted_meters = session.read_meters();
  CHECK(muted_meters.outputs[0].peak == 0.5f && muted_meters.output_frames == 600);

  session.set_output_mute(OutputMute::audible);
  const size_t unmuting = driver.output[0].size();
  const auto unmuted = driver.constant_without_allocating(6, 100, 0.5f);
  CHECK(std::count(unmuted.begin(), unmuted.end(), AE_PROCESS_OK) == 6);
  check_ramp(driver.output[0], unmuting, 0.0f, 0.5f);

  // A mute reversed mid-ramp turns back from where it is, without a step.
  session.set_output_mute(OutputMute::muted);
  driver.constant(100, 0.5f);
  session.set_output_mute(OutputMute::audible);
  driver.constant(100, 0.5f);
  const auto &left = driver.output[0];
  for (size_t i = left.size() - 200; i < left.size(); ++i) {
    CHECK(std::fabs(left[i] - left[i - 1]) <= 0.5f / ramp_frames * 1.0001f);
  }
  CHECK(left[left.size() - 101] == 0.5f * (380.0f / ramp_frames));
  CHECK(left.back() == 0.5f * (480.0f / ramp_frames));
  CHECK(session.close() == CloseResult::closed);
}

void mute_on_a_mono_output_device() {
  AudioSession session;
  auto config = mono_config();
  config.output_channel_count = 1;
  config.output_channels = {2, 0};
  session.prepare(config);
  session.start();
  std::vector<float> input(128, 0.5f), output(128, 9.0f);
  const float *inputs[] = {input.data()};
  float *outputs[] = {output.data()};
  CHECK(fake_ae::invoke(inputs, 1, outputs, 1, 128, 0) == AE_PROCESS_OK);
  CHECK(all_equal(output, 0.5f));
  session.set_output_mute(OutputMute::muted);
  CHECK(fake_ae::invoke(inputs, 1, outputs, 1, 128, 128) == AE_PROCESS_OK);
  CHECK(output[0] == 0.5f * (479.0f / ramp_frames));
  CHECK(output[127] == 0.5f * (352.0f / ramp_frames));
  CHECK(session.close() == CloseResult::closed);
}

void mute_requested_before_start_applies_from_the_first_block() {
  AudioSession session;
  session.set_output_mute(OutputMute::muted);
  auto config = mono_config();
  config.tempo.metronome_enabled = true;
  config.tempo.metronome_level_db = 0;
  session.prepare(config);
  session.start();
  Driver driver(1);
  CHECK(driver.constant(128, 0.5f) == AE_PROCESS_SILENCE);
  CHECK(all_equal(driver.output[0], 0.0f) && all_equal(driver.output[1], 0.0f));
  // The meters include the metronome click the device did not play.
  CHECK(session.read_meters().outputs[0].peak > 0.5f);
  CHECK(session.close() == CloseResult::closed);

  // A mute released while prepared lets the next start play from its first block.
  session.prepare(mono_config());
  session.start();
  driver.output = {};
  CHECK(driver.constant(128, 0.5f) == AE_PROCESS_SILENCE);
  session.stop();
  session.set_output_mute(OutputMute::audible);
  session.start();
  driver.output = {};
  CHECK(driver.constant(128, 0.5f) == AE_PROCESS_OK);
  CHECK(all_equal(driver.output[0], 0.5f) && all_equal(driver.output[1], 0.5f));
  CHECK(session.close() == CloseResult::closed);
}

void silent_output_stays_silent() {
  AudioSession session;
  session.prepare(mono_config(OutputMode::silent));
  session.start();
  Driver driver(1);
  for (const OutputMute mute : {OutputMute::muted, OutputMute::audible, OutputMute::muted}) {
    session.set_output_mute(mute);
    for (int block = 0; block < 3; ++block) {
      CHECK(driver.constant(128, 0.5f) == AE_PROCESS_SILENCE);
    }
  }
  CHECK(all_equal(driver.output[0], 0.0f) && all_equal(driver.output[1], 0.0f));
  CHECK(session.close() == CloseResult::closed);
}

void mute_leaves_the_processed_take_unchanged() {
  const fs::path directory =
      fs::temp_directory_path() / ("vespera-tuner-take-" + std::to_string(getpid()));
  fs::remove_all(directory);
  fs::create_directories(directory);
  AudioSession session;
  session.prepare(mono_config());
  session.start();
  vespera::TakeOptions options;
  options.path = directory / "take.wav";
  options.processed_path = directory / "take processed.wav";
  session.start_take(options);
  Driver driver(1);
  driver.constant(128, 0.5f);
  session.set_output_mute(OutputMute::muted);
  for (int block = 0; block < 6; ++block) {
    driver.constant(128, 0.5f);
  }
  session.set_output_mute(OutputMute::audible);
  for (int block = 0; block < 2; ++block) {
    driver.constant(128, 0.5f);
  }
  session.stop_take();
  driver.constant(128, 0.5f);
  CHECK(session.close() == CloseResult::closed);
  const auto status = session.take_status();
  CHECK(status.discontinuities == 0 && status.dropped_frames == 0);
  CHECK(status.end == vespera::TakeEnd::stopped);
  vespera::WavReader reader(options.processed_path);
  const auto format = reader.format();
  CHECK(format.frames == 9 * 128 && format.channels == 2);
  std::vector<float> left(format.frames), right(format.frames);
  float *planes[] = {left.data(), right.data()};
  CHECK(reader.read(planes, format.frames) == format.frames);
  CHECK(all_equal(left, 0.5f) && all_equal(right, 0.5f));
  fs::remove_all(directory);
}

}

int main() {
  return test_support::run_tests(
      "tuner tap",
      {
          {"tap_matches_mono_input", tap_matches_mono_input},
          {"tap_matches_stereo_input", tap_matches_stereo_input},
          {"tap_off_captures_nothing", tap_off_captures_nothing},
          {"overflow_drops_the_newest_block_and_reports_it",
           overflow_drops_the_newest_block_and_reports_it},
          {"tap_and_mute_survive_a_crossfade", tap_and_mute_survive_a_crossfade},
          {"reader_runs_concurrently_with_the_callback",
           reader_runs_concurrently_with_the_callback},
          {"tap_and_mute_survive_restart_and_reopen", tap_and_mute_survive_restart_and_reopen},
          {"mute_ramps_out_and_back", mute_ramps_out_and_back},
          {"mute_on_a_mono_output_device", mute_on_a_mono_output_device},
          {"mute_requested_before_start_applies_from_the_first_block",
           mute_requested_before_start_applies_from_the_first_block},
          {"silent_output_stays_silent", silent_output_stays_silent},
          {"mute_leaves_the_processed_take_unchanged", mute_leaves_the_processed_take_unchanged},
      },
      fake_ae::reset);
}
