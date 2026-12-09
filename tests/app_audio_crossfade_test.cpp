// Rig changes on a running stream fade the new graph in inside the callback instead of stopping
// the stream. The fake backend renders only when a test invokes it, so these tests drive every
// block themselves and inspect the bridge's status between blocks.
#include "app_audio_client.hpp"
#include "fake_audio_engine.h"
#include "fixtures/probe_control.h"
#include "support/check.hpp"
#include "support/fixture_control.hpp"
#include "support/offline_io.hpp"
#include "wav_file.hpp"

#include <nlohmann/json.hpp>
#include <vespera/app_audio.h>

#ifdef __APPLE__
#include "support/virtual_midi_source.hpp"
#endif

#include <pthread.h>
#include <unistd.h>

#include <array>
#include <chrono>
#include <cmath>
#include <cstdio>
#include <filesystem>
#include <fstream>
#include <functional>
#include <source_location>
#include <string>
#include <thread>
#include <vector>

namespace {

namespace fs = std::filesystem;
using Json = nlohmann::json;
using test_support::check;

std::string gain_module;
std::string probe_module;
std::string timing_module;
std::string midi_module;
probe_control *probe = nullptr;

constexpr float input_level = 0.5f;
// The bridge's 30 ms fade at the fake backend's 48 kHz.
constexpr uint32_t fade_frames = 1440;

Json gain_amp(float gain) {
  return {{"binary", gain_module}, {"parameters", {{{"id", 1}, {"value", gain}}}}};
}

// The probe passes its input through unchanged; it takes no described parameter values.
Json probe_amp() { return {{"binary", probe_module}, {"parameters", Json::array()}}; }

Json configuration(const Json &amp, Json audio = bridge_test::fake_audio()) {
  return {{"audio", std::move(audio)}, {"globals", Json::object()}, {"amp", amp}};
}

Json rig(const Json &amp) { return {{"op", "rig"}, {"amp", amp}, {"cabinet", Json::array()}}; }

// The session's documented crossfade: incoming weight min(1, elapsed / length).
float mix(float from, float to, uint64_t elapsed) {
  const double weight = elapsed >= fade_frames ? 1.0 : static_cast<double>(elapsed) / fade_frames;
  return static_cast<float>(static_cast<double>(from) * (1.0 - weight) +
                            static_cast<double>(to) * weight);
}

uint64_t thread_id() { return static_cast<uint64_t>(reinterpret_cast<uintptr_t>(pthread_self())); }

struct Bridge {
  const vs_app_audio_api *api = vespera_app_audio_entry(1);
  void *instance = api->create();
  std::array<float, 128> input{}, left{}, right{};

  Bridge() {
    check(instance != nullptr);
    input.fill(input_level);
  }
  ~Bridge() { destroy(); }
  Bridge(const Bridge &) = delete;
  Bridge &operator=(const Bridge &) = delete;

  // Joins the bridge's workers, so fixture records they wrote can be read afterwards.
  void destroy() {
    if (instance != nullptr) {
      api->destroy(instance);
      instance = nullptr;
    }
  }
  Json raw(const Json &request) {
    return Json::parse(api->request(instance, request.dump().c_str()));
  }
  // Waits for any candidate to settle, rendering silent blocks while one fades in.
  Json send(const Json &request) { return settled_audio_request(api, instance, request); }
  Json status() {
    const auto reply = raw({{"op", "status"}});
    check(reply.at("ok").get<bool>());
    return reply.at("value");
  }
  // Renders one block of the constant input, continuing the stream's timeline, and returns the
  // left output after checking the right matches it.
  std::vector<float> block(ae_process_result expected = AE_PROCESS_OK,
                           std::source_location at = std::source_location::current()) {
    check(fake_ae::invoke(input.data(), left.data(), right.data(), 128,
                          fake_ae::control().next_frame_position) == expected,
          at);
    check(left == right, at);
    return {left.begin(), left.end()};
  }
  // Polls status without rendering until a fade has begun, and returns that status.
  Json until_fading(std::source_location at = std::source_location::current()) {
    Json value;
    test_support::eventually(
        [&] {
          value = status();
          check(value.at("candidate").at("state") != "failed", at);
          return value.at("candidate").contains("crossfade");
        },
        std::chrono::seconds(10), at);
    return value;
  }
  // Renders blocks, polling status after each, until no fade is in flight; returns every sample.
  std::vector<float> through_fade(std::vector<Json> *statuses = nullptr,
                                  std::source_location at = std::source_location::current()) {
    std::vector<float> samples;
    for (int blocks = 0; blocks < 64; ++blocks) {
      const auto rendered = block(AE_PROCESS_OK, at);
      samples.insert(samples.end(), rendered.begin(), rendered.end());
      const auto value = status();
      if (statuses != nullptr) {
        statuses->push_back(value);
      }
      if (!value.at("candidate").contains("crossfade")) {
        return samples;
      }
    }
    check(false, at);
    return samples;
  }
};

uint64_t active_generation(const Json &status) {
  return status.at("candidate").at("activeGeneration").get<uint64_t>();
}

bool settled(const Json &status) {
  const auto &candidate = status.at("candidate");
  return !candidate.contains("crossfade") && candidate.at("state") == "ready" &&
         candidate.at("generation") == candidate.at("activeGeneration");
}

// Every sample is constant `value`.
bool constant(const std::vector<float> &samples, float value) {
  for (const float sample : samples) {
    if (sample != value) {
      return false;
    }
  }
  return true;
}

// samples[offset...] crossfade from `from` to `to` over the fade, then hold `to`.
void check_fade(const std::vector<float> &samples, size_t offset, float from, float to,
                std::source_location at = std::source_location::current()) {
  check(samples.size() >= offset + fade_frames, at);
  for (size_t i = offset; i < samples.size(); ++i) {
    check(std::abs(samples[i] - mix(from, to, i - offset + 1)) <= 1e-6f, at);
    if (i > offset) {
      check(from < to ? samples[i] >= samples[i - 1] : samples[i] <= samples[i - 1], at);
    }
  }
  check(samples.back() == to, at);
}

struct Counts {
  int opens = fake_ae::control().open_calls;
  int starts = fake_ae::control().start_calls;
  int stops = fake_ae::control().stop_calls;
  bool unchanged() const {
    const auto &control = fake_ae::control();
    return control.open_calls == opens && control.start_calls == starts &&
           control.stop_calls == stops;
  }
};

void start(Bridge &bridge, const Json &config) {
  check(bridge.send({{"op", "start"}, {"configuration", config}}).at("ok"));
  check(bridge.status().at("state") == "running");
}

// A rig change while running fades the new graph in sample by sample, without stopping,
// restarting or reopening the stream, and the app sees the candidate as pending until the new
// graph is the one being heard.
void crossfade_keeps_the_stream_running() {
  Bridge bridge;
  start(bridge, configuration(gain_amp(2)));
  check(constant(bridge.block(), 1.0f));
  const Counts counts;
  const auto previous = active_generation(bridge.status());
  const auto reply = bridge.raw(rig(gain_amp(4)));
  check(reply.at("ok").get<bool>() &&
        reply.at("value").at("candidate").at("activeGeneration") == previous);

  const auto fading = bridge.until_fading();
  const auto &candidate = fading.at("candidate");
  check(candidate.at("state") == "waiting" && active_generation(fading) == previous);
  check(candidate.at("crossfade").at("frames") == fade_frames);
  check(candidate.at("crossfade").at("fadedFrames") == 0);
  const auto generation = candidate.at("crossfade").at("generation").get<uint64_t>();
  check(generation > previous);
  check(fading.at("state") == "running");

  std::vector<Json> statuses;
  const auto samples = bridge.through_fade(&statuses);
  check(samples.size() == 12 * 128);
  check_fade(samples, 0, 1.0f, 2.0f);
  for (size_t i = 0; i + 1 < statuses.size(); ++i) {
    const auto &pending = statuses[i].at("candidate");
    check(pending.at("state") == "waiting" && active_generation(statuses[i]) == previous);
    check(pending.at("crossfade").at("fadedFrames") == std::min<size_t>(128 * (i + 1), 1440));
  }
  check(settled(statuses.back()) && active_generation(statuses.back()) == generation);
  check(constant(bridge.block(), 2.0f));
  check(counts.unchanged());
  check(bridge.status().at("blocks").get<uint64_t>() == 1 + 12 + 1);
}

// A rig with a different latency crossfades too; the reported latency changes when the fade
// concludes. The candidate's modules are prepared once, on the loader thread, and the outgoing
// graph is destroyed on the loader thread as well, never inside a status request.
void latency_change_crossfades_and_prepares_off_the_status_thread() {
  for (uint32_t &latency : probe->latency_frames) {
    latency = 5;
  }
  Bridge bridge;
  start(bridge, configuration(gain_amp(2)));
  const auto base = bridge.status().at("latencyFrames").get<uint32_t>();
  const Counts counts;
  const int32_t ordinal = probe->next_instance;
  check(bridge.raw(rig(probe_amp())).at("ok"));
  check(bridge.until_fading().at("latencyFrames") == base);
  std::vector<Json> statuses;
  const auto samples = bridge.through_fade(&statuses);
  check_fade(samples, 0, 1.0f, 0.5f);
  for (size_t i = 0; i + 1 < statuses.size(); ++i) {
    check(statuses[i].at("latencyFrames") == base);
  }
  check(statuses.back().at("latencyFrames") == base + 5);
  check(constant(bridge.block(), 0.5f));

  check(bridge.raw(rig(gain_amp(3))).at("ok"));
  bridge.until_fading();
  check_fade(bridge.through_fade(), 0, 0.5f, 1.5f);
  check(bridge.status().at("latencyFrames") == base);
  check(counts.unchanged());
  check(probe->next_instance == ordinal + 1);
  // Gives the loader time to take the retired graph before teardown joins it.
  for (int i = 0; i < 20; ++i) {
    bridge.status();
    std::this_thread::sleep_for(std::chrono::milliseconds(5));
  }
  bridge.destroy();
  int prepares = 0, destroys = 0;
  for (uint32_t i = 0; i < std::min<uint32_t>(probe->op_count, PROBE_MAX_OPS); ++i) {
    if (probe->ops[i].instance == ordinal) {
      prepares += probe->ops[i].op == PROBE_OP_PREPARE;
      destroys += probe->ops[i].op == PROBE_OP_DESTROY;
    }
  }
  check(prepares == 1 && destroys == 1);
  check(probe->prepare_threads[ordinal] != thread_id());
  check(probe->destroy_threads[ordinal] != thread_id());
  check(probe->live_instances == 0);
}

// A rig change arriving while a fade is in flight waits for it: the first fade completes
// unchanged, its rig becomes active, and then the newest rig fades in.
void second_change_waits_for_the_fade() {
  Bridge bridge;
  start(bridge, configuration(gain_amp(1)));
  const Counts counts;
  check(bridge.raw(rig(gain_amp(2))).at("ok"));
  const auto first = bridge.until_fading().at("candidate").at("crossfade").at("generation");
  std::vector<float> samples;
  for (int i = 0; i < 4; ++i) {
    const auto rendered = bridge.block();
    samples.insert(samples.end(), rendered.begin(), rendered.end());
  }
  const auto reply = bridge.raw(rig(gain_amp(4)));
  check(reply.at("ok").get<bool>());
  const auto &waiting = reply.at("value").at("candidate");
  check(waiting.at("crossfade").at("generation") == first);
  check(waiting.at("generation").get<uint64_t>() > first.get<uint64_t>());
  check(waiting.at("state") == "queued" || waiting.at("state") == "preparing" ||
        waiting.at("state") == "waiting");

  bool first_adopted = false;
  test_support::eventually(
      [&] {
        const auto rendered = bridge.block();
        samples.insert(samples.end(), rendered.begin(), rendered.end());
        const auto value = bridge.status();
        first_adopted = first_adopted || active_generation(value) == first.get<uint64_t>();
        return settled(value);
      },
      std::chrono::seconds(10));
  check(first_adopted);
  check_fade({samples.begin(), samples.begin() + fade_frames}, 0, 0.5f, 1.0f);
  size_t second = fade_frames;
  while (second < samples.size() && samples[second] == 1.0f) {
    ++second;
  }
  check(second % 128 == 0);
  check_fade(samples, second, 1.0f, 2.0f);
  check(counts.unchanged());
}

// Stopping, or reopening the stream for other device settings, during a fade ends it with the
// stream closed; the graphs it held are handed to the loader and the next start works.
void stop_or_reconfigure_during_the_fade() {
  {
    Bridge bridge;
    start(bridge, configuration(gain_amp(2)));
    for (const bool queued : {true, false}) {
      check(bridge.raw(rig(probe_amp())).at("ok"));
      bridge.until_fading();
      if (!queued) {
        check(std::abs(bridge.block()[127] - mix(1.0f, 0.5f, 128)) < 1e-6f);
      }
      const auto stopped = bridge.send({{"op", "stop"}});
      check(stopped.at("ok").get<bool>());
      const auto value = bridge.status();
      check(value.at("state") == "stopped" && !value.at("candidate").contains("crossfade"));
      check(value.at("candidate").at("state") != "failed");
      start(bridge, configuration(gain_amp(2)));
      check(constant(bridge.block(), 1.0f));
    }
    for (int i = 0; i < 20; ++i) {
      bridge.status();
      std::this_thread::sleep_for(std::chrono::milliseconds(5));
    }
    bridge.destroy();
    check(probe->live_instances == 0);
    // The candidate the queued stop cancelled. The rig committed by the later stop became the
    // session's graph, whose modules the next start removes as it always has.
    check(probe->destroy_threads[0] != thread_id());
  }

  Bridge bridge;
  start(bridge, configuration(gain_amp(2)));
  check(bridge.raw(rig(gain_amp(4))).at("ok"));
  bridge.until_fading();
  bridge.block();
  const auto opens = fake_ae::control().open_calls;
  auto audio = bridge_test::fake_audio(Json::array({0}), Json::array({1, 0}));
  const auto reopened =
      bridge.send({{"op", "start"}, {"configuration", configuration(gain_amp(3), audio)}});
  check(reopened.at("ok").get<bool>());
  check(fake_ae::control().open_calls == opens + 1);
  check(fake_ae::control().requested_outputs == std::vector<uint32_t>({1, 0}));
  const auto value = bridge.status();
  check(value.at("state") == "running" && settled(value));
  check(constant(bridge.block(), 1.5f));
}

// A failure of either graph during the fade puts the stream into recovery and fails the
// candidate; a restart recovers.
void graph_failure_during_the_fade() {
  for (const bool incoming : {true, false}) {
    Bridge bridge;
    const int32_t first = probe->next_instance;
    start(bridge, configuration(incoming ? gain_amp(2) : probe_amp()));
    const int32_t next = probe->next_instance;
    check(bridge.raw(rig(incoming ? probe_amp() : gain_amp(4))).at("ok"));
    bridge.until_fading();
    probe->fault = PROBE_FAULT_ERROR;
    probe->fault_instance = incoming ? next : first;
    bridge.block(AE_PROCESS_FAILED);
    const auto value = bridge.status();
    check(value.at("state") == "recovery_required");
    check(value.at("candidate").at("state") == "failed");
    check(!value.at("candidate").contains("crossfade"));
    check(value.at("candidate").at("error") == "Audio stopped while switching rigs");
    probe->fault = PROBE_FAULT_NONE;
    probe->fault_instance = -1;
    start(bridge, configuration(gain_amp(3)));
    check(constant(bridge.block(), 1.5f));
    bridge.destroy();
    check(probe->live_instances == 0);
  }
}

// Cancelling during a fade cannot withdraw it: the fade completes and its rig stays active, and
// only a rig waiting behind it is dropped. Parameters then reach the faded-in graph live.
void cancel_during_the_fade() {
  for (const bool waiting : {false, true}) {
    Bridge bridge;
    start(bridge, configuration(gain_amp(2)));
    const Counts counts;
    check(bridge.raw(rig(gain_amp(4))).at("ok"));
    const auto fading = bridge.until_fading();
    const auto generation = fading.at("candidate").at("crossfade").at("generation");
    if (waiting) {
      check(bridge.raw(rig(gain_amp(3))).at("ok"));
    }
    const auto cancelled = bridge.raw({{"op", "cancelCandidate"}, {"discard", true}});
    check(cancelled.at("ok").get<bool>());
    check(cancelled.at("value").at("candidate").contains("crossfade"));
    check_fade(bridge.through_fade(), 0, 1.0f, 2.0f);
    for (int i = 0; i < 10; ++i) {
      check(constant(bridge.block(), 2.0f));
      const auto value = bridge.status();
      check(active_generation(value) == generation);
      check(value.at("candidate").at("state") == "cancelled");
      std::this_thread::sleep_for(std::chrono::milliseconds(2));
    }
    check(bridge.send({{"op", "parameter"}, {"id", 1}, {"value", 3.0}}).at("ok"));
    check(constant(bridge.block(), 1.5f));
    check(active_generation(bridge.status()) == generation);
    check(counts.unchanged());
  }
}

// A take keeps recording across a crossfaded rig change with no discontinuity; its processed
// file holds the crossfade as heard, and its sidecar keeps the latency the take started with.
void take_continues_across_the_fade() {
  for (uint32_t &latency : probe->latency_frames) {
    latency = 5;
  }
  const fs::path directory =
      fs::temp_directory_path() / ("vespera-crossfade-take-" + std::to_string(getpid()));
  fs::remove_all(directory);
  fs::create_directories(directory);
  const auto path = directory / "take.wav";
  const auto processed_path = directory / "take processed.wav";
  Bridge bridge;
  start(bridge, configuration(gain_amp(2)));
  const auto latency = bridge.status().at("latencyFrames").get<uint64_t>();
  const Counts counts;
  check(bridge
            .send({{"op", "record"},
                   {"action", "start"},
                   {"path", path.string()},
                   {"processedPath", processed_path.string()}})
            .at("ok"));
  std::vector<float> heard;
  for (int i = 0; i < 3; ++i) {
    const auto rendered = bridge.block();
    heard.insert(heard.end(), rendered.begin(), rendered.end());
  }
  check(bridge.raw(rig(probe_amp())).at("ok"));
  bridge.until_fading();
  const auto faded = bridge.through_fade();
  heard.insert(heard.end(), faded.begin(), faded.end());
  check(bridge.status().at("latencyFrames") == latency + 5);
  check(bridge.status().at("recording").at("state") == "recording");
  for (int i = 0; i < 3; ++i) {
    const auto rendered = bridge.block();
    heard.insert(heard.end(), rendered.begin(), rendered.end());
  }
  check(bridge.send({{"op", "record"}, {"action", "stop"}}).at("ok"));
  bridge.block();
  test_support::eventually([&] { return bridge.status().at("recording").at("state") == "idle"; },
                           std::chrono::seconds(30));
  check(counts.unchanged());

  std::ifstream sidecar_file(fs::path(path).replace_extension(".json"));
  const auto sidecar = Json::parse(sidecar_file);
  check(sidecar.at("discontinuities") == 0 && sidecar.at("droppedFrames") == 0);
  check(sidecar.at("frames") == heard.size());
  check(sidecar.at("processed").at("frames") == heard.size());
  check(sidecar.at("processed").at("latencyFrames") == latency);
  vespera::WavFormat format;
  const auto recorded = test_support::read_wav(path, format);
  check(format.frames == heard.size() && constant(recorded[0], input_level));
  const auto processed = test_support::read_wav(processed_path, format);
  check(format.frames == heard.size());
  check(processed[0] == heard && processed[1] == heard);
  check_fade({heard.begin() + 3 * 128, heard.end()}, 0, 1.0f, 0.5f);
  bridge.destroy();
  fs::remove_all(directory);
}

// The stop, swap and start path remains for a stream not yet running, and for a restart that
// resets the beat, which needs a quiescent stream.
void quiescent_fallbacks() {
  Bridge bridge;
  const Counts before;
  start(bridge, configuration(gain_amp(2)));
  check(fake_ae::control().start_calls == before.starts + 1);
  check(fake_ae::control().invoked_frames == 0);
  check(constant(bridge.block(), 1.0f));
  for (int i = 0; i < 4; ++i) {
    bridge.block();
  }
  check(bridge.status().at("beat").get<double>() > 0);
  const Counts running;
  const auto restarted =
      bridge.send({{"op", "start"}, {"configuration", configuration(gain_amp(3))}});
  check(restarted.at("ok").get<bool>());
  check(fake_ae::control().open_calls == running.opens);
  check(fake_ae::control().stop_calls == running.stops + 1);
  check(fake_ae::control().start_calls == running.starts + 1);
  check(bridge.status().at("beat").get<double>() == 0);
  check(constant(bridge.block(), 1.5f));
}

// A rig change that arrives while the stream is open and its first rig is still pending
// replaces that rig; the device is neither closed nor reopened.
void rig_change_while_starting_keeps_the_stream_open() {
  Bridge bridge;
  check(bridge.raw({{"op", "start"}, {"configuration", configuration(gain_amp(2))}}).at("ok"));
  const Counts opened;
  check(bridge.raw(rig(gain_amp(3))).at("ok"));
  check(fake_ae::control().open_calls == opened.opens);
  check(fake_ae::control().stop_calls == opened.stops);
  test_support::eventually([&] { return bridge.status().at("state") == "running"; },
                           std::chrono::seconds(10));
  check(fake_ae::control().open_calls == opened.opens);
  check(fake_ae::control().start_calls == opened.starts + 1);
  check(constant(bridge.block(), 1.5f));
}

// A parameter sent during a fade joins a new candidate instead of reaching either graph; after
// the fade, parameters and MIDI reach the faded-in graph and nothing held by the old one leaks.
void parameters_and_midi_across_the_fade() {
  Bridge bridge;
  auto config = configuration(gain_amp(1));
  config["specialFX"] = Json::array(
      {Json{{"slot", "specialFX.midi"}, {"binary", midi_module}, {"parameters", Json::array()}}});
  start(bridge, config);
  const Counts counts;
  check(bridge.raw(rig(gain_amp(2))).at("ok"));
  const auto fading = bridge.until_fading();
  const auto generation = fading.at("candidate").at("crossfade").at("generation").get<uint64_t>();
  const auto during = bridge.raw({{"op", "parameter"}, {"id", 1}, {"value", 3.0}});
  check(during.at("ok").get<bool>());
  bridge.through_fade();
  test_support::eventually(
      [&] {
        bridge.block();
        const auto value = bridge.status();
        return settled(value) && active_generation(value) > generation;
      },
      std::chrono::seconds(10));
  check(constant(bridge.block(), 1.5f));
  const auto rebuilt = active_generation(bridge.status());
  check(bridge.send({{"op", "parameter"}, {"id", 1}, {"value", 1.0}}).at("ok"));
  check(constant(bridge.block(), 0.5f));
  check(active_generation(bridge.status()) == rebuilt);
  check(counts.unchanged());

#ifdef __APPLE__
  const test_support::VirtualMidiSource source(CFSTR("vespera crossfade test"),
                                               CFSTR("vespera crossfade test source"));
  check(bridge.send({{"op", "midi"}, {"source", source.id}, {"channel", 1}, {"slot", "specialFX"}})
            .at("ok"));
  const std::vector<uint8_t> note_on{0x90, 64, 100};
  // The MIDI fixture adds the held note's 64 / 128 to its input.
  auto settles_at = [&](float value) {
    test_support::eventually([&] { return bridge.block()[127] == value; }, std::chrono::seconds(2));
  };
  source.send(note_on);
  settles_at(1.0f);
  check(bridge.raw(rig(gain_amp(3))).at("ok"));
  bridge.until_fading();
  bridge.through_fade();
  check(bridge.status().at("midiSource") == source.id);
  check(constant(bridge.block(), 1.5f));
  source.send(note_on);
  settles_at(2.0f);
  check(counts.unchanged());
#endif
}

// A module announcing new timing is prepared again and faded in like any rig change; one that
// announces it while it is itself fading in is prepared again once its fade has concluded.
void timing_preparation_crossfades() {
  Bridge bridge;
  auto timing = [&](float announce) {
    return Json::array(
        {Json{{"slot", "pre-fx.0"},
              {"binary", timing_module},
              {"parameters", {{{"id", 1}, {"value", 2}}, {{"id", 2}, {"value", announce}}}}}});
  };
  auto config = configuration(gain_amp(1));
  config["preFX"] = timing(0);
  start(bridge, config);
  const auto base = bridge.status().at("latencyFrames").get<uint32_t>();
  const Counts counts;

  check(bridge.raw({{"op", "preFX"}, {"modules", timing(1)}}).at("ok"));
  const auto first =
      bridge.until_fading().at("candidate").at("crossfade").at("generation").get<uint64_t>();
  std::vector<Json> statuses;
  bridge.through_fade(&statuses);
  check(statuses.back().at("latencyFrames") == base + 3);
  // The faded-in graph announced its timing while fading in; that is acted on only now.
  check(statuses.back().at("candidate").at("generation").get<uint64_t>() == first + 1);
  check(active_generation(statuses.back()) == first);
  for (size_t i = 0; i + 1 < statuses.size(); ++i) {
    check(statuses[i].at("candidate").at("generation") == first);
  }
  test_support::eventually(
      [&] {
        bridge.block();
        const auto value = bridge.status();
        return settled(value);
      },
      std::chrono::seconds(10));
  check(active_generation(bridge.status()) == first + 1);
  check(bridge.status().at("latencyFrames") == base + 3);
  check(constant(bridge.block(), 1.0f));

  // The bridge prepares one configuration again at most once, so this one differs in gain.
  check(bridge.send({{"op", "parameter"}, {"slot", "pre-fx.0"}, {"id", 1}, {"value", 3}}).at("ok"));
  check(bridge.send({{"op", "parameter"}, {"slot", "pre-fx.0"}, {"id", 2}, {"value", 0}}).at("ok"));
  check(bridge.send({{"op", "parameter"}, {"slot", "pre-fx.0"}, {"id", 2}, {"value", 1}}).at("ok"));
  const auto announced = active_generation(bridge.status());
  std::this_thread::sleep_for(std::chrono::milliseconds(1100));
  bridge.block();
  test_support::eventually(
      [&] {
        bridge.block();
        const auto value = bridge.status();
        return settled(value) && active_generation(value) > announced;
      },
      std::chrono::seconds(10));
  check(constant(bridge.block(), 1.5f));
  check(bridge.status().at("latencyFrames") == base + 3);
  check(counts.unchanged());
}

}

int main(int argc, char **argv) {
  if (argc != 5) {
    std::fprintf(stderr, "usage: %s GAIN PROBE TIMING MIDI\n", argv[0]);
    return 2;
  }
  gain_module = argv[1];
  probe_module = argv[2];
  timing_module = argv[3];
  midi_module = argv[4];
  probe = test_support::open_control<probe_control>(probe_module, PROBE_CONTROL_SYMBOL);
  if (probe == nullptr) {
    return 2;
  }
  const std::array<std::pair<const char *, void (*)()>, 11> tests{{
      {"crossfade_keeps_the_stream_running", crossfade_keeps_the_stream_running},
      {"latency_change_crossfades_and_prepares_off_the_status_thread",
       latency_change_crossfades_and_prepares_off_the_status_thread},
      {"second_change_waits_for_the_fade", second_change_waits_for_the_fade},
      {"stop_or_reconfigure_during_the_fade", stop_or_reconfigure_during_the_fade},
      {"graph_failure_during_the_fade", graph_failure_during_the_fade},
      {"cancel_during_the_fade", cancel_during_the_fade},
      {"take_continues_across_the_fade", take_continues_across_the_fade},
      {"quiescent_fallbacks", quiescent_fallbacks},
      {"rig_change_while_starting_keeps_the_stream_open",
       rig_change_while_starting_keeps_the_stream_open},
      {"parameters_and_midi_across_the_fade", parameters_and_midi_across_the_fade},
      {"timing_preparation_crossfades", timing_preparation_crossfades},
  }};
  int failed = 0;
  for (const auto &[name, test] : tests) {
    fake_ae::reset();
    test_support::reset_probe(*probe);
    try {
      test();
    } catch (const std::exception &error) {
      std::fprintf(stderr, "%s: %s\n", name, error.what());
      ++failed;
    }
  }
  return failed == 0 && test_support::failures == 0 ? 0 : 1;
}
