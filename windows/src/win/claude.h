// Claude Code usage on this PC, shared with paired Macs only when the owner turns it on
// (Settings › Claude Code). Reads Claude Code's transcripts incrementally while a Mac is
// watching; otherwise it does nothing. See core/claude.h for what is counted and sent.
//
// Plan limits only reach Claude Code's status line, so "Connect" installs a small
// PowerShell script as the status line. It saves what Claude Code passes in and then runs
// the status line that was there before. Nothing here reads or uses the Claude login.
#pragma once

#include <atomic>
#include <cstdint>
#include <functional>
#include <memory>
#include <mutex>
#include <string>
#include <thread>

namespace hl {

class ClaudeEngine {
public:
    ClaudeEngine();
    ~ClaudeEngine();

    void start(std::function<void()> on_change);
    void stop();
    /// A Mac is subscribed to `claude`.
    void set_demand(bool on);
    /// The owner's setting. Off: Macs are told it isn't shared, and nothing is read.
    void set_sharing(bool on);

    /// Latest message and its revision; `out` is filled only when the revision isn't `seen`.
    uint64_t message(uint64_t seen, std::string& out);

    /// The status line script is in Claude Code's settings.
    static bool hook_installed();
    /// Connects or disconnects the status line. On failure `error` says why, in a sentence.
    static bool install_hook(std::string& error);
    static bool uninstall_hook(std::string& error);

private:
    struct Impl;
    void run();
    void publish(std::string text);

    std::unique_ptr<Impl> impl_;
    std::thread thread_;
    std::atomic<bool> stopping_{false}, demand_{false}, sharing_{false};
    std::function<void()> on_change_;
    std::mutex mutex_;
    std::string text_;
    uint64_t revision_ = 0;
};

}  // namespace hl
