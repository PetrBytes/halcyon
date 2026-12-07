// A headless Halcyon Link for the end-to-end test: the real key store and the real network
// server on 127.0.0.1, with a made-up mixer behind them so that nothing on this PC is touched.
// tools/mac_sim.py plays the Mac and stands in for the person at the PC, through this
// program's standard input:
//
//   pair                   open "Pair a Mac"
//   code <digits>          type the code the Mac shows
//   cancel                 close "Pair a Mac"
//   revoke <fingerprint>   remove a paired Mac
//   status
//   quit
//
// Every command answers with one line of JSON: the state after the command was taken in.
//
//   link_host.exe --data-dir <folder> [--port <n>]
#include <windows.h>

#include <atomic>
#include <cstdio>
#include <iostream>
#include <mutex>
#include <optional>
#include <string>
#include <thread>
#include <vector>

#include "../src/core/json.h"
#include "../src/win/keystore.h"
#include "../src/win/server.h"
#include "../src/win/util.h"

using namespace hl;

namespace {

struct Device {
    std::string id, name;
    double volume;
    bool muted, is_default;
};

struct App {
    std::string id, dev, name;
    unsigned pid;
    double volume;
    bool muted;
};

struct Channel {
    std::string id;
    double volume;
    bool muted;
};

/// Stands where the app's samplers and mixer do. Like them, it applies a change only to
/// something it lists, and then publishes what it now has.
class FakePC final : public LinkSource {
public:
    Server* server = nullptr;

    std::string info_message() override {
        json::Writer w;
        w.begin_object()
            .field("t", "info")
            .field("host", "TEST-PC")
            .field("os", "Windows 11")
            .field("cpu", "Test CPU")
            .field("cores", 16)
            .field("gpu", "Test GPU")
            .field("ram", uint64_t(32) << 30)
            .field("vram", uint64_t(16) << 30)
            .end_object();
        return w.take();
    }

    void command(const proto::SetCommand& c) override {
        using Target = proto::SetCommand::Target;
        std::lock_guard lock(mutex_);
        bool applied = false;
        switch (c.target) {
        case Target::Session:
            for (App& app : apps_) {
                if (app.id != c.id) continue;
                if (c.volume) app.volume = *c.volume;
                if (c.muted) app.muted = *c.muted;
                applied = true;
            }
            break;
        case Target::Device:
            for (Device& device : devices_) {
                if (device.id != c.id) continue;
                if (c.volume) device.volume = *c.volume;
                if (c.muted) device.muted = *c.muted;
                if (c.make_default)
                    for (Device& other : devices_) other.is_default = &other == &device;
                applied = true;
            }
            break;
        case Target::Sonar:
            for (Channel& channel : channels_) {
                if (channel.id != c.id) continue;
                if (c.volume) channel.volume = *c.volume;
                if (c.muted) channel.muted = *c.muted;
                applied = true;
            }
            break;
        case Target::ChatMix:
            if (c.value) {
                chat_mix_ = *c.value;
                applied = true;
            }
            break;
        }
        if (applied) {
            commands_++;
            revision_++;
        } else {
            dropped_++;
        }
    }

    void demand_changed(const proto::Subscriptions& any) override {
        std::lock_guard lock(mutex_);
        demand_ = any;
    }

    uint64_t stats_message(uint64_t seen, std::string& out) override {
        uint64_t now = ticks_;
        if (now == seen) return seen;
        json::Writer w;
        w.begin_object()
            .field("t", "stats")
            .field("cpu", 0.25)
            .field("ramUsed", uint64_t(8) << 30)
            .field("ramTotal", uint64_t(32) << 30)
            .field("uptime", now)
            .end_object();
        out = w.take();
        return now;
    }

    uint64_t procs_message(uint64_t seen, std::string& out) override {
        uint64_t now = ticks_ / 2 + 1;
        if (now == seen) return seen;
        json::Writer w;
        w.begin_object().field("t", "procs").key("list").begin_array();
        w.begin_object().field("pid", 4242).field("name", "music.exe").field("cpu", 0.01).field("mem", 123456).end_object();
        w.end_array().end_object();
        out = w.take();
        return now;
    }

    uint64_t mixer_revision() override {
        std::lock_guard lock(mutex_);
        return revision_;
    }

    std::string audio_message(const std::function<bool(const std::string&)>& wants_icon, bool& more,
                              std::vector<std::string>& listed) override {
        std::lock_guard lock(mutex_);
        more = false;
        json::Writer w;
        w.begin_object().field("t", "audio");
        w.key("devices").begin_array();
        for (const Device& d : devices_) {
            w.begin_object()
                .field("id", d.id)
                .field("name", d.name)
                .field("volume", d.volume)
                .field("muted", d.muted)
                .field("default", d.is_default)
                .end_object();
        }
        w.end_array();
        w.key("sessions").begin_array();
        for (const App& app : apps_) {
            listed.push_back(app.id);
            w.begin_object()
                .field("id", app.id)
                .field("dev", app.dev)
                .field("name", app.name)
                .field("pid", app.pid)
                .field("volume", app.volume)
                .field("muted", app.muted);
            if (wants_icon(app.id)) w.field("icon", "aWNvbg==");
            w.end_object();
        }
        w.end_array();
        w.key("sonar").begin_object().field("mode", "classic").key("channels").begin_array();
        for (const Channel& channel : channels_)
            w.begin_object().field("id", channel.id).field("volume", channel.volume).field("muted", channel.muted).end_object();
        w.end_array().field("chatMix", chat_mix_).end_object();
        w.end_object();
        return w.take();
    }

    bool levels_message(std::string& out) override {
        out = R"({"t":"levels","s":{"app-1":0.5},"d":{"out-1":0.5}})";
        return true;
    }

    /// The clock the made-up stats run on. Like the real samplers, it only runs while watched.
    void tick() {
        bool watched;
        {
            std::lock_guard lock(mutex_);
            watched = demand_.stats || demand_.procs;
        }
        if (!watched) return;
        ticks_++;
        if (server) server->wake();
    }

    void describe(json::Writer& w) {
        std::lock_guard lock(mutex_);
        std::string demand;
        auto add = [&](bool on, const char* name) {
            if (!on) return;
            if (!demand.empty()) demand += ",";
            demand += name;
        };
        add(demand_.stats, "stats");
        add(demand_.procs, "procs");
        add(demand_.audio, "audio");
        add(demand_.levels, "levels");
        w.field("demand", demand).field("commands", commands_).field("dropped", dropped_);
    }

private:
    std::mutex mutex_;
    std::vector<Device> devices_ = {{"out-1", "Speakers", 0.5, false, true}, {"out-2", "Headphones", 0.3, false, false}};
    std::vector<App> apps_ = {{"app-1", "out-1", "Music", 4242, 0.8, false}};
    std::vector<Channel> channels_ = {{"master", 1.0, false}, {"game", 0.6, false},  {"chatRender", 0.7, false},
                                      {"media", 0.4, false},  {"aux", 0.2, false},   {"chatCapture", 0.9, false}};
    double chat_mix_ = 0;
    uint64_t revision_ = 1;
    int commands_ = 0, dropped_ = 0;
    proto::Subscriptions demand_;
    std::atomic<uint64_t> ticks_{1};
};

const char* pair_name(LinkStatus::Pair pair) {
    switch (pair) {
    case LinkStatus::Pair::Closed: return "closed";
    case LinkStatus::Pair::Waiting: return "waiting";
    case LinkStatus::Pair::EnterCode: return "enter-code";
    case LinkStatus::Pair::Checking: return "checking";
    case LinkStatus::Pair::Done: return "done";
    case LinkStatus::Pair::Failed: return "failed";
    }
    return "";
}

void print_status(KeyStore& keys, Server& server, FakePC& pc) {
    LinkStatus s = server.status();
    json::Writer w;
    w.begin_object()
        .field("identity", keys.fingerprint())
        .field("listening", s.listening)
        .field("port", static_cast<int>(s.port))
        .field("pair", pair_name(s.pair))
        .field("mac", s.pair_mac)
        .field("note", s.pair_note)
        .field("tries", s.code_tries_left);
    w.key("macs").begin_array();
    for (const PairedMac& mac : keys.macs()) w.value(proto::fingerprint(mac.key));
    w.end_array();
    w.key("sessions").begin_array();
    for (const LinkStatus::Session& session : s.sessions) w.value(session.fingerprint);
    w.end_array();
    pc.describe(w);
    w.end_object();
    std::printf("%s\n", w.str().c_str());
    std::fflush(stdout);
}

}  // namespace

int main(int argc, char** argv) {
    ServerOptions options;
    options.loopback_only = true;
    std::string folder;
    for (int i = 1; i + 1 < argc; i += 2) {
        std::string name = argv[i];
        if (name == "--data-dir") folder = argv[i + 1];
        else if (name == "--port") options.port = static_cast<uint16_t>(std::stoi(argv[i + 1]));
    }
    if (folder.empty()) {
        std::fprintf(stderr, "usage: link_host --data-dir <folder> [--port <n>]\n");
        return 2;
    }
    set_data_dir(widen(folder));

    KeyStore keys;
    if (!keys.load()) {
        std::fprintf(stderr, "no identity key could be made\n");
        return 1;
    }
    FakePC pc;
    Server server(keys, pc);
    pc.server = &server;
    server.start(options, nullptr);

    std::atomic<bool> running{true};
    std::thread clock([&] {
        while (running) {
            Sleep(200);
            pc.tick();
        }
    });

    std::string line;
    while (std::getline(std::cin, line)) {
        if (!line.empty() && line.back() == '\r') line.pop_back();
        std::string word = line.substr(0, line.find(' '));
        std::string rest = word.size() < line.size() ? line.substr(word.size() + 1) : "";
        if (word == "quit") break;
        if (word == "pair") server.open_pairing();
        else if (word == "cancel") server.close_pairing();
        else if (word == "code") server.submit_code(rest);
        else if (word == "revoke") {
            for (const PairedMac& mac : keys.macs())
                if (proto::fingerprint(mac.key) == rest) server.revoke(mac.key);
        }
        // The server takes commands in on its own thread: give it a moment, so the answer
        // usually already shows their effect. The test waits for what it expects anyway.
        if (word != "status") Sleep(60);
        print_status(keys, server, pc);
    }

    running = false;
    clock.join();
    server.stop();
    return 0;
}
