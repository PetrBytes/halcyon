// What the app shows: the System, Link and Settings pages of the main window.
#pragma once

#include <memory>
#include <string>
#include <unordered_map>
#include <vector>

#include "../app/hub.h"
#include "ui.h"

namespace hl::ui {

enum class Page { System, Link, Settings };

class Pages {
public:
    explicit Pages(Hub& hub) : hub_(hub) {}

    Page page = Page::System;
    /// Set by the pages; the window acts on them and clears them.
    bool wants_quit = false;

    /// Fetches the newest readings. Once per frame, before drawing.
    void refresh(uint64_t now);
    void draw_main(Ui& ui, float width, float height);

    void start_pairing();
    bool pairing_open() const;
    bool linked() const { return !link_.sessions.empty(); }
    /// The link changed (a Mac paired, connected, left): read it again on the next refresh.
    void link_changed() { link_stale_ = true; }
    std::wstring status_line() const;

private:
    struct History {
        static constexpr int kSize = 60;
        float values[kSize] = {};
        int filled = 0;
        int first() const { return kSize - filled; }
        void push(float v);
    };

    void section(Ui& ui, float x, float& y, float w, std::wstring_view title, std::wstring_view note = {});
    void system(Ui& ui, float x, float& y, float w);
    void link(Ui& ui, float x, float& y, float w);
    void settings(Ui& ui, float x, float& y, float w);
    void metric(Ui& ui, const Rect& r, std::wstring_view title, std::wstring_view model, std::wstring_view big,
                std::wstring_view line1, std::wstring_view line2, const History& history, float top, Color color);
    void code_entry(Ui& ui, float x, float y);
    std::wstring mac_name(const std::string& fingerprint) const;

    Hub& hub_;
    uint64_t now_ = 0, slow_refresh_ = 0;
    bool link_stale_ = true;

    std::shared_ptr<const GameSnapshot> game_ = std::make_shared<GameSnapshot>();
    std::shared_ptr<const StatsSnapshot> stats_;
    std::shared_ptr<const ProcsSnapshot> procs_;
    LinkStatus link_;
    std::vector<PairedMac> macs_;
    std::vector<std::pair<std::string, std::string>> mac_names_;  // fingerprint, name
    Settings settings_;
    bool autostart_ = false;
    bool claude_hook_ = false;         // Claude Code's status line is connected
    std::string claude_error_;         // why connecting it failed

    bool frames_allowed_ = false;      // this account may read frame rates (Performance Log Users)
    std::wstring frames_note_;         // what happened when "Allow" was clicked
    History cpu_, gpu_, ram_, rx_, tx_;
    uint64_t stats_seen_ = 0;
    int proc_sort_ = 0;

    std::string code_;                 // the digits typed so far
    int code_tries_ = 0;               // tries left when the code was last looked at
    Bytes removing_;                   // the Mac whose Remove button was pressed once
    uint64_t removing_until_ = 0;
};

}  // namespace hl::ui
