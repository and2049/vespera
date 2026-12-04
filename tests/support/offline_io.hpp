#ifndef VESPERA_TESTS_SUPPORT_OFFLINE_IO_HPP
#define VESPERA_TESTS_SUPPORT_OFFLINE_IO_HPP

#include "offline_render.hpp"
#include "wav_file.hpp"

#include "check.hpp"

#include <algorithm>
#include <array>
#include <cstddef>
#include <cstdint>
#include <filesystem>
#include <vector>

namespace test_support {

using Channels = std::vector<std::vector<float>>;

// Every frame of a mono or stereo WAV file, with its format.
inline Channels read_wav(const std::filesystem::path &path, vespera::WavFormat &format) {
  vespera::WavReader reader(path);
  format = reader.format();
  Channels result(format.channels, std::vector<float>(format.frames));
  std::array<float *, 2> planes{result[0].data(), result.back().data()};
  check(reader.read(planes.data(), format.frames) == format.frames);
  return result;
}

// A stream that reads `input` from its start and appends every written block to the channels
// of `output`. Both must outlive the stream.
inline vespera::OfflineStream channel_stream(const Channels &input, Channels &output) {
  vespera::OfflineStream stream;
  stream.read = [&input, position = std::size_t{0}](float *const *channels,
                                                    uint64_t frames) mutable {
    const auto count = std::min<uint64_t>(frames, input[0].size() - position);
    for (std::size_t c = 0; c < input.size(); ++c) {
      std::copy_n(input[c].begin() + static_cast<std::ptrdiff_t>(position), count, channels[c]);
    }
    position += count;
    return count;
  };
  stream.write = [&output](const float *const *channels, uint64_t frames) {
    for (std::size_t c = 0; c < output.size(); ++c) {
      output[c].insert(output[c].end(), channels[c], channels[c] + frames);
    }
  };
  return stream;
}

}

#endif
