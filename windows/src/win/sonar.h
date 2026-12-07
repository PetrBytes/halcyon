// SteelSeries Sonar, through the local web API that the GG app runs on this PC.
//
// Only ever talks to 127.0.0.1. Nothing here needs an account or leaves the machine.
#pragma once

#include <atomic>
#include <functional>
#include <memory>
#include <mutex>
#include <optional>
#include <string>
#include <thread>
#include <vector>

namespace hl {

struct SonarChannel {
    std::string id;  // master, game, chatRender, media, aux, chatCapture
    float volume = 0;
    bool muted = false;
};

struct SonarSnapshot {
    uint64_t revision = 0;
    bool running = false;
    std::string mode;  // "classic" or "stream"
    std::vector<SonarChannel> channels;
    std::optional<float> chat_mix;  // -1 (all game) ... 1 (all chat)

    const SonarChannel* channel(const std::string& id) const;
};

class SonarEngine {
public:
    SonarEngine();
    ~SonarEngine();

    void start(std::function<void()> on_change);
    void stop();
    void set_demand(bool wanted);

    std::shared_ptr<const SonarSnapshot> snapshot() const;
    void set_channel(const std::string& id, std::optional<float> volume, std::optional<bool> muted);
    void set_chat_mix(float value);

private:
    struct Impl;
    std::unique_ptr<Impl> impl_;
};

}  // namespace hl
