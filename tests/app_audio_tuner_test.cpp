// The bridge's tuner operation: request validation, the status field, the output mute it drives
// and its survival across a device reconfiguration.
#include "app_audio_client.hpp"
#include "fake_audio_engine.h"
#include "support/check.hpp"

#include <cmath>
#include <nlohmann/json.hpp>
#include <numbers>
#include <vespera/app_audio.h>

#include <algorithm>
#include <array>
#include <cstdio>
#include <source_location>
#include <string>
#include <vector>

namespace {

using Json = nlohmann::json;
using test_support::check;

constexpr float input_level = 0.5f;
// output_mute_ramp_seconds at the fake backend's 48 kHz.
constexpr uint32_t ramp_frames = 480;

Json configuration(Json audio = bridge_test::fake_audio()) {
  return {{"audio", std::move(audio)}, {"globals", Json::object()}};
}

Json tuner(bool enabled, bool muted) {
  return {{"op", "tuner"}, {"enabled", enabled}, {"muted", muted}};
}

struct Bridge {
  const vs_app_audio_api *api = vespera_app_audio_entry(1);
  void *instance = api->create();

  Bridge() { check(instance != nullptr); }
  ~Bridge() { api->destroy(instance); }
  Bridge(const Bridge &) = delete;
  Bridge &operator=(const Bridge &) = delete;

  Json raw(const Json &request) {
    return Json::parse(api->request(instance, request.dump().c_str()));
  }
  Json send(const Json &request) { return settled_audio_request(api, instance, request); }
  Json status() {
    const auto reply = raw({{"op", "status"}});
    check(reply.at("ok").get<bool>());
    return reply.at("value");
  }
  void start(const Json &config) {
    check(send({{"op", "start"}, {"configuration", config}}).at("ok").get<bool>());
    check(status().at("state") == "running");
  }
  // Renders one block of constant input on every input the stream opened and returns the first
  // output channel after checking the others match it.
  std::vector<float> block(ae_process_result expected,
                           std::source_location at = std::source_location::current()) {
    const auto &control = fake_ae::control();
    const auto inputs = static_cast<uint32_t>(control.requested_inputs.size());
    std::vector<float> input(128, input_level), left(128), right(128);
    const float *in[] = {input.data(), input.data()};
    float *out[] = {left.data(), right.data()};
    check(fake_ae::invoke(in, inputs, out, 2, 128, control.next_frame_position) == expected, at);
    check(left == right, at);
    return left;
  }
};

bool constant(const std::vector<float> &samples, float value) {
  return std::all_of(samples.begin(), samples.end(), [&](float s) { return s == value; });
}

void requests_are_validated() {
  Bridge bridge;
  const auto refused = [&](const Json &request) {
    const auto reply = bridge.raw(request);
    return !reply.at("ok").get<bool>();
  };
  check(refused({{"op", "tuner"}, {"enabled", true}}));
  check(refused({{"op", "tuner"}, {"muted", false}}));
  check(refused({{"op", "tuner"}}));
  for (const Json &wrong : {Json("true"), Json(1), Json(nullptr), Json::array({true})}) {
    check(refused({{"op", "tuner"}, {"enabled", wrong}, {"muted", false}}));
    check(refused({{"op", "tuner"}, {"enabled", true}, {"muted", wrong}}));
  }
  const auto unknown = bridge.raw({{"op", "tuner"}, {"enabled", true}, {"muted", false}, {"x", 1}});
  check(unknown.at("error") == "Audio operation tuner has unknown field x");
  // Refused requests changed nothing.
  check(!bridge.status().contains("tuner"));

  const auto reply = bridge.raw(tuner(true, true));
  check(reply.at("ok").get<bool>());
  check(reply.at("value") == Json({{"enabled", true}, {"muted", true}}));
  check(bridge.raw(tuner(false, true)).at("value") == Json({{"enabled", false}, {"muted", false}}));
}

void status_reports_the_tuner_only_while_enabled() {
  Bridge bridge;
  check(!bridge.status().contains("tuner"));
  check(bridge.raw(tuner(true, false)).at("ok").get<bool>());
  check(bridge.status().at("tuner") == Json({{"frequency", nullptr}}));
  bridge.start(configuration());
  for (int block = 0; block < 4; ++block) {
    check(constant(bridge.block(AE_PROCESS_OK), input_level));
  }
  const auto running = bridge.status();
  check(running.at("tuner").contains("frequency"));
  check(running.at("tuner").at("frequency").is_null() ||
        running.at("tuner").at("frequency").is_number());
  check(bridge.raw(tuner(false, false)).at("ok").get<bool>());
  check(!bridge.status().contains("tuner"));
  check(bridge.send({{"op", "stop"}}).at("ok").get<bool>());
  check(bridge.raw(tuner(true, false)).at("ok").get<bool>());
  check(bridge.status().at("tuner").at("frequency").is_null());
}

void mute_follows_the_request_and_survives_a_reconfiguration() {
  Bridge bridge;
  check(bridge.raw(tuner(true, true)).at("ok").get<bool>());
  bridge.start(configuration());
  check(constant(bridge.block(AE_PROCESS_SILENCE), 0.0f));

  // Disabling the tuner releases the mute whatever `muted` says.
  check(bridge.raw(tuner(false, true)).at("ok").get<bool>());
  std::vector<float> heard;
  for (int block = 0; block < 5; ++block) {
    const auto rendered = bridge.block(AE_PROCESS_OK);
    heard.insert(heard.end(), rendered.begin(), rendered.end());
  }
  check(heard[0] == input_level * (1.0f / ramp_frames));
  check(heard[ramp_frames - 1] == input_level && heard.back() == input_level);
  check(std::is_sorted(heard.begin(), heard.end()));

  check(bridge.raw(tuner(true, false)).at("ok").get<bool>());
  check(constant(bridge.block(AE_PROCESS_OK), input_level));
  check(bridge.raw(tuner(true, true)).at("ok").get<bool>());
  for (int block = 0; block < 4; ++block) {
    bridge.block(AE_PROCESS_OK);
  }
  check(constant(bridge.block(AE_PROCESS_SILENCE), 0.0f));

  // A new device layout reopens the stream; the tuner stays on and muted from its first block.
  const int opens = fake_ae::control().open_calls;
  bridge.start(configuration(bridge_test::fake_audio(Json::array({0, 1}))));
  check(fake_ae::control().open_calls == opens + 1);
  check(fake_ae::control().requested_inputs.size() == 2);
  check(constant(bridge.block(AE_PROCESS_SILENCE), 0.0f));
  check(bridge.status().contains("tuner"));
  check(bridge.raw(tuner(true, false)).at("ok").get<bool>());
  bridge.block(AE_PROCESS_OK);
  for (int block = 0; block < 4; ++block) {
    bridge.block(AE_PROCESS_OK);
  }
  check(constant(bridge.block(AE_PROCESS_OK), input_level));
}

}

// Feeds `seconds` of one sine per input, polling status as the app does, and returns the last
// reported frequency.
Json reading(Bridge &bridge, std::array<double, 2> hertz, std::array<float, 2> level,
             double seconds) {
  const auto &control = fake_ae::control();
  const auto inputs = static_cast<uint32_t>(control.requested_inputs.size());
  Json frequency;
  std::vector<float> first(128), second(128), left(128), right(128);
  uint64_t frame = 0;
  for (int block = 0; frame < static_cast<uint64_t>(seconds * 48000.0); ++block) {
    for (size_t i = 0; i < 128; ++i, ++frame) {
      const double phase = 2.0 * std::numbers::pi * static_cast<double>(frame) / 48000.0;
      first[i] = level[0] * static_cast<float>(std::sin(phase * hertz[0]));
      second[i] = level[1] * static_cast<float>(std::sin(phase * hertz[1]));
    }
    const float *in[] = {first.data(), second.data()};
    float *out[] = {left.data(), right.data()};
    check(fake_ae::invoke(in, inputs, out, 2, 128, control.next_frame_position) == AE_PROCESS_OK);
    if (block % 12 == 11) {
      frequency = bridge.status().at("tuner").at("frequency");
    }
  }
  return frequency;
}

bool within_a_cent(const Json &frequency, double hertz) {
  return frequency.is_number() &&
         std::abs(1200.0 * std::log2(frequency.get<double>() / hertz)) < 1.0;
}

void status_reports_the_pitch_of_the_louder_input() {
  Bridge bridge;
  check(bridge.raw(tuner(true, false)).at("ok").get<bool>());
  bridge.start(configuration());
  check(within_a_cent(reading(bridge, {82.41, 0.0}, {0.2f, 0.0f}, 1.0), 82.41));
  check(reading(bridge, {82.41, 0.0}, {0.0f, 0.0f}, 1.0).is_null());

  check(bridge
            .send({{"op", "start"},
                   {"configuration", configuration(bridge_test::fake_audio(Json::array({0, 1})))}})
            .at("ok")
            .get<bool>());
  check(fake_ae::control().requested_inputs.size() == 2);
  check(within_a_cent(reading(bridge, {196.0, 110.0}, {0.01f, 0.3f}, 1.0), 110.0));
  check(within_a_cent(reading(bridge, {196.0, 110.0}, {0.3f, 0.01f}, 1.0), 196.0));
}

int main() {
  const std::array<std::pair<const char *, void (*)()>, 4> tests{{
      {"requests_are_validated", requests_are_validated},
      {"status_reports_the_tuner_only_while_enabled", status_reports_the_tuner_only_while_enabled},
      {"status_reports_the_pitch_of_the_louder_input",
       status_reports_the_pitch_of_the_louder_input},
      {"mute_follows_the_request_and_survives_a_reconfiguration",
       mute_follows_the_request_and_survives_a_reconfiguration},
  }};
  int failed = 0;
  for (const auto &[name, test] : tests) {
    fake_ae::reset();
    try {
      test();
    } catch (const std::exception &error) {
      std::fprintf(stderr, "%s: %s\n", name, error.what());
      ++failed;
    }
  }
  if (failed != 0) {
    return 1;
  }
  std::printf("app audio tuner tests passed\n");
  return 0;
}
