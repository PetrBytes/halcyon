// Ties the pieces together: the samplers, the mixer, the keystore and the network server.
// It decides what needs to run (nothing, unless a window or a Mac is watching) and turns
// snapshots into the messages a Mac receives.
#pragma once

#include <atomic>
#include <functional>
#include <mutex>
#include <string>

#include "../win/audio.h"
#include "../win/claude.h"
#include "../win/keystore.h"
#include "../win/server.h"
#include "../win/sonar.h"
#include "../win/stats.h"

namespace hl {

struct Settings {
    bool close_to_tray = true;
    bool compact_others = true;  // "Other outputs" folded away on the Mixer page
    bool hotkey = false;         // the shortcut below opens the tray mixer from anywhere
    // The mixer's shortcut: RegisterHotKey's MOD_ flags (Alt 1, Ctrl 2, Shift 4, Windows key 8)
    // and a virtual-key code. Ctrl + Alt + M until the person picks another.
    unsigned hotkey_mods = 3;
    unsigned hotkey_key = 'M';
    // Where the main window was left: left, top, width and height in pixels. No size until
    // the window has been closed once. Kept by `save_window`, not by `save_settings`.
    int window[4] = {};
    bool window_max = false;
    // Off until the owner turns it on: send Claude Code's token counts and plan limits to
    // paired Macs (never prompts, code or the Claude login).
    bool share_claude = false;
};

/// A shortcut Halcyon Link will take: Ctrl, Alt or the Windows key with one ordinary key.
/// Shift alone would steal a capital letter, and Esc is how a recording is cancelled.
inline bool valid_shortcut(unsigned mods, unsigned key) {
    if (mods > 15 || (mods & (1 | 2 | 8)) == 0) return false;
    if (key < 0x08 || key > 0xFE) return false;
    switch (key) {
    case 0x10: case 0x11: case 0x12:              // Shift, Ctrl, Alt
    case 0x14: case 0x1B:                         // Caps Lock, Esc
    case 0x5B: case 0x5C: case 0x5D:              // the Windows keys, the menu key
    case 0xA0: case 0xA1: case 0xA2: case 0xA3: case 0xA4: case 0xA5:  // left and right modifiers
        return false;
    default: return true;
    }
}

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
    ClaudeEngine claude;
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
    uint64_t claude_message(uint64_t seen, std::string& out) override;

private:
    void apply_demand();
    void write_settings();  // with `mutex_` held

    std::function<void(int)> notify_;
    std::atomic<bool> ui_mixer_{false}, ui_stats_{false};
    std::atomic<bool> net_stats_{false}, net_procs_{false}, net_audio_{false}, net_levels_{false}, net_claude_{false};
    mutable std::mutex mutex_;
    Settings settings_;
    bool levels_were_silent_ = false;
};

}  // namespace hl
