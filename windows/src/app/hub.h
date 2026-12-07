// Ties the pieces together: the samplers, the mixer, the keystore and the network server.
// It decides what needs to run (nothing, unless a window or a Mac is watching) and turns
// snapshots into the messages a Mac receives.
#pragma once

#include <atomic>
#include <functional>
#include <mutex>
#include <string>

#include "../win/audio.h"
#include "../win/keystore.h"
#include "../win/server.h"
#include "../win/sonar.h"
#include "../win/stats.h"

namespace hl {

struct Settings {
    bool close_to_tray = true;
    bool compact_others = true;  // "Other outputs" folded away on the Mixer page
    bool hotkey = false;         // Ctrl+Alt+M opens the tray mixer from anywhere
    // Where the main window was left: left, top, width and height in pixels. No size until
    // the window has been closed once. Kept by `save_window`, not by `save_settings`.
    int window[4] = {};
    bool window_max = false;
};

class Hub final : public LinkSource {
public:
    enum Changed { Stats = 1, Mixer = 2, Link = 4 };

    Hub();
    ~Hub() override;

    /// `notify(Changed)` is called from worker threads; it should only post a message.
    bool start(const ServerOptions& options, std::function<void(int)> notify);
    void stop();

    /// What the app's own windows are showing right now.
    void set_ui_demand(bool mixer, bool stats);

    // The same paths a Mac's `set` takes, for the app's own controls.
    void set_session(const std::string& id, std::optional<float> volume, std::optional<bool> muted);
    void set_device(const std::string& id, std::optional<float> volume, std::optional<bool> muted,
                    bool make_default = false);
    void set_sonar(const std::string& id, std::optional<float> volume, std::optional<bool> muted);
    void set_chat_mix(float value);
    /// Mutes or unmutes the default output (a middle click on the tray icon).
    void toggle_mute();
    /// Tests: every control still moves, but nothing on the PC is changed. Volumes, mutes, the
    /// default output and "Start with Windows" stay as they are, whoever asks.
    static void set_dry_run(bool on);

    Settings settings() const;
    void save_settings(const Settings& settings);
    void save_window(const int rect[4], bool maximized);
    static bool autostart();
    static void set_autostart(bool on);

    KeyStore keys;
    StatsEngine stats;
    AudioEngine audio;
    SonarEngine sonar;
    Server server;

    // LinkSource (network thread)
    std::string info_message() override;
    void command(const proto::SetCommand& command) override;
    void demand_changed(const proto::Subscriptions& any) override;
    uint64_t stats_message(uint64_t seen, std::string& out) override;
    uint64_t procs_message(uint64_t seen, std::string& out) override;
    uint64_t mixer_revision() override;
    std::string audio_message(const std::function<bool(const std::string&)>& wants_icon, bool& more,
                              std::vector<std::string>& listed) override;
    bool levels_message(std::string& out) override;

private:
    void apply_demand();
    void write_settings();  // with `mutex_` held

    std::function<void(int)> notify_;
    std::atomic<bool> ui_mixer_{false}, ui_stats_{false};
    std::atomic<bool> net_stats_{false}, net_procs_{false}, net_audio_{false}, net_levels_{false};
    mutable std::mutex mutex_;
    Settings settings_;
    bool levels_were_silent_ = false;
};

}  // namespace hl
