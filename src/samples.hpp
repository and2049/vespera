#ifndef VESPERA_SRC_SAMPLES_HPP
#define VESPERA_SRC_SAMPLES_HPP

#include <bit>
#include <cmath>
#include <cstdint>
#include <limits>

namespace vespera::detail {

// Whether every sample is finite. The whole run is scanned without an early exit, which keeps the
// loop a plain reduction the compiler vectorizes.
inline bool finite_samples(const float *samples, uint32_t frames) noexcept {
  constexpr uint32_t exponent = 0x7f800000u;
  uint32_t non_finite = 0;
  for (uint32_t i = 0; i < frames; ++i) {
    non_finite |=
        static_cast<uint32_t>((std::bit_cast<uint32_t>(samples[i]) & exponent) == exponent);
  }
  return non_finite == 0;
}

// Whether every sample of `count` planar channels is finite.
inline bool finite_samples(const float *const *channels, uint32_t count, uint32_t frames) noexcept {
  for (uint32_t c = 0; c < count; ++c) {
    if (!finite_samples(channels[c], frames)) {
      return false;
    }
  }
  return true;
}

// The largest magnitude among the samples that are numbers, or zero when there are none. Eight
// independent running maxima replace one, since a single ordered-compare chain is not a reduction
// the compiler vectorizes; the result does not depend on the order of comparison.
inline float peak_magnitude(const float *samples, uint32_t frames) noexcept {
  constexpr uint32_t lanes = 8;
  float peaks[lanes] = {};
  uint32_t i = 0;
  for (; i + lanes <= frames; i += lanes) {
    for (uint32_t lane = 0; lane < lanes; ++lane) {
      const float magnitude = std::fabs(samples[i + lane]);
      peaks[lane] = peaks[lane] < magnitude ? magnitude : peaks[lane];
    }
  }
  float peak = 0.0f;
  for (const float lane : peaks) {
    peak = peak < lane ? lane : peak;
  }
  for (; i < frames; ++i) {
    const float magnitude = std::fabs(samples[i]);
    peak = peak < magnitude ? magnitude : peak;
  }
  return peak;
}

inline uint64_t saturating_add(uint64_t a, uint64_t b) noexcept {
  return b > std::numeric_limits<uint64_t>::max() - a ? std::numeric_limits<uint64_t>::max()
                                                      : a + b;
}

// Copies `count` planar channels, replacing every non-finite sample with zero. A destination may
// alias its source.
inline void copy_zeroing_non_finite(const float *const *sources, float *const *destinations,
                                    uint32_t count, uint32_t frames) noexcept {
  for (uint32_t c = 0; c < count; ++c) {
    for (uint32_t i = 0; i < frames; ++i) {
      const float sample = sources[c][i];
      destinations[c][i] = std::isfinite(sample) ? sample : 0.0f;
    }
  }
}

} // namespace vespera::detail

#endif
