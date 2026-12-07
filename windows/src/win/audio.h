// The Windows volume mixer: output devices and the apps playing on them.
//
// One thread owns every audio interface. It polls instead of registering callbacks, which
// keeps the code small and can't deadlock inside the audio service; the polling stops
// completely when nobody is looking at the mixer.
#pragma once

#include <atomic>
#include <functional>
#include <memory>
#include <mutex>
#include <optional>
#include <string>
#include <thread>
#include <utility>
#include <vector>

#include "../core/bytes.h"

namespace hl {

struct AudioDevice {
    std::string id;
    std::string name;
    float volume = 0;
    bool muted = false;
    bool is_default = false;
};

/// One app on one device. Every audio session of the same program is treated as one.
struct AudioSession {
    std::string id;
    std::string dev;
    std::string name;
    uint32_t pid = 0;
    float volume = 0;
    bool muted = false;
    bool system_sounds = false;
    bool active = false;
    std::shared_ptr<const Bytes> icon;  // PNG, or null
};

struct AudioSnapshot {
    uint64_t revision = 0;
    std::vector<AudioDevice> devices;
    std::vector<AudioSession> sessions;

    const AudioDevice* device(const std::string& id) const;
    const AudioSession* session(const std::string& id) const;
};

struct AudioLevels {
    std::vector<std::pair<std::string, float>> devices, sessions;
};

class AudioEngine {
public:
    AudioEngine();
    ~AudioEngine();

    void start(std::function<void()> on_change);
    void stop();
    /// `state`: someone is looking at the mixer. `levels`: they also want the meters.
    void set_demand(bool state, bool levels);

    std::shared_ptr<const AudioSnapshot> snapshot() const;
    AudioLevels levels() const;

    void set_session(const std::string& id, std::optional<float> volume, std::optional<bool> muted);
    void set_device(const std::string& id, std::optional<float> volume, std::optional<bool> muted,
                    bool make_default);
    /// Mutes the default output, or unmutes it. Works while nobody is looking at the mixer.
    void toggle_default_mute();

private:
    struct Impl;
    std::unique_ptr<Impl> impl_;
};

}  // namespace hl
