// Frame rate of the game in front: frames per second, 1% and 0.1% lows, frame times and how
// long the game has been running.
//
// Windows announces every frame a program presents through Event Tracing for Windows (the
// DXGI, Direct3D 9 and graphics kernel providers that PresentMon and the Game Bar read too).
// Listening needs no driver, only membership of the built-in Performance Log Users group (or
// an elevated app); without it the engine reports `Denied` and the app offers to add it.
//
// The trace session exists only while a Mac shows a game panel. Asked for nothing, it costs
// nothing: no session, no thread.
#pragma once

#include <atomic>
#include <cstdint>
#include <functional>
#include <memory>
#include <mutex>
#include <string>
#include <thread>

namespace hl {

struct GameSnapshot {
    enum class State {
        Off,       // nobody asked
        Denied,    // this account may not start a trace session
        Failed,    // the session couldn't start for another reason
        Idle,      // listening, no game in front
        Playing,   // `name` is presenting frames in front
    };

    uint64_t revision = 0;
    State state = State::Off;
    std::string name;        // the game's product name, else its executable name (never a path)
    std::string exe;
    uint32_t pid = 0;
    std::string api;         // "DirectX 9", "DXGI" (DirectX 10 to 12) or "Other"
    double fps = 0;          // frames in the last second
    double avg = 0;          // over the last minute
    double low1 = 0;         // 1% low: 1000 / the 99th percentile frame time of the last minute
    double low01 = 0;        // 0.1% low
    double frame_ms = 0;     // average frame time in the last second
    double frame_max = 0;    // the longest frame of the last second
    int stutters = 0;        // frames in the last minute that took over twice the median (and 25 ms)
    int64_t started = 0;     // Unix seconds the game's process started (0: unknown)
    uint64_t frames = 0;     // frames seen since this session began watching
    // The game before this one, while nothing is playing.
    struct Last {
        std::string name;
        int64_t started = 0, ended = 0;
        double avg = 0, low1 = 0;
    };
    Last last;
};

class GameEngine {
public:
    GameEngine();
    ~GameEngine();

    void start(std::function<void()> on_change);
    void stop();
    void set_demand(bool on);

    std::shared_ptr<const GameSnapshot> snapshot() const;

    /// Adds this Windows account to Performance Log Users (S-1-5-32-559) through the usual
    /// administrator prompt. It applies once the person signs out and in again.
    static bool request_permission();
    /// This account may start a trace session now (it is in that group, or elevated).
    static bool allowed();

private:
    struct Impl;
    void run();

    std::unique_ptr<Impl> impl_;
    std::thread thread_;
    std::atomic<bool> stopping_{false}, wanted_{false};
    std::function<void()> on_change_;
    mutable std::mutex mutex_;
    std::shared_ptr<const GameSnapshot> snapshot_;
};

}  // namespace hl
