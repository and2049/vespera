#ifndef VESPERA_TESTS_SUPPORT_ALLOCATION_COUNTER_HPP
#define VESPERA_TESTS_SUPPORT_ALLOCATION_COUNTER_HPP

#include <atomic>
#include <cstdint>

// Linking allocation_counter.cpp replaces the global operator new and delete. While
// `counting_allocations` is set, they count every allocation and every non-null deallocation.
namespace test_support {

extern std::atomic<bool> counting_allocations;
extern std::atomic<uint64_t> allocation_count;
extern std::atomic<uint64_t> deallocation_count;

}

#endif
