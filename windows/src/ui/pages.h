// What the app shows: the Mixer, System, Link and Settings pages of the main window, and
// the compact mixer that opens from the tray.
#pragma once

#include <memory>
#include <string>
#include <unordered_map>
#include <vector>

#include "../app/hub.h"
#include "ui.h"

namespace hl::ui {

enum class Page { Mixer, System, Link, Settings };

class Pages {
public:
    explicit Pages(Hub& hub) : hub_(hub) {}

    Page page = Page::Mixer;
    /// Set by the pages; the window acts on them and clears them.
    bool wants_quit = false;
    bool wants_main_window = false;
    /// Set by the window: another program already has the mixer's shortcut.
    bool hotkey_taken = false;

    /// Fetches the newest readings. Once per frame, before drawing.
    void refresh(uint64_t now);
    void draw_main(Ui& ui, float width, float height);
    /// The tray flyout. Returns the height its content needs.
    float draw_flyout(Ui& ui, float width, float height);

    void start_pairing();
    bool pairing_open() const;
    bool linked() const { return !link_.sessions.empty(); }
    /// The setting "Open the mixer with a shortcut" is on, and which shortcut (MOD_ flags, key).
    bool hotkey_wanted() const { return settings_.hotkey; }
    unsigned hotkey_mods() const { return settings_.hotkey_mods; }
    unsigned hotkey_key() const { return settings_.hotkey_key; }
    /// Settings is waiting for the keys of a new shortcut: the window passes every key here,
    /// Alt combinations included, and lets go of the old shortcut until it is done.
    bool recording_shortcut() const { return recording_; }
    /// The link changed (a Mac paired, connected, left): read it again on the next refresh.
    void link_changed() { link_stale_ = true; }
    /// The tray mixer was put away: it opens folded up the next time.
    void flyout_closed() { switch_open_ = false; }
    /// Something on the mixer is moving by itself (a level meter), so it needs drawing again.
    bool lively() const { return lively_; }
    std::wstring status_line() const;

private:
    struct Row;
    struct History {
        static constexpr int kSize = 60;
        float values[kSize] = {};
        int filled = 0;
        int first() const { return kSize - filled; }
        void push(float v);
    };

    void row(Ui& ui, const Rect& r, Row& row, bool compact);
    void section(Ui& ui, float x, float& y, float w, std::wstring_view title, std::wstring_view note = {});
    void mixer(Ui& ui, float x, float& y, float w, bool compact);
    void system(Ui& ui, float x, float& y, float w);
    void link(Ui& ui, float x, float& y, float w);
    void settings(Ui& ui, float x, float& y, float w);
    void metric(Ui& ui, const Rect& r, std::wstring_view title, std::wstring_view model, std::wstring_view big,
                std::wstring_view line1, std::wstring_view line2, const History& history, float top, Color color);
    void code_entry(Ui& ui, float x, float y);
    float meter(const std::string& id) const;
    std::wstring mac_name(const std::string& fingerprint) const;

    Hub& hub_;
    uint64_t now_ = 0, slow_refresh_ = 0, levels_at_ = 0;
    double last_precise_ = 0;
    bool link_stale_ = true;

    std::shared_ptr<const AudioSnapshot> audio_ = std::make_shared<AudioSnapshot>();
    std::shared_ptr<const SonarSnapshot> sonar_ = std::make_shared<SonarSnapshot>();
    std::shared_ptr<const StatsSnapshot> stats_;
    std::shared_ptr<const ProcsSnapshot> procs_;
    LinkStatus link_;
    std::vector<PairedMac> macs_;
    std::vector<std::pair<std::string, std::string>> mac_names_;  // fingerprint, name
    Settings settings_;
    bool recording_ = false;
    bool shortcut_refused_ = false;  // the last keys pressed while recording can't be a shortcut
    bool autostart_ = false;
    bool claude_hook_ = false;         // Claude Code's status line is connected
    std::string claude_error_;         // why connecting it failed

    struct Meter {
        float peak = 0, shown = 0;  // the newest level, falling; and what is drawn, chasing it
    };
    std::unordered_map<std::string, Meter> meters_;
    bool lively_ = false, was_sounding_ = false;
    History cpu_, gpu_, ram_, rx_, tx_;
    uint64_t stats_seen_ = 0;
    int proc_sort_ = 0;
    bool switch_open_ = false;  // "Switch output" is unfolded in the tray mixer

    std::string code_;                 // the digits typed so far
    int code_tries_ = 0;               // tries left when the code was last looked at
    Bytes removing_;                   // the Mac whose Remove button was pressed once
    uint64_t removing_until_ = 0;
};

}  // namespace hl::ui
