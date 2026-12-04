#include "allocation_counter.hpp"

#include <cstddef>
#include <cstdlib>
#include <new>

namespace test_support {

std::atomic<bool> counting_allocations{false};
std::atomic<uint64_t> allocation_count{0};
std::atomic<uint64_t> deallocation_count{0};

}

namespace {

void count_deallocation(void *memory) noexcept {
  if (memory != nullptr && test_support::counting_allocations.load(std::memory_order_relaxed)) {
    test_support::deallocation_count.fetch_add(1, std::memory_order_relaxed);
  }
}

}

void *operator new(std::size_t size) {
  if (test_support::counting_allocations.load(std::memory_order_relaxed)) {
    test_support::allocation_count.fetch_add(1, std::memory_order_relaxed);
  }
  if (void *memory = std::malloc(size == 0 ? 1 : size)) {
    return memory;
  }
  throw std::bad_alloc();
}

void *operator new[](std::size_t size) { return operator new(size); }

void operator delete(void *memory) noexcept {
  count_deallocation(memory);
  std::free(memory);
}

void operator delete[](void *memory) noexcept {
  count_deallocation(memory);
  std::free(memory);
}

void operator delete(void *memory, std::size_t) noexcept {
  count_deallocation(memory);
  std::free(memory);
}

void operator delete[](void *memory, std::size_t) noexcept {
  count_deallocation(memory);
  std::free(memory);
}
