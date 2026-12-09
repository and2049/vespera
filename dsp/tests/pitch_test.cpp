#include <vespera/dsp/pitch.hpp>

#include "allocation_counter.hpp"
#include "support.hpp"

#include <algorithm>
#include <cmath>
#include <complex>
#include <cstddef>
#include <cstdint>
#include <limits>
#include <numbers>
#include <optional>
#include <span>
#include <vector>

namespace {

using namespace test_support;
using vespera::dsp::PitchDetector;
using vespera::dsp::PitchFrame;
using vespera::dsp::PitchStabilizer;
using vespera::dsp::Tuner;

constexpr double notes[] = {30.87, 41.20,  46.25,  82.41,  110.0, 146.83,
                            196.0, 246.94, 329.63, 659.26, 1200.0};

double cents(double frequency, double reference) {
  return 1200.0 * std::log2(frequency / reference);
}

std::size_t frames(double rate, double seconds) {
  return static_cast<std::size_t>(std::round(rate * seconds));
}

struct Pluck {
  double frequency = 110.0;
  double seconds = 1.5;
  double amplitude = 0.3;
  double decay_seconds = 2.0;
  double inharmonicity = 0.0;
  double fundamental_gain = 1.0;
  double attack_noise = 0.0;
  std::uint32_t seed = 1;
};

// Frequency of partial k of a stiff string whose ideal fundamental is f.
double partial(const Pluck &pluck, int k) {
  return k * pluck.frequency * std::sqrt(1.0 + pluck.inharmonicity * k * k);
}

// Twenty partials falling as 1/k, upper ones decaying faster, with an optional burst of white
// noise over the first 30 ms.
std::vector<float> pluck(double rate, const Pluck &pluck) {
  std::vector<double> mix(frames(rate, pluck.seconds), 0.0);
  for (int k = 1; k <= 20; ++k) {
    const double frequency = partial(pluck, k);
    if (frequency > 0.45 * rate) {
      break;
    }
    const double amplitude = pluck.amplitude / k * (k == 1 ? pluck.fundamental_gain : 1.0);
    const double decay = pluck.decay_seconds / (1.0 + 0.3 * k);
    const std::complex<double> step =
        std::polar(std::exp(-1.0 / (decay * rate)), 2.0 * std::numbers::pi * frequency / rate);
    std::complex<double> phasor = std::polar(amplitude, static_cast<double>(k));
    for (double &sample : mix) {
      sample += phasor.imag();
      phasor *= step;
    }
  }
  if (pluck.attack_noise > 0.0) {
    const std::vector<double> burst = noise(frames(rate, 0.03), pluck.seed, pluck.attack_noise);
    for (std::size_t i = 0; i < burst.size() && i < mix.size(); ++i) {
      mix[i] += burst[i];
    }
  }
  return {mix.begin(), mix.end()};
}

std::vector<float> tone(double rate, double frequency, double seconds, double amplitude) {
  const std::vector<double> wave = sine(frames(rate, seconds), rate, frequency, amplitude);
  return {wave.begin(), wave.end()};
}

std::vector<float> silence(double rate, double seconds) {
  return std::vector<float>(frames(rate, seconds), 0.0f);
}

std::vector<float> concat(std::vector<float> a, const std::vector<float> &b) {
  a.insert(a.end(), b.begin(), b.end());
  return a;
}

struct Reading {
  std::size_t sample = 0;
  std::optional<float> frequency;
  float level = 0.0f;
};

// Pushes `signal` in chunks of `chunk` samples, also splitting at every multiple of `every`, and
// records the tuner's state at each of those multiples.
std::vector<Reading> trace(Tuner &tuner, std::span<const float> signal, std::size_t every,
                           std::size_t chunk) {
  std::vector<Reading> readings;
  std::size_t position = 0;
  while (position < signal.size()) {
    const std::size_t boundary = (position / every + 1) * every;
    const std::size_t end = std::min({position + chunk, boundary, signal.size()});
    tuner.push(signal.subspan(position, end - position));
    position = end;
    if (position % every == 0) {
      readings.push_back({position, tuner.frequency(), tuner.level()});
    }
  }
  return readings;
}

std::vector<Reading> trace(double rate, std::span<const float> signal) {
  Tuner tuner;
  tuner.prepare(rate);
  return trace(tuner, signal, frames(rate, 0.005), std::size_t{1} << 20);
}

double seconds_at(double rate, const Reading &reading) {
  return static_cast<double>(reading.sample) / rate;
}

// Every reading after `from` seconds is within `tolerance` cents of `truth`, and there is one by
// `by` seconds. Returns the time of the first reading, or infinity.
double expect_tracking(double rate, const std::vector<Reading> &readings, double truth,
                       double tolerance, double by, const char *label) {
  double first = std::numeric_limits<double>::infinity();
  double worst = 0.0;
  for (const Reading &reading : readings) {
    if (!reading.frequency) {
      continue;
    }
    first = std::min(first, seconds_at(rate, reading));
    const double error = cents(*reading.frequency, truth);
    if (std::abs(error) > std::abs(worst)) {
      worst = error;
    }
  }
  if (!(std::abs(worst) <= tolerance) || !(first <= by)) {
    std::fprintf(stderr, "%s: %s at %.0f Hz, %.2f Hz: first reading %.3f s, worst %+.3f cents\n",
                 current_test, label, rate, truth, first, worst);
    ++failures;
  }
  return first;
}

// 96 kHz shares 48 kHz's analysis rate, so it covers fewer notes to keep the suite fast.
void test_accuracy() {
  constexpr double seconds = 0.5;
  for (const double rate : rates) {
    for (const double note : notes) {
      if (rate > 50000.0 && note != 30.87 && note != 82.41 && note != 329.63 && note != 1200.0) {
        continue;
      }
      expect_tracking(rate, trace(rate, tone(rate, note, seconds, 0.3)), note, 1.0, 0.25, "sine");
      const Pluck plain{.frequency = note, .seconds = seconds};
      expect_tracking(rate, trace(rate, pluck(rate, plain)), note, 1.0, 0.25, "pluck");
      const Pluck weak{.frequency = note, .seconds = seconds, .fundamental_gain = 0.03};
      expect_tracking(rate, trace(rate, pluck(rate, weak)), note, 1.0, 0.25, "weak fundamental");
      const Pluck missing{.frequency = note, .seconds = seconds, .fundamental_gain = 0.0};
      expect_tracking(rate, trace(rate, pluck(rate, missing)), note, 1.0, 0.25,
                      "missing fundamental");
      const Pluck stiff{.frequency = note, .seconds = seconds, .inharmonicity = 1e-4};
      expect_tracking(rate, trace(rate, pluck(rate, stiff)), partial(stiff, 1), 1.0, 0.25,
                      "stiff string");
      const Pluck attack{.frequency = note, .seconds = seconds, .attack_noise = 0.8};
      expect_tracking(rate, trace(rate, pluck(rate, attack)), note, 1.0, 0.3, "noisy attack");
    }
  }
}

// The first reading needs the analysis window to be mostly filled, which takes longer at rates
// below 40 kHz where the stream is not decimated.
void test_other_rates() {
  for (const double rate : {8000.0, 32000.0, 88200.0, 176400.0, 192000.0}) {
    PitchDetector detector;
    detector.prepare(rate);
    const double window =
        static_cast<double>(PitchDetector::window_size) / detector.analysis_rate();
    for (const double note : {30.87, 82.41, 329.63, 1200.0}) {
      const Pluck plain{.frequency = note, .seconds = window + 0.4};
      expect_tracking(rate, trace(rate, pluck(rate, plain)), note, 1.0, window + 0.1, "pluck");
    }
  }
}

void test_rejection() {
  for (const double rate : rates) {
    for (const Reading &reading : trace(rate, silence(rate, 0.5))) {
      CHECK(!reading.frequency && reading.level == 0.0f);
    }
    for (const double amplitude : {0.1, 1.0}) {
      const std::vector<double> hiss = noise(frames(rate, 1.0), 7u, amplitude);
      const std::vector<float> signal(hiss.begin(), hiss.end());
      for (const Reading &reading : trace(rate, signal)) {
        CHECK_MSG(!reading.frequency, "white noise gave a reading");
      }
    }
    for (const double mains : {50.0, 60.0}) {
      for (const double amplitude : {0.001, 0.03}) {
        std::vector<float> hum = tone(rate, mains, 1.0, amplitude);
        const std::vector<float> third = tone(rate, 3.0 * mains, 1.0, amplitude * 0.3);
        for (std::size_t i = 0; i < hum.size(); ++i) {
          hum[i] += third[i];
        }
        const std::vector<Reading> readings = trace(rate, hum);
        if (amplitude < 0.01) {
          for (const Reading &reading : readings) {
            CHECK_MSG(!reading.frequency, "hum at -60 dBFS gave a reading");
          }
        } else {
          expect_tracking(rate, readings, mains, 1.0, 0.3, "loud hum reads as its pitch");
        }
      }
    }
  }
}

// Decimation factors 2 and 4 and both analysis rates are covered by 44.1 and 96 kHz.
constexpr double analysis_rates[] = {44100.0, 96000.0};

void test_long_decay() {
  for (const double rate : analysis_rates) {
    for (const double note : {30.87, 110.0, 659.26}) {
      for (const double gain : {1.0, 0.1}) {
        const Pluck ringing{.frequency = note,
                            .seconds = 3.0,
                            .amplitude = 0.5,
                            .decay_seconds = 0.6,
                            .fundamental_gain = gain,
                            .attack_noise = 0.5};
        const std::vector<Reading> readings =
            trace(rate, concat(pluck(rate, ringing), silence(rate, 0.6)));
        expect_tracking(rate, readings, note, 3.0, 0.3, "long decay");
        CHECK_MSG(!readings.back().frequency, "the reading outlived the note");
      }
    }
  }
}

// A change from one held note to another with no gap, and a pluck over the previous string still
// ringing 10 dB down. Every reading must be close to one of the two notes, and the new one must be
// shown within the bound. Octaves are only changed cleanly: over a ringing lower octave the
// mixture is periodic at the lower note, which is then the right reading. Fundamentals closer than
// the analysis window resolves (about 12 Hz) beat with each other, so a new note that close to a
// ringing one takes longer to settle and then wanders by up to 3 cents.
void test_note_change() {
  constexpr double settle_bound = 0.3;
  constexpr double beating_settle_bound = 0.6;
  const double pairs[][2] = {{110.0, 146.83}, {146.83, 110.0},  {82.41, 164.81}, {164.81, 82.41},
                             {30.87, 41.20},  {329.63, 246.94}, {659.26, 1200.0}};
  for (const double rate : analysis_rates) {
    for (const auto &pair : pairs) {
      for (const bool overlap : {false, true}) {
        if (overlap && std::abs(std::abs(cents(pair[1], pair[0])) - 1200.0) < 5.0) {
          continue;
        }
        const Pluck first{.frequency = pair[0], .seconds = 0.8, .decay_seconds = 4.0};
        const Pluck second{.frequency = pair[1],
                           .seconds = 0.9,
                           .decay_seconds = 4.0,
                           .attack_noise = 0.3,
                           .seed = 3};
        std::vector<float> signal = pluck(rate, first);
        const std::size_t change = signal.size();
        std::vector<float> next = pluck(rate, second);
        if (overlap) {
          const Pluck tail{.frequency = pair[0], .seconds = 1.7, .decay_seconds = 4.0};
          const std::vector<float> both = pluck(rate, tail);
          for (std::size_t i = 0; i < next.size(); ++i) {
            next[i] = 0.7f * next[i] + 0.3f * both[change + i];
          }
        }
        signal = concat(signal, next);
        const std::vector<Reading> readings = trace(rate, signal);
        const bool beating = overlap && std::abs(pair[1] - pair[0]) < 12.0;
        const double tolerance = beating ? 3.0 : 1.0;
        double settled = std::numeric_limits<double>::infinity();
        bool stray = false;
        for (const Reading &reading : readings) {
          if (!reading.frequency) {
            continue;
          }
          const double from_first = std::abs(cents(*reading.frequency, pair[0]));
          const double from_second = std::abs(cents(*reading.frequency, pair[1]));
          stray = stray || (from_first > 3.0 && from_second > 3.0);
          if (reading.sample >= change && from_second <= tolerance && settled > 1e9) {
            settled = static_cast<double>(reading.sample - change) / rate;
          }
          if (reading.sample >= change && settled < 1e9 && from_second > 3.0) {
            stray = true;
          }
        }
        if (stray || !(settled <= (beating ? beating_settle_bound : settle_bound))) {
          std::fprintf(stderr, "%s: %.2f -> %.2f Hz at %.0f Hz%s: settled %.3f s, stray %d\n",
                       current_test, pair[0], pair[1], rate, overlap ? " over ringing" : "",
                       settled, stray);
          ++failures;
        }
      }
    }
  }
}

void test_hold_and_clear() {
  for (const double rate : rates) {
    const std::vector<float> signal = concat(tone(rate, 196.0, 1.0, 0.3), silence(rate, 1.5));
    const std::vector<Reading> readings = trace(rate, signal);
    double cleared = std::numeric_limits<double>::infinity();
    for (const Reading &reading : readings) {
      const double t = seconds_at(rate, reading) - 1.0;
      if (t > 0.0 && t <= PitchStabilizer::hold_seconds) {
        CHECK(reading.frequency && std::abs(cents(*reading.frequency, 196.0)) <= 1.0);
      }
      if (t > 0.0 && !reading.frequency && cleared > 1e9) {
        cleared = t;
      }
      if (cleared < 1e9 && t > cleared) {
        CHECK(!reading.frequency);
      }
    }
    CHECK(cleared > PitchStabilizer::hold_seconds && cleared <= 0.5);
    CHECK(readings.back().level == 0.0f);
  }
}

void test_chunk_independence() {
  for (const double rate : rates) {
    std::vector<float> signal =
        pluck(rate, {.frequency = 82.41, .seconds = 1.0, .attack_noise = 0.5});
    signal = concat(signal, pluck(rate, {.frequency = 110.0, .seconds = 1.0}));
    signal = concat(signal, silence(rate, 0.6));
    const std::size_t every = frames(rate, 0.005);
    std::vector<Reading> reference;
    for (const std::size_t chunk :
         {std::size_t{1}, std::size_t{64}, std::size_t{480}, std::size_t{4096}}) {
      Tuner tuner;
      tuner.prepare(rate);
      const std::vector<Reading> readings = trace(tuner, signal, every, chunk);
      if (reference.empty()) {
        reference = readings;
        continue;
      }
      CHECK(readings.size() == reference.size());
      std::size_t mismatches = 0;
      for (std::size_t i = 0; i < readings.size() && i < reference.size(); ++i) {
        const bool same = readings[i].frequency.has_value() == reference[i].frequency.has_value() &&
                          (!readings[i].frequency ||
                           same_bits(*readings[i].frequency, *reference[i].frequency)) &&
                          same_bits(readings[i].level, reference[i].level);
        mismatches += same ? 0 : 1;
      }
      CHECK(mismatches == 0);
    }
  }
}

void test_no_allocation() {
  for (const double rate : rates) {
    std::vector<float> signal = pluck(rate, {.frequency = 30.87, .attack_noise = 0.5});
    signal = concat(signal, pluck(rate, {.frequency = 1200.0, .seconds = 0.5}));
    signal = concat(signal, silence(rate, 0.6));
    signal[100] = std::numeric_limits<float>::quiet_NaN();
    Tuner tuner;
    tuner.prepare(rate);
    allocation_count = 0;
    deallocation_count = 0;
    counting_allocations = true;
    std::size_t readings = 0;
    for (const std::size_t chunk : {std::size_t{1}, std::size_t{480}, std::size_t{4096}}) {
      for (std::size_t position = 0; position < signal.size(); position += chunk) {
        const std::size_t count = std::min(chunk, signal.size() - position);
        tuner.push(std::span<const float>(signal).subspan(position, count));
        readings += tuner.frequency() ? 1 : 0;
        static_cast<void>(tuner.level());
      }
      tuner.reset();
    }
    counting_allocations = false;
    CHECK(allocation_count == 0 && deallocation_count == 0);
    CHECK(readings > 0);
  }
}

void test_non_finite() {
  constexpr float specials[] = {std::numeric_limits<float>::quiet_NaN(),
                                std::numeric_limits<float>::infinity(),
                                -std::numeric_limits<float>::infinity()};
  for (const double rate : rates) {
    for (const float special : specials) {
      std::vector<float> signal = tone(rate, 110.0, 2.0, 0.3);
      for (std::size_t i = frames(rate, 0.8); i < frames(rate, 0.81); ++i) {
        signal[i] = special;
      }
      signal[frames(rate, 0.5)] = special;
      const std::vector<Reading> readings = trace(rate, signal);
      for (const Reading &reading : readings) {
        CHECK(std::isfinite(reading.level));
        CHECK(!reading.frequency || std::isfinite(*reading.frequency));
      }
      CHECK(readings.back().frequency && std::abs(cents(*readings.back().frequency, 110.0)) <= 1.0);

      const std::vector<float> only(frames(rate, 1.0), special);
      for (const Reading &reading : trace(rate, only)) {
        CHECK(!reading.frequency && reading.level == 0.0f);
      }
    }
  }
}

void test_lifecycle() {
  Tuner idle;
  const std::vector<float> note = tone(48000.0, 110.0, 1.0, 0.3);
  idle.push(note);
  CHECK(!idle.frequency() && idle.level() == 0.0f);

  Tuner tuner;
  CHECK(throws_invalid([&] { tuner.prepare(0.0); }));
  CHECK(throws_invalid([&] { tuner.prepare(qnan); }));
  tuner.prepare(44100.0);
  tuner.push(tone(44100.0, 220.0, 1.0, 0.3));
  CHECK(tuner.frequency() && std::abs(cents(*tuner.frequency(), 220.0)) <= 1.0);
  CHECK(throws_invalid([&] { tuner.prepare(1e9); }));
  CHECK(tuner.frequency() && std::abs(cents(*tuner.frequency(), 220.0)) <= 1.0);
  tuner.reset();
  CHECK(!tuner.frequency() && tuner.level() == 0.0f);

  tuner.prepare(96000.0);
  const std::vector<float> high = tone(96000.0, 110.0, 1.0, 0.3);
  const std::vector<Reading> reused = trace(tuner, high, 480, 1024);
  Tuner fresh;
  fresh.prepare(96000.0);
  const std::vector<Reading> expected = trace(fresh, high, 480, 1024);
  CHECK(reused.size() == expected.size());
  for (std::size_t i = 0; i < reused.size() && i < expected.size(); ++i) {
    CHECK(reused[i].frequency == expected[i].frequency && reused[i].level == expected[i].level);
  }

  PitchDetector detector;
  detector.prepare(48000.0);
  CHECK(detector.decimation() == 2 && detector.analysis_rate() == 24000.0);
  CHECK(detector.frame_samples() == 960);
  for (const auto &[rate, factor] :
       {std::pair{44100.0, 2u}, std::pair{88200.0, 4u}, std::pair{96000.0, 4u},
        std::pair{176400.0, 8u}, std::pair{192000.0, 9u}, std::pair{32000.0, 1u}}) {
    detector.prepare(rate);
    CHECK(detector.decimation() == factor);
  }
}

PitchFrame frame(double frequency, double level = 0.1, double clarity = 0.99) {
  return {static_cast<float>(level), static_cast<float>(frequency), static_cast<float>(clarity)};
}

void test_stabilizer() {
  constexpr double hop = 0.02;
  const double alpha = 1.0 - std::exp(-hop / PitchStabilizer::smoothing_seconds);
  PitchStabilizer stabilizer;
  stabilizer.prepare(hop);
  CHECK(throws_invalid([&] { stabilizer.prepare(0.0); }));

  stabilizer.update(frame(110.0));
  stabilizer.update(frame(110.0));
  CHECK(!stabilizer.frequency());
  stabilizer.update(frame(110.0));
  CHECK(stabilizer.frequency() && near(*stabilizer.frequency(), 110.0, 1e-4));

  stabilizer.update(frame(220.0));
  stabilizer.update(frame(55.0));
  stabilizer.update(frame(220.0));
  CHECK(near(*stabilizer.frequency(), 110.0, 1e-4));

  stabilizer.update(frame(110.0 * std::exp2(20.0 / 1200.0)));
  stabilizer.update(frame(110.0 * std::exp2(20.0 / 1200.0)));
  stabilizer.update(frame(110.0 * std::exp2(20.0 / 1200.0)));
  CHECK_NEAR(cents(*stabilizer.frequency(), 110.0), 20.0 * (1.0 - std::pow(1.0 - alpha, 3.0)),
             1e-3);

  stabilizer.reset();
  for (int i = 0; i < 5; ++i) {
    stabilizer.update(frame(110.0));
  }
  const double next = 110.0 * std::exp2(100.0 / 1200.0);
  for (std::size_t i = 0; i + 1 < PitchStabilizer::note_change_frames; ++i) {
    stabilizer.update(frame(next));
    CHECK(near(*stabilizer.frequency(), 110.0, 1e-4));
  }
  stabilizer.update(frame(next));
  CHECK(near(*stabilizer.frequency(), next, 1e-3));

  stabilizer.reset();
  for (int i = 0; i < 5; ++i) {
    stabilizer.update(frame(110.0));
  }
  for (const double estimate : {150.0, 150.0, 220.0, 150.0, 220.0}) {
    stabilizer.update(frame(estimate));
    CHECK(near(*stabilizer.frequency(), 110.0, 1e-4));
  }

  stabilizer.reset();
  for (int i = 0; i < 5; ++i) {
    stabilizer.update(frame(110.0, vespera::dsp::decibels_to_gain(-51.0)));
  }
  CHECK(!stabilizer.frequency());
  for (int i = 0; i < 3; ++i) {
    stabilizer.update(frame(110.0, vespera::dsp::decibels_to_gain(-49.0)));
  }
  CHECK(stabilizer.frequency());
  for (int i = 0; i < 30; ++i) {
    stabilizer.update(frame(110.0, vespera::dsp::decibels_to_gain(-57.0)));
  }
  CHECK(stabilizer.frequency());
  const std::size_t hold =
      static_cast<std::size_t>(std::round(PitchStabilizer::hold_seconds / hop));
  for (std::size_t i = 0; i < hold; ++i) {
    stabilizer.update(frame(110.0, vespera::dsp::decibels_to_gain(-59.0)));
    CHECK(stabilizer.frequency());
  }
  stabilizer.update(frame(110.0, vespera::dsp::decibels_to_gain(-57.0)));
  CHECK(!stabilizer.frequency());

  for (int i = 0; i < 5; ++i) {
    stabilizer.update(frame(110.0, 0.1, PitchStabilizer::minimum_clarity - 0.01));
    stabilizer.update(frame(0.0, 0.1, 0.0));
  }
  CHECK(!stabilizer.frequency());
}

}

int main() {
  run("accuracy", test_accuracy);
  run("other rates", test_other_rates);
  run("rejection", test_rejection);
  run("long decay", test_long_decay);
  run("note change", test_note_change);
  run("hold and clear", test_hold_and_clear);
  run("chunk independence", test_chunk_independence);
  run("no allocation", test_no_allocation);
  run("non-finite", test_non_finite);
  run("lifecycle", test_lifecycle);
  run("stabilizer", test_stabilizer);
  return finish("pitch");
}
