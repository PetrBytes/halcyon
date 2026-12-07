// Claude Code usage on this PC, for a paired Mac's Claude widget (docs/PC_LINK.md, `claude`).
//
// Claude Code writes one JSON Lines transcript per conversation under
// %USERPROFILE%\.claude\projects\<folder>\<session>.jsonl. Assistant lines carry
// `message.usage`. The ledger reads those lines and keeps token counts per response, so the
// Mac can add them to its own. Only numbers, model ids, the project folder's name and times
// leave the PC: never prompts, replies, file contents or paths.
//
// Pure C++ (no Windows, no files, no clocks), so the parser is covered by core_tests.
#pragma once

#include <cstdint>
#include <functional>
#include <map>
#include <optional>
#include <string>
#include <string_view>
#include <unordered_map>
#include <vector>

namespace hl::claude {

struct Tokens {
    uint64_t input = 0, output = 0, write5m = 0, write1h = 0, read = 0;
    uint64_t total() const { return input + output + write5m + write1h + read; }
    Tokens& operator+=(const Tokens& o) {
        input += o.input;
        output += o.output;
        write5m += o.write5m;
        write1h += o.write1h;
        read += o.read;
        return *this;
    }
};

/// Plan limits as Claude Code reports them to its status line (percent 0...100, reset time
/// in Unix seconds, 0 when unknown).
struct Limits {
    struct Window {
        double used = 0;
        int64_t resets_at = 0;
    };
    std::optional<Window> five_hour, seven_day;
    int64_t reported_at = 0;
    bool empty() const { return !five_hour && !seven_day; }
};

/// Reads the `rate_limits` of one status line payload. Nothing when it has none.
std::optional<Limits> parse_status(std::string_view text, int64_t reported_at);

/// "2026-12-07T21:44:13.123Z" (or with an offset) to Unix seconds. 0 when unreadable.
int64_t parse_iso8601(std::string_view text);

class Ledger {
public:
    /// Responses older than `cutoff` (Unix seconds) are ignored.
    explicit Ledger(int64_t cutoff) : cutoff_(cutoff) {}

    /// One line of a transcript. `file_session` is the file name without .jsonl, used when
    /// the line names no session.
    void ingest_line(std::string_view line, std::string_view file_session);
    /// Drops responses from before `cutoff` and moves the cutoff there.
    void prune(int64_t cutoff);

    size_t responses() const { return responses_.size(); }
    Tokens total() const;

    /// The `claude` message. `local_day(t)` turns Unix seconds into the PC's local date as
    /// YYYYMMDD. `hook` says whether the status line is connected.
    std::string message(int64_t now, const std::function<int(int64_t)>& local_day,
                        const std::optional<Limits>& limits, bool hook) const;

private:
    struct Response {
        int64_t time = 0;
        std::string model;
        std::string session;
        Tokens tokens;
    };
    struct Session {
        std::string project;
        std::string model;
        int64_t started = 0, last = 0;
        bool waiting = false;
    };

    int64_t cutoff_;
    std::unordered_map<std::string, Response> responses_;
    std::map<std::string, Session> sessions_;
    uint64_t anonymous_ = 0;
};

}  // namespace hl::claude
