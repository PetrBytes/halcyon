// Ties the pieces together: the samplers, the keystore and the network server.
// It decides what needs to run (nothing, unless a window or a Mac is watching) and turns
// snapshots into the messages a Mac receives.
#pragma once

#include <atomic>
#include <functional>
#include <mutex>
#include <string>

#include "../win/claude.h"
#include "../win/game.h"
#include "../win/keystore.h"
#include "../win/server.h"
#include "../win/stats.h"

namespace hl {

struct Settings {
    bool close_to_tray = true;
    // Where the main window was left: left, top, width and height in pixels. No size until
    // the window has been closed once. Kept by `save_window`, not by `save_settings`.
    int window[4] = {};
    bool window_max = false;
    // Off until the owner turns it on: send Claude Code's token counts and plan limits to
    // paired Macs (never prompts, code or the Claude login).
    bool share_claude = false;
};

class Hub final : public LinkSource {
public:
    enum Changed { Stats = 1, Game = 2, Link = 4 };

    Hub();
    ~Hub() override;

    /// `notify(Changed)` is called from worker threads; it should only post a message.
    bool start(const ServerOptions& options, std::function<void(int)> notify);
    void stop();

    /// What the app's own window is showing right now.
    void set_ui_demand(bool stats);

    /// Tests: nothing on the PC is changed. "Start with Windows" stays as it is, whoever asks.
    static void set_dry_run(bool on);

    Settings settings() const;
    void save_settings(const Settings& settings);
    void save_window(const int rect[4], bool maximized);
    static bool autostart();
    static void set_autostart(bool on);
    /// Points "Start with Windows" at this copy of the app when it was on for another.
    static void refresh_autostart();

    KeyStore keys;
    StatsEngine stats;
    GameEngine game;
    ClaudeEngine claude;
    Server server;

    // LinkSource (network thread)
    std::string info_message() override;
    void demand_changed(const proto::Subscriptions& any) override;
    uint64_t stats_message(uint64_t seen, std::string& out) override;
    uint64_t procs_message(uint64_t seen, std::string& out) override;
    uint64_t claude_message(uint64_t seen, std::string& out) override;
    uint64_t game_message(uint64_t seen, std::string& out) override;

private:
    void apply_demand();
    void write_settings();  // with `mutex_` held

    std::function<void(int)> notify_;
    std::atomic<bool> ui_stats_{false};
    std::atomic<bool> net_stats_{false}, net_procs_{false}, net_claude_{false}, net_game_{false};
    std::atomic<int> net_every_{1};
    mutable std::mutex mutex_;
    Settings settings_;
};

}  // namespace hl
