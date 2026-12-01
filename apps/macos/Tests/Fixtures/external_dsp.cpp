#include <vespera/kit/module.hpp>

#ifndef EXTERNAL_MODULE_ID
#define EXTERNAL_MODULE_ID "org.example.test-amp"
#endif

namespace {

namespace kit = vespera::kit;

constexpr kit::Parameter role([[maybe_unused]] uint32_t id, kit::Parameter parameter) {
#ifdef EXTERNAL_BYPASS_PARAMETER
  return id == EXTERNAL_BYPASS_PARAMETER ? parameter.bypass() : parameter;
#else
  return parameter;
#endif
}

// EXTERNAL_METADATA describes parameters to the host: Gain shown as signed decibels, a labelled
// Mode and a stepped Voices.
#ifdef EXTERNAL_METADATA
constexpr const char *modes[] = {"Clean", "Crunch", "Lead"};
#endif

struct ExternalAmp {
  static constexpr const char *id = EXTERNAL_MODULE_ID;
  static constexpr const char *name = "External Test Amp";
  static constexpr const char *version = "0.1.0";
  static constexpr uint32_t layouts = VS_LAYOUT_MONO | VS_LAYOUT_STEREO;
#ifdef EXTERNAL_METADATA
  static constexpr auto parameters = kit::parameters(
      role(1, kit::toggle(1, "Enabled").unit("bool")),
      role(2, kit::knob(2, "Gain").shows(-12, 12).decibels()), kit::choice(3, "Mode", modes, 1),
      kit::knob(4, "Voices").range(1, 8).initial(2).steps(8).display_unit(" voices"));
#else
  static constexpr auto parameters = kit::parameters(
      role(1, kit::toggle(1, "Enabled").unit("bool")), role(2, kit::knob(2, "Gain")));
#endif

  struct Processor {
    static constexpr uint32_t latency_frames = 0;
    static constexpr uint64_t tail_frames = 0;
    float gain;
    explicit Processor(const kit::Setup &setup) : gain(setup.values[1]) {}
    void reset() noexcept {}
    void set_parameter(size_t index, float value) noexcept {
      if (index == 1) {
        gain = value;
      }
    }
    kit::Frame process_frame(const kit::Frame &in) noexcept { return {in[0] * gain, in[1] * gain}; }
  };
};

using Module = kit::Module<ExternalAmp>;

}

extern "C" VS_MODULE_EXPORT const vs_module_api *vespera_module_entry(uint32_t version) {
  return version == VS_MODULE_ABI_VERSION ? &Module::api : nullptr;
}
extern "C" VS_MODULE_EXPORT const vs_module_parameter_api *
vespera_module_parameter_entry(uint32_t version) {
  return version == VS_MODULE_PARAMETER_ABI_VERSION ? &Module::parameter_api : nullptr;
}
extern "C" VS_MODULE_EXPORT const vs_module_state_api *
vespera_module_state_entry(uint32_t version) {
  return version == VS_MODULE_STATE_ABI_VERSION ? &Module::state_api : nullptr;
}

#ifdef EXTERNAL_METADATA
extern "C" VS_MODULE_EXPORT const vs_module_metadata_api *
vespera_module_metadata_entry(uint32_t version) {
  return version == VS_MODULE_METADATA_ABI_VERSION ? &Module::metadata_api : nullptr;
}
#endif
