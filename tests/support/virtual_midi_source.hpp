#ifndef VESPERA_TESTS_SUPPORT_VIRTUAL_MIDI_SOURCE_HPP
#define VESPERA_TESTS_SUPPORT_VIRTUAL_MIDI_SOURCE_HPP

#ifdef __APPLE__

#include "check.hpp"

#include <CoreMIDI/CoreMIDI.h>
#include <mach/mach_time.h>

#include <cstddef>
#include <cstdint>
#include <stdexcept>
#include <string>
#include <vector>

namespace test_support {

// A CoreMIDI client publishing one virtual source, identified to the bridge by `id`.
struct VirtualMidiSource {
  MIDIClientRef client = 0;
  MIDIEndpointRef source = 0;
  SInt32 id = 0;

  // A refused first client creation (OSStatus -304) has been seen to persist for the rest of the
  // process, so failing is reported with its status rather than retried.
  VirtualMidiSource(CFStringRef client_name, CFStringRef source_name) {
    const auto status = MIDIClientCreate(client_name, nullptr, nullptr, &client);
    if (status != noErr) {
      throw std::runtime_error("MIDIClientCreate failed with OSStatus " +
                               std::to_string(static_cast<int>(status)));
    }
    if (MIDISourceCreate(client, source_name, &source) != noErr ||
        MIDIObjectGetIntegerProperty(source, kMIDIPropertyUniqueID, &id) != noErr) {
      if (source) {
        MIDIEndpointDispose(source);
      }
      MIDIClientDispose(client);
      throw std::runtime_error("could not create virtual MIDI source");
    }
  }

  ~VirtualMidiSource() {
    MIDIEndpointDispose(source);
    MIDIClientDispose(client);
  }

  VirtualMidiSource(const VirtualMidiSource &) = delete;
  VirtualMidiSource &operator=(const VirtualMidiSource &) = delete;

  void send(const std::vector<uint8_t> &bytes) const {
    std::vector<std::byte> storage(bytes.size() + 1024);
    auto *packets = reinterpret_cast<MIDIPacketList *>(storage.data());
    check(MIDIPacketListAdd(packets, storage.size(), MIDIPacketListInit(packets),
                            mach_absolute_time(), bytes.size(), bytes.data()) != nullptr);
    check(MIDIReceived(source, packets) == noErr);
  }
};

}

#endif

#endif
