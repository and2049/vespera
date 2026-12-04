#ifndef VESPERA_TESTS_SUPPORT_GRAPH_BUFFERS_HPP
#define VESPERA_TESTS_SUPPORT_GRAPH_BUFFERS_HPP

#include <vespera/runtime.hpp>

#include <cstdint>
#include <vector>

namespace test_support {

struct GraphBuffers {
  GraphBuffers(uint32_t channels, uint32_t frames)
      : input(channels, std::vector<float>(frames)), output(channels, std::vector<float>(frames)) {
    for (uint32_t c = 0; c < channels; ++c) {
      in_ptrs.push_back(input[c].data());
      out_ptrs.push_back(output[c].data());
    }
  }

  vespera::Block block(uint32_t frames, uint64_t position = 0, uint32_t flags = 0) const {
    return vespera::Block{in_ptrs.data(), out_ptrs.data(), static_cast<uint32_t>(in_ptrs.size()),
                          frames,         position,        flags};
  }

  std::vector<std::vector<float>> input;
  std::vector<std::vector<float>> output;
  std::vector<const float *> in_ptrs;
  std::vector<float *> out_ptrs;
};

}

#endif
