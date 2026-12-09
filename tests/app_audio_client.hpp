#ifndef VESPERA_TEST_APP_AUDIO_CLIENT_HPP
#define VESPERA_TEST_APP_AUDIO_CLIENT_HPP

#include "fake_audio_engine.h"

#include <nlohmann/json.hpp>
#include <vespera/app_audio.h>

#include <array>
#include <bit>
#include <chrono>
#include <cstdint>
#include <cstdio>
#include <initializer_list>
#include <optional>
#include <stdexcept>
#include <string>
#include <string_view>
#include <thread>
#include <utility>
#include <vector>

// The fake engine delivers blocks only when a test invokes them, so a rig fading in on a running
// stream progresses only while something renders. When the status `value` shows a fade in flight,
// renders one silent block toward it and returns true.
inline bool render_crossfade_block(const nlohmann::json &value) {
  if (!value.is_object() || !value.contains("candidate") ||
      !value.at("candidate").contains("crossfade")) {
    return false;
  }
  fake_ae::invoke_silence(fake_ae::control().negotiated_frames);
  return true;
}

inline nlohmann::json settled_audio_request(const vs_app_audio_api *api, void *instance,
                                            const nlohmann::json &request) {
  using Json = nlohmann::json;
  auto reply = Json::parse(api->request(instance, request.dump().c_str()));
  if (!reply.at("ok").get<bool>() || request.at("op") == "status" ||
      request.at("op") == "renderGraph" || request.at("op") == "devices" ||
      request.at("op") == "midiDevices" || request.at("op") == "tempo" ||
      request.at("op") == "tap") {
    return reply;
  }
  const auto deadline = std::chrono::steady_clock::now() + std::chrono::seconds(10);
  for (;;) {
    const auto status = Json::parse(api->request(instance, R"({"op":"status"})"));
    if (!status.at("ok").get<bool>()) {
      return status;
    }
    const auto &value = status.at("value");
    if (!value.contains("candidate")) {
      return reply;
    }
    const auto &candidate = value["candidate"];
    const auto state = candidate["state"].get<std::string>();
    if (render_crossfade_block(value)) {
      continue;
    }
    if (state == "failed") {
      api->request(instance, R"({"op":"cancelCandidate","discard":true})");
      return {{"ok", false}, {"error", candidate["error"]}};
    }
    if (state == "idle" || state == "cancelled" || state == "stopped" ||
        (state == "ready" && candidate["generation"] == candidate["activeGeneration"])) {
      if (reply["value"].is_object() && reply["value"].contains("state")) {
        return status;
      }
      return reply;
    }
    if (std::chrono::steady_clock::now() >= deadline) {
      throw std::runtime_error("candidate did not settle within test deadline");
    }
    std::this_thread::yield();
  }
}

namespace bridge_test {

using Json = nlohmann::json;

// Audio settings for the fake backend's devices, in 128-frame blocks with monitoring on.
inline Json fake_audio(Json input_channels = Json::array({0}),
                       Json output_channels = Json::array({0, 1}), uint32_t sample_rate = 48000) {
  return {{"backend", "fake"},
          {"inputDevice", "input-device"},
          {"outputDevice", "output-device"},
          {"inputChannels", std::move(input_channels)},
          {"outputChannels", std::move(output_channels)},
          {"sampleRate", sample_rate},
          {"bufferSize", 128},
          {"monitor", true}};
}

// Opaque module state data: each value's IEEE-754 bits as little-endian hex.
inline std::string state_hex(std::initializer_list<float> values) {
  std::string hex;
  for (const float value : values) {
    const auto bits = std::bit_cast<uint32_t>(value);
    for (int byte = 0; byte < 4; ++byte) {
      char text[3];
      std::snprintf(text, sizeof text, "%02x", (bits >> (8 * byte)) & 0xffu);
      hex += text;
    }
  }
  return hex;
}

constexpr std::array<const char *, 6> placements{"before-pre-fx", "before-amp", "before-cabinet",
                                                 "after-cabinet", "after-eq",   "after-post-fx"};

struct Affine {
  float gain, offset;
};

// A pedal fixture description with Enabled, Gain and Offset, so it applies x * gain + offset.
inline Json affine_pedal(const std::string &binary, const std::string &slot, Affine affine,
                         float enabled = 1) {
  return Json{{"slot", slot},
              {"binary", binary},
              {"parameters",
               {{{"id", 1}, {"value", enabled}},
                {{"id", 2}, {"value", affine.gain}},
                {{"id", 3}, {"value", affine.offset}}}}};
}

// One Special FX of an expected chain: serial in `gap`, or with `mix`, a branch that reads the
// chain input and is mixed in with crossfade weights 1 - mix and mix.
struct Step {
  size_t gap;
  Affine affine;
  std::optional<float> mix = std::nullopt;
};

// A chain whose pre FX, amp, cabinet, EQ and post FX neighbours each apply a distinct affine map,
// so the gap every Special FX runs in is audible. Gap g lies before section g; gap 5 is last.
struct GapChain {
  static constexpr std::array<const char *, 5> sections{"preFX", "amp", "cabinet", "eq", "postFX"};
  static constexpr std::array<Affine, 5> section_affine{
      {{1.5f, .01f}, {2, 0}, {1.1f, .03f}, {.9f, .04f}, {1.2f, .02f}}};

  Json neighbours;

  GapChain(const std::string &amp_binary, const std::string &pedal_binary)
      : neighbours{
            {"amp", {{"binary", amp_binary}, {"parameters", {{{"id", 1}, {"value", 2}}}}}},
            {"preFX", Json::array({affine_pedal(pedal_binary, "pre-fx.0", section_affine[0])})},
            {"cabinet", Json::array({affine_pedal(pedal_binary, "cabinet", section_affine[2])})},
            {"eq", Json::array({affine_pedal(pedal_binary, "eq", section_affine[3])})},
            {"postFX", Json::array({affine_pedal(pedal_binary, "post-fx.0", section_affine[4])})}} {
  }

  // A preset request with `special_fx` and the neighbours whose bit is set in `mask`.
  Json preset(unsigned mask, const Json &special_fx) const {
    Json request{{"op", "preset"}, {"globals", Json::object()}, {"specialFX", special_fx}};
    for (size_t s = 0; s < sections.size(); ++s) {
      const bool present = mask & (1u << s);
      if (std::string_view(sections[s]) == "amp") {
        request["amp"] = present ? neighbours["amp"] : Json();
      } else {
        request[sections[s]] = present ? neighbours[sections[s]] : Json::array();
      }
    }
    return request;
  }

  // The output for `input` with the masked neighbours and `steps`, those of one gap in order.
  float expected(float input, unsigned mask, const std::vector<Step> &steps) const {
    float x = input;
    for (size_t gap = 0; gap <= sections.size(); ++gap) {
      for (const auto &step : steps) {
        if (step.gap == gap) {
          const float processed = (step.mix ? input : x) * step.affine.gain + step.affine.offset;
          x = step.mix ? (1 - *step.mix) * x + *step.mix * processed : processed;
        }
      }
      if (gap < sections.size() && (mask & (1u << gap))) {
        x = x * section_affine[gap].gain + section_affine[gap].offset;
      }
    }
    return x;
  }
};

}

#endif
