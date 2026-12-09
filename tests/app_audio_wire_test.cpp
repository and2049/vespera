#include "app_audio_client.hpp"

#include <filesystem>
#include <fstream>

using Json = nlohmann::json;

namespace {
void check(bool condition, const std::string &message) {
  if (!condition) {
    throw std::runtime_error(message);
  }
}

// The reply to a request, with the error text when it was refused.
std::optional<std::string> refusal(const vs_app_audio_api *api, void *instance,
                                   const Json &request) {
  const auto reply = Json::parse(api->request(instance, request.dump().c_str()));
  if (reply.at("ok").get<bool>()) {
    return std::nullopt;
  }
  return reply.at("error").get<std::string>();
}
} // namespace

// Every request the app sends is kept as a fixture beside the app's tests. The bridge must know
// each one's operation and fields, and must find every field it reads in the form it expects.
int main() {
  try {
    const auto *api = vespera_app_audio_entry(1);
    check(api != nullptr, "bridge entry point is missing");
    size_t count = 0;
    bool tuner_accepted = false;
    for (const auto &entry : std::filesystem::directory_iterator(VESPERA_BRIDGE_FIXTURES)) {
      if (entry.path().extension() != ".json") {
        continue;
      }
      ++count;
      const auto name = entry.path().filename().string();
      std::ifstream file(entry.path());
      const auto request = Json::parse(file);
      void *instance = api->create();
      check(instance != nullptr, "bridge could not be created");
      const auto error = refusal(api, instance, request);
      api->destroy(instance);
      if (!error) {
        tuner_accepted = tuner_accepted || name == "tuner.json";
        continue;
      }
      check(*error != "Unknown audio operation", name + ": " + *error);
      check(error->find("has unknown field") == std::string::npos, name + ": " + *error);
      check(!error->starts_with("[json.exception"), name + ": " + *error);
    }
    check(count >= 21, "bridge fixtures are missing");
    check(tuner_accepted, "the tuner fixture is missing or was refused");

    void *instance = api->create();
    check(refusal(api, instance, {{"op", "status"}, {"extra", 1}}) ==
              "Audio operation status has unknown field extra",
          "an unknown field was accepted");
    check(!refusal(api, instance, {{"op", "status"}}), "status was refused");
    api->destroy(instance);
    return 0;
  } catch (const std::exception &error) {
    std::fprintf(stderr, "%s\n", error.what());
    return 1;
  }
}
