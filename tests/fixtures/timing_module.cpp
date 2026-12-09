#include <vespera/kit/module.hpp>

// Applies Gain. With Announce on when prepared it reports three frames of latency, and whenever
// it processes with Announce on for the first time since it turned on, it tells the host that a
// new preparation would report different timing.

namespace {

namespace kit = vespera::kit;

struct Timing {
  static constexpr const char *id = "test.timing";
  static constexpr const char *name = "Timing Probe";
  static constexpr const char *version = "0.1.0";
  static constexpr uint32_t layouts = VS_LAYOUT_MONO | VS_LAYOUT_STEREO;
  static constexpr auto parameters =
      kit::parameters(kit::knob(1, "Gain").range(0, 4).initial(1), kit::toggle(2, "Announce"));

  struct Processor {
    static constexpr uint64_t tail_frames = 0;
    static constexpr uint32_t announced_latency = 3;
    const kit::Host &host;
    float gain;
    bool announce;
    bool announced = false;
    uint32_t latency;

    Processor(const kit::Setup &setup, kit::Host &host)
        : host(host), gain(setup.values[0]), announce(setup.values[1] >= 0.5f),
          latency(announce ? announced_latency : 0) {}
    uint32_t latency_frames() const noexcept { return latency; }
    void reset() noexcept {}
    void set_parameter(size_t index, float value) noexcept {
      if (index == 0) {
        gain = value;
        return;
      }
      const bool on = value >= 0.5f;
      announced = announced && on;
      announce = on;
    }
    kit::Frame process_frame(const kit::Frame &in) noexcept {
      if (announce && !announced) {
        announced = true;
        host.timing_changed();
      }
      return {in[0] * gain, in[1] * gain};
    }
  };
};

}

VESPERA_KIT_MODULE(Timing)
