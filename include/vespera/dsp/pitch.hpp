#ifndef VESPERA_DSP_PITCH_HPP
#define VESPERA_DSP_PITCH_HPP

#include <vespera/dsp/common.hpp>
#include <vespera/dsp/fft.hpp>
#include <vespera/dsp/filters.hpp>
#include <vespera/dsp/utility.hpp>

#include <algorithm>
#include <array>
#include <bit>
#include <cmath>
#include <complex>
#include <cstddef>
#include <numbers>
#include <optional>
#include <span>
#include <stdexcept>
#include <utility>
#include <vector>

// Monophonic pitch tracking for an instrument tuner.
//
// PitchDetector turns a mono stream into analysis frames. The stream is low-passed by an
// eighth-order Butterworth filter at 0.35 times the analysis rate, decimated by an integer factor
// to an analysis rate of at least 20 kHz (22.05 or 24 kHz for the common 44.1 to 192 kHz rates;
// unchanged below 40 kHz), high-passed at 20 Hz to remove DC and rumble, and analysed every 20 ms
// over the last 4096 analysis samples (186 ms at 22.05 kHz). Each frame:
//   * rejects windows that begin before a note's onset or span a change of note, which would
//     otherwise read several cents off;
//   * computes the McLeod normalised square difference function (NSDF) through the real FFT and
//     takes the first key maximum at least 0.9 times the highest one, which prefers the
//     fundamental period over its multiples; a period that is only common to two notes sounding
//     together is replaced by the stronger note's;
//   * refines the period by parabolic interpolation at the NSDF peak a whole number of periods
//     away nearest to 512 analysis samples, dividing the interpolation error by that number;
//   * measures the fundamental alone from its phase advance across the window, which removes the
//     sharp bias stiff strings give the NSDF (see fundamental_frequency()).
// Periods outside [25, 1300] Hz give no estimate.
//
// PitchStabilizer turns frames into a reading suitable for tuning: it gates frames on level (with
// hysteresis) and clarity, takes the median of the last five accepted estimates, locks onto a note
// until a different one (more than 70 cents away) holds the median and three consecutive
// estimates, smooths in cents with an 80 ms time constant (restarted at every note change, so
// readings never glide between notes), and holds the last reading for 300 ms after estimates stop
// before clearing it. All timing is counted in frames, so results depend only on the samples
// pushed.
//
// With the default constants and the stream at 44.1 to 96 kHz, synthetic plucked strings from
// 30 Hz to 1.2 kHz read within 0.2 cents of their first partial once settled. The first reading
// follows an onset by 0.20 to 0.26 s, a change of note is shown within 0.25 s, and a reading clears
// about 0.34 s after the signal stops. A new note within about 12 Hz of a string still ringing
// beside it beats with it: it reads up to 3 cents off and takes up to 0.6 s to show. A steady
// hum above the -50 dBFS gate is a pitch like any other and is read as such.
//
// Tuner combines the two. Every class belongs to one thread; prepare() allocates and may be called
// again to change the sample rate, and nothing else allocates. Non-finite input samples are
// treated as silence. Results are identical however the stream is divided into chunks.

namespace vespera::dsp {

inline constexpr double pitch_minimum_frequency = 25.0;
inline constexpr double pitch_maximum_frequency = 1300.0;

// One analysis window. frequency and clarity are 0 when the window has no periodic candidate in
// range; otherwise clarity is the interpolated NSDF peak height in (0, 1].
struct PitchFrame {
  float level = 0.0f;
  float frequency = 0.0f;
  float clarity = 0.0f;
};

class PitchDetector {
public:
  static constexpr std::size_t window_size = 4096;
  static constexpr double minimum_analysis_rate = 20000.0;
  static constexpr double hop_seconds = 0.02;
  static constexpr double key_maximum_threshold = 0.9;
  static constexpr double lowpass_ratio = 0.35;
  static constexpr double highpass_frequency = 20.0;
  static constexpr double refinement_lag = 512.0;
  static constexpr std::size_t phase_window_size = 3072;
  static constexpr double minimum_fundamental_share = 1e-3;
  static constexpr double maximum_fundamental_correction_cents = 20.0;
  static constexpr double maximum_phase_disagreement_cents = 1.0;
  static constexpr std::size_t onset_segments = 8;
  static constexpr double minimum_onset_ratio = 0.5;
  static constexpr double minimum_low_partial_share = 0.05;
  static constexpr double minimum_upper_partial_share = 0.01;
  static constexpr std::size_t maximum_shared_period_ratio = 4;
  static constexpr std::size_t consistency_segments = 4;
  static constexpr double minimum_consistency = 0.9;

  void prepare(double sample_rate) {
    validate_sample_rate(sample_rate);
    const std::size_t decimation =
        std::max<std::size_t>(1, static_cast<std::size_t>(sample_rate / minimum_analysis_rate));
    const double analysis_rate = sample_rate / static_cast<double>(decimation);
    const std::size_t maximum_lag =
        static_cast<std::size_t>(std::ceil(analysis_rate / pitch_minimum_frequency)) + 2;
    const std::size_t fft_size = std::bit_ceil(window_size + maximum_lag + 1);

    std::array<BiquadCoefficients, 4> lowpass;
    for (std::size_t stage = 0; stage < lowpass.size(); ++stage) {
      const double angle = std::numbers::pi * static_cast<double>(2 * stage + 1) / 16.0;
      lowpass[stage] = BiquadCoefficients::lowpass(sample_rate, lowpass_ratio * analysis_rate,
                                                   1.0 / (2.0 * std::cos(angle)));
    }
    const BiquadCoefficients highpass =
        BiquadCoefficients::highpass(analysis_rate, highpass_frequency, std::numbers::sqrt2 / 2.0);

    std::optional<RealFft> fft(std::in_place, fft_size);
    std::vector<float> ring(window_size);
    std::vector<float> window(window_size);
    std::vector<float> buffer(fft_size);
    std::vector<float> real(fft_size / 2 + 1);
    std::vector<float> imaginary(fft_size / 2 + 1);
    std::vector<double> taper(phase_window_size);
    for (std::size_t n = 0; n < taper.size(); ++n) {
      const double phase =
          2.0 * std::numbers::pi * static_cast<double>(n) / static_cast<double>(taper.size());
      taper[n] = 0.35875 - 0.48829 * std::cos(phase) + 0.14128 * std::cos(2.0 * phase) -
                 0.01168 * std::cos(3.0 * phase);
    }
    std::vector<double> nsdf(maximum_lag + 1);

    lowpass_.set_coefficients(lowpass);
    highpass_.set_coefficients(highpass);
    fft_.swap(fft);
    ring_.swap(ring);
    window_.swap(window);
    buffer_.swap(buffer);
    real_.swap(real);
    imaginary_.swap(imaginary);
    taper_.swap(taper);
    nsdf_.swap(nsdf);
    sample_rate_ = sample_rate;
    decimation_ = decimation;
    analysis_rate_ = analysis_rate;
    hop_ = static_cast<std::size_t>(std::round(hop_seconds * analysis_rate));
    maximum_lag_ = maximum_lag;
    reset();
  }

  void reset() noexcept {
    lowpass_.reset();
    highpass_.reset();
    std::fill(ring_.begin(), ring_.end(), 0.0f);
    write_ = 0;
    phase_ = 0;
    since_frame_ = 0;
    frame_ = {};
  }

  // Requires prepare(). Returns true when this sample completed an analysis frame.
  bool process(float sample) noexcept {
    const double input = std::isfinite(sample) ? static_cast<double>(sample) : 0.0;
    const double low = lowpass_.process(input);
    if (++phase_ < decimation_) {
      return false;
    }
    phase_ = 0;
    ring_[write_] = static_cast<float>(highpass_.process(low));
    write_ = write_ + 1 == window_size ? 0 : write_ + 1;
    if (++since_frame_ < hop_) {
      return false;
    }
    since_frame_ = 0;
    analyse();
    return true;
  }

  [[nodiscard]] bool prepared() const noexcept { return fft_.has_value(); }
  [[nodiscard]] const PitchFrame &frame() const noexcept { return frame_; }
  [[nodiscard]] double sample_rate() const noexcept { return sample_rate_; }
  [[nodiscard]] double analysis_rate() const noexcept { return analysis_rate_; }
  [[nodiscard]] std::size_t decimation() const noexcept { return decimation_; }
  // Stream samples between frames.
  [[nodiscard]] std::size_t frame_samples() const noexcept { return hop_ * decimation_; }
  [[nodiscard]] double frame_seconds() const noexcept {
    return static_cast<double>(frame_samples()) / sample_rate_;
  }

private:
  struct Peak {
    double lag = 0.0;
    double height = 0.0;
  };

  void analyse() noexcept {
    const std::size_t head = window_size - write_;
    std::copy(ring_.begin() + static_cast<std::ptrdiff_t>(write_), ring_.end(), window_.begin());
    std::copy(ring_.begin(), ring_.begin() + static_cast<std::ptrdiff_t>(write_),
              window_.begin() + static_cast<std::ptrdiff_t>(head));

    double energy = 0.0;
    for (const float sample : window_) {
      energy += static_cast<double>(sample) * static_cast<double>(sample);
    }
    frame_ = {};
    frame_.level = static_cast<float>(std::sqrt(energy / static_cast<double>(window_size)));
    if (!(energy > minimum_energy) || !std::isfinite(energy) || rising()) {
      return;
    }

    std::copy(window_.begin(), window_.end(), buffer_.begin());
    std::fill(buffer_.begin() + window_size, buffer_.end(), 0.0f);
    fft_->forward(buffer_, real_, imaginary_);
    total_power_ = 0.0;
    for (std::size_t k = 0; k < real_.size(); ++k) {
      real_[k] = real_[k] * real_[k] + imaginary_[k] * imaginary_[k];
      imaginary_[k] = 0.0f;
      total_power_ += static_cast<double>(real_[k]);
    }
    fft_->inverse(real_, imaginary_, buffer_);
    normalise(energy);

    std::size_t index = 0;
    const std::optional<Peak> peak = pick_period(index);
    if (!peak || !consistent(index)) {
      return;
    }
    const double coarse = analysis_rate_ / peak->lag;
    if (coarse < pitch_minimum_frequency || coarse > pitch_maximum_frequency) {
      return;
    }
    const double frequency = fundamental_frequency(analysis_rate_ / refine(peak->lag), energy);
    frame_.frequency = static_cast<float>(frequency);
    frame_.clarity = static_cast<float>(std::min(peak->height, 1.0));
  }

  // A window that starts before a note's onset reads that note sharp or flat, because the NSDF
  // of a signal that fills only part of the window changes with lag. Such windows, and those
  // spanning a louder new note over an old one, are rejected: no segment of the window may hold
  // less than minimum_onset_ratio of the power of any later segment. Segments overlap and each
  // spans the longest period in range, so a steady low note has the same power in all of them.
  // Decays always pass.
  bool rising() const noexcept {
    const std::size_t length = maximum_lag_;
    const std::size_t stride = (window_size - length) / (onset_segments - 1);
    double later = 0.0;
    for (std::size_t segment = onset_segments; segment-- > 0;) {
      double power = 0.0;
      for (std::size_t n = segment * stride; n < segment * stride + length; ++n) {
        power += static_cast<double>(window_[n]) * static_cast<double>(window_[n]);
      }
      if (power < minimum_onset_ratio * later) {
        return true;
      }
      later = std::max(later, power);
    }
    return false;
  }

  // A window spanning a change of note can still be periodic overall, often at a period shared by
  // the two notes. Requiring the period's correlation in every part of the window to reach
  // minimum_consistency of the whole window's rejects it.
  bool consistent(std::size_t lag) const noexcept {
    const std::size_t length = (window_size - lag) / consistency_segments;
    for (std::size_t segment = 0; segment < consistency_segments; ++segment) {
      double cross = 0.0;
      double power = 0.0;
      for (std::size_t n = segment * length; n < (segment + 1) * length; ++n) {
        const double first = window_[n];
        const double second = window_[n + lag];
        cross += first * second;
        power += first * first + second * second;
      }
      if (!(2.0 * cross >= minimum_consistency * nsdf_[lag] * power)) {
        return false;
      }
    }
    return true;
  }

  // Fills nsdf_ from the window and its autocorrelation in buffer_, scaled by the transform size.
  void normalise(double energy) noexcept {
    const double scale = 2.0 / static_cast<double>(fft_->size());
    double norm = 2.0 * energy;
    for (std::size_t lag = 0; lag <= maximum_lag_; ++lag) {
      nsdf_[lag] = norm > minimum_energy ? scale * static_cast<double>(buffer_[lag]) / norm : 0.0;
      const double first = window_[lag];
      const double last = window_[window_size - 1 - lag];
      norm -= first * first + last * last;
    }
  }

  Peak interpolate(std::size_t index) const noexcept {
    const double left = nsdf_[index - 1];
    const double centre = nsdf_[index];
    const double right = nsdf_[index + 1];
    const double curvature = left - 2.0 * centre + right;
    if (!(curvature < 0.0)) {
      return {static_cast<double>(index), centre};
    }
    const double offset = std::clamp(0.5 * (left - right) / curvature, -0.5, 0.5);
    return {static_cast<double>(index) + offset, centre - 0.25 * (left - right) * offset};
  }

  // Calls visit(index) for the highest sample of every positive NSDF region after the zero-lag
  // lobe whose maximum is interior to the analysed lags.
  template <typename Visit> void key_maxima(Visit &&visit) const noexcept {
    std::size_t lag = 1;
    while (lag < maximum_lag_ && nsdf_[lag] > 0.0) {
      ++lag;
    }
    std::size_t best = 0;
    for (; lag < maximum_lag_; ++lag) {
      if (nsdf_[lag] > 0.0) {
        if (best == 0 || nsdf_[lag] > nsdf_[best]) {
          best = lag;
        }
      } else if (best != 0) {
        visit(best);
        best = 0;
      }
    }
    if (best != 0 && nsdf_[best + 1] < nsdf_[best]) {
      visit(best);
    }
  }

  std::optional<Peak> pick_period(std::size_t &chosen) const noexcept {
    double highest = 0.0;
    key_maxima([&](std::size_t index) { highest = std::max(highest, nsdf_[index]); });
    if (!(highest > 0.0)) {
      return std::nullopt;
    }
    chosen = 0;
    key_maxima([&](std::size_t index) {
      if (chosen == 0 && nsdf_[index] >= key_maximum_threshold * highest) {
        chosen = index;
      }
    });
    if (chosen == 0) {
      return std::nullopt;
    }
    Peak peak = interpolate(chosen);
    if (!has_low_partials(peak.lag)) {
      chosen = shared_period_note(chosen);
      if (chosen == 0) {
        return std::nullopt;
      }
      peak = interpolate(chosen);
    }
    return peak;
  }

  // Whether the period `lag` belongs to a single note: the spectrum has a meaningful share of its
  // power at the period's first partial, or, for a weak or missing fundamental, at both its second
  // and third. Two notes sounding together can make the mixture periodic at a common period that
  // fails this, such as a fifth below the lower of two notes a fourth apart, or an octave below a
  // note over another string ringing a semitone above that.
  bool has_low_partials(double lag) const noexcept {
    const double bin = static_cast<double>(fft_->size()) / lag;
    const double resolution =
        2.0 * static_cast<double>(fft_->size()) / static_cast<double>(window_size);
    const auto share = [&](double partial) {
      const double reach = std::max(0.03 * partial * bin, resolution);
      const auto first = static_cast<std::size_t>(std::max(1.0, std::ceil(partial * bin - reach)));
      const auto last = std::min(static_cast<std::size_t>(partial * bin + reach), real_.size() - 1);
      double power = 0.0;
      for (std::size_t k = first; k <= last; ++k) {
        power += static_cast<double>(real_[k]);
      }
      return power / total_power_;
    };
    return share(1.0) >= minimum_low_partial_share ||
           (share(2.0) >= minimum_low_partial_share && share(3.0) >= minimum_upper_partial_share);
  }

  // For a common period of notes sounding together, the strongest NSDF peak at a whole fraction
  // of it that belongs to a single note, or 0 when there is none.
  std::size_t shared_period_note(std::size_t lag) const noexcept {
    std::size_t best = 0;
    for (std::size_t ratio = 2; ratio <= maximum_shared_period_ratio; ++ratio) {
      const double target = static_cast<double>(lag) / static_cast<double>(ratio);
      const auto reach = static_cast<std::size_t>(std::max(2.0, std::ceil(0.03 * target)));
      const auto centre = static_cast<std::size_t>(std::round(target));
      if (centre <= reach + 1) {
        break;
      }
      std::size_t peak = centre - reach;
      for (std::size_t index = centre - reach; index <= centre + reach; ++index) {
        if (nsdf_[index] > nsdf_[peak]) {
          peak = index;
        }
      }
      if (nsdf_[peak] > 0.0 && nsdf_[peak] >= nsdf_[peak - 1] && nsdf_[peak] >= nsdf_[peak + 1] &&
          (best == 0 || nsdf_[peak] > nsdf_[best]) && has_low_partials(interpolate(peak).lag)) {
        best = peak;
      }
    }
    return best;
  }

  double refinement_target() const noexcept {
    return std::min(refinement_lag, 0.8 * static_cast<double>(maximum_lag_));
  }

  // Re-measures `period` at the NSDF peak a whole number of periods away that is nearest to
  // refinement_lag, which divides the interpolation error by the number of periods. Returns
  // `period` when that peak is missing.
  double refine(double period) const noexcept {
    const double periods = std::max(1.0, std::floor(refinement_target() / period));
    const auto expected = static_cast<std::size_t>(std::round(periods * period));
    const auto reach = static_cast<std::size_t>(std::max(2.0, std::ceil(period * 0.25)));
    const std::size_t first = expected - std::min(expected - 1, reach);
    const std::size_t last = std::min(expected + reach, maximum_lag_ - 1);
    if (expected < first || expected > last) {
      return period;
    }
    std::size_t best = expected;
    for (std::size_t index = first; index <= last; ++index) {
      if (nsdf_[index] > nsdf_[best]) {
        best = index;
      }
    }
    if (!(nsdf_[best] >= nsdf_[best - 1]) || !(nsdf_[best] >= nsdf_[best + 1])) {
      return period;
    }
    return interpolate(best).lag / periods;
  }

  // The NSDF peak of a periodic signal weights every partial by its power times its harmonic
  // number squared, so stiff strings, whose upper partials run sharp, read sharp of their
  // fundamental. This measures the fundamental alone from its phase at three evenly spaced
  // phase_window_size spans covering the window, each tapered by a four-term Blackman-Harris
  // window whose sidelobes keep the second partial out even for the lowest notes. `estimate` only
  // has to be close enough to resolve whole cycles. Returns `estimate` when the fundamental holds
  // too little of the window's power, when the two half-span phase advances disagree (another
  // tone close to the fundamental, such as a neighbouring string still ringing, beats with it) or
  // when the correction is implausibly large.
  double fundamental_frequency(double estimate, double energy) const noexcept {
    const double step = 2.0 * std::numbers::pi * estimate / analysis_rate_;
    const double step_cos = std::cos(step);
    const double step_sin = std::sin(step);
    const std::size_t span = window_size - phase_window_size;
    const std::size_t half = span / 2;
    std::array<double, 3> real{};
    std::array<double, 3> imaginary{};
    double cosine = 1.0;
    double sine = 0.0;
    for (std::size_t n = 0; n < window_size; ++n) {
      const double sample_cos = static_cast<double>(window_[n]) * cosine;
      const double sample_sin = static_cast<double>(window_[n]) * sine;
      for (std::size_t part = 0; part < real.size(); ++part) {
        const std::size_t offset = n - part * half;
        if (n >= part * half && offset < phase_window_size) {
          real[part] += taper_[offset] * sample_cos;
          imaginary[part] -= taper_[offset] * sample_sin;
        }
      }
      const double next = cosine * step_cos - sine * step_sin;
      sine = sine * step_cos + cosine * step_sin;
      cosine = next;
    }
    std::array<std::complex<double>, 3> phase{};
    for (std::size_t part = 0; part < phase.size(); ++part) {
      phase[part] = {real[part], imaginary[part]};
    }
    const double taper_sum = 0.35875 * static_cast<double>(phase_window_size);
    const double amplitude = (std::abs(phase[0]) + std::abs(phase[2])) / taper_sum;
    const double share = 0.5 * amplitude * amplitude * static_cast<double>(window_size) / energy;
    if (!(share >= minimum_fundamental_share)) {
      return estimate;
    }
    const auto advance = [&](std::size_t from, std::size_t to, std::size_t samples) {
      return estimate + std::arg(phase[to] * std::conj(phase[from])) * analysis_rate_ /
                            (2.0 * std::numbers::pi * static_cast<double>(samples));
    };
    const double first = advance(0, 1, half);
    const double second = advance(1, 2, half);
    if (!(std::abs(1200.0 * std::log2(first / second)) <= maximum_phase_disagreement_cents)) {
      return estimate;
    }
    const double measured = advance(0, 2, span);
    if (!(std::abs(1200.0 * std::log2(measured / estimate)) <=
          maximum_fundamental_correction_cents)) {
      return estimate;
    }
    return measured;
  }

  static constexpr double minimum_energy = 1e-20;

  BiquadCascade<4> lowpass_;
  Biquad highpass_;
  std::optional<RealFft> fft_;
  std::vector<float> ring_;
  std::vector<float> window_;
  std::vector<float> buffer_;
  std::vector<float> real_;
  std::vector<float> imaginary_;
  std::vector<double> taper_;
  std::vector<double> nsdf_;
  double sample_rate_ = 0.0;
  double analysis_rate_ = 0.0;
  std::size_t decimation_ = 1;
  std::size_t hop_ = 1;
  std::size_t maximum_lag_ = 0;
  std::size_t write_ = 0;
  std::size_t phase_ = 0;
  std::size_t since_frame_ = 0;
  double total_power_ = 0.0;
  PitchFrame frame_;
};

// Levels are the linear RMS in PitchFrame::level; the gate opens at open_level_db and closes below
// close_level_db. A reading needs minimum_estimates accepted frames.
class PitchStabilizer {
public:
  static constexpr double open_level_db = -50.0;
  static constexpr double close_level_db = -58.0;
  static constexpr double minimum_clarity = 0.8;
  static constexpr std::size_t median_frames = 5;
  static constexpr std::size_t minimum_estimates = 3;
  static constexpr double note_change_cents = 70.0;
  static constexpr double same_note_cents = 50.0;
  static constexpr std::size_t note_change_frames = 3;
  static constexpr double smoothing_seconds = 0.08;
  static constexpr double hold_seconds = 0.3;

  // frame_seconds is the stream time between update() calls.
  void prepare(double frame_seconds) {
    if (!std::isfinite(frame_seconds) || frame_seconds <= 0.0 || frame_seconds > 1.0) {
      throw std::invalid_argument("Pitch frame period must be within (0, 1] seconds");
    }
    smoothing_ = 1.0 - std::exp(-frame_seconds / smoothing_seconds);
    hold_frames_ = static_cast<std::size_t>(std::round(hold_seconds / frame_seconds));
    reset();
  }

  void reset() noexcept {
    gate_open_ = false;
    clear();
  }

  void update(const PitchFrame &frame) noexcept {
    const double level = static_cast<double>(frame.level);
    gate_open_ = level >= decibels_to_gain(gate_open_ ? close_level_db : open_level_db);
    if (!gate_open_ || !(frame.frequency > 0.0f) || !(frame.clarity >= minimum_clarity)) {
      if (estimates_ > 0 && ++missed_frames_ > hold_frames_) {
        clear();
      }
      return;
    }
    missed_frames_ = 0;
    const double estimate = 1200.0 * std::log2(static_cast<double>(frame.frequency) / 440.0);
    if (run_frames_ > 0 && std::abs(estimate - run_start_) <= same_note_cents) {
      ++run_frames_;
    } else {
      run_start_ = estimate;
      run_frames_ = 1;
    }
    history_[next_] = estimate;
    next_ = (next_ + 1) % median_frames;
    estimates_ = std::min(estimates_ + 1, median_frames);
    if (estimates_ < minimum_estimates) {
      return;
    }
    const double median = median_cents();
    if (!reading_) {
      reading_ = median;
      return;
    }
    if (std::abs(median - *reading_) <= note_change_cents) {
      *reading_ += smoothing_ * (median - *reading_);
    } else if (run_frames_ >= note_change_frames &&
               std::abs(median - run_start_) <= same_note_cents) {
      reading_ = median;
    }
  }

  [[nodiscard]] std::optional<float> frequency() const noexcept {
    if (!reading_) {
      return std::nullopt;
    }
    return static_cast<float>(440.0 * std::exp2(*reading_ / 1200.0));
  }

private:
  void clear() noexcept {
    estimates_ = 0;
    next_ = 0;
    missed_frames_ = 0;
    run_frames_ = 0;
    reading_.reset();
  }

  double median_cents() const noexcept {
    std::array<double, median_frames> sorted{};
    std::copy_n(history_.begin(), estimates_, sorted.begin());
    const auto middle = sorted.begin() + static_cast<std::ptrdiff_t>(estimates_ / 2);
    std::nth_element(sorted.begin(), middle,
                     sorted.begin() + static_cast<std::ptrdiff_t>(estimates_));
    return *middle;
  }

  std::array<double, median_frames> history_{};
  std::size_t estimates_ = 0;
  std::size_t next_ = 0;
  std::size_t missed_frames_ = 0;
  std::size_t hold_frames_ = 15;
  double smoothing_ = 0.2;
  std::size_t run_frames_ = 0;
  double run_start_ = 0.0;
  std::optional<double> reading_;
  bool gate_open_ = false;
};

class Tuner {
public:
  void prepare(double sample_rate) {
    PitchDetector detector;
    detector.prepare(sample_rate);
    stabilizer_.prepare(detector.frame_seconds());
    detector_ = std::move(detector);
    level_ = 0.0f;
  }

  void reset() {
    detector_.reset();
    stabilizer_.reset();
    level_ = 0.0f;
  }

  void push(std::span<const float> samples) {
    if (!detector_.prepared()) {
      return;
    }
    for (const float sample : samples) {
      if (detector_.process(sample)) {
        stabilizer_.update(detector_.frame());
        level_ = detector_.frame().level;
      }
    }
  }

  [[nodiscard]] std::optional<float> frequency() const { return stabilizer_.frequency(); }
  [[nodiscard]] float level() const { return level_; }

private:
  PitchDetector detector_;
  PitchStabilizer stabilizer_;
  float level_ = 0.0f;
};

}

#endif
