// Tests for the Claude Code usage reader (src/core/claude.cpp). Linked into core_tests.
#include <string>

#include "../src/core/claude.h"
#include "../src/core/json.h"
#include "test.h"

using namespace hl;

namespace {

int utc_day(int64_t t) {
    // Days since 1970 to YYYYMMDD, UTC (the app uses the PC's local time).
    int64_t z = t / 86400 + 719468;
    int64_t era = (z >= 0 ? z : z - 146096) / 146097;
    int64_t doe = z - era * 146097;
    int64_t yoe = (doe - doe / 1460 + doe / 36524 - doe / 146096) / 365;
    int64_t y = yoe + era * 400;
    int64_t doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
    int64_t mp = (5 * doy + 2) / 153;
    int64_t d = doy - (153 * mp + 2) / 5 + 1;
    int64_t m = mp + (mp < 10 ? 3 : -9);
    return static_cast<int>((y + (m <= 2)) * 10000 + m * 100 + d);
}

std::string assistant(const char* id, const char* request, const char* time, int output, bool tool = false,
                      const char* session = "s1") {
    std::string line = std::string(R"({"parentUuid":null,"cwd":"C:\\Users\\peter\\code\\halcyon","sessionId":")") +
                       session + R"(","message":{"model":"claude-opus-5-5","id":")" + id +
                       R"(","role":"assistant","content":[{"type":"text","text":"Here is \"usage\":{ not real"})";
    if (tool) line += R"(,{"type":"tool_use","id":"toolu_1","name":"Bash","input":{}})";
    line += R"(],"usage":{"input_tokens":10,"cache_creation_input_tokens":200,"cache_read_input_tokens":3000,)"
            R"("cache_creation":{"ephemeral_5m_input_tokens":150,"ephemeral_1h_input_tokens":50},"output_tokens":)" +
            std::to_string(output) + R"(,"service_tier":"standard"}},"requestId":")" + request +
            R"(","type":"assistant","timestamp":")" + time + R"("})";
    return line;
}

}  // namespace

TEST(claude_iso_times) {
    CHECK_EQ(claude::parse_iso8601("1970-01-01T00:00:00Z"), 0);
    CHECK_EQ(claude::parse_iso8601("2026-12-07T21:44:13.123Z"), 1796679853);
    CHECK_EQ(claude::parse_iso8601("2026-12-08T10:44:13+13:00"), 1796679853);
    CHECK_EQ(claude::parse_iso8601("not a time"), 0);
    CHECK_EQ(claude::parse_iso8601("2026-13-07T21:44:13Z"), 0);
}

TEST(claude_counts_each_response_once) {
    claude::Ledger ledger(0);
    // The same response on two lines (one per content block): the one with more output wins.
    ledger.ingest_line(assistant("msg_1", "req_1", "2026-12-07T21:00:00Z", 5), "file");
    ledger.ingest_line(assistant("msg_1", "req_1", "2026-12-07T21:00:01Z", 40, true), "file");
    ledger.ingest_line(assistant("msg_2", "req_2", "2026-12-07T21:05:00Z", 7), "file");
    CHECK_EQ(ledger.responses(), 2u);
    claude::Tokens t = ledger.total();
    CHECK_EQ(t.input, 20u);
    CHECK_EQ(t.output, 47u);
    CHECK_EQ(t.write5m, 300u);
    CHECK_EQ(t.write1h, 100u);
    CHECK_EQ(t.read, 6000u);
}

TEST(claude_ignores_other_lines) {
    claude::Ledger ledger(0);
    ledger.ingest_line(R"({"type":"summary","summary":"Fix things","leafUuid":"x"})", "f");
    ledger.ingest_line(R"({"sessionId":"s1","message":{"role":"user","content":"hi \"usage\":{\"input_tokens\":5}"},"timestamp":"2026-12-07T21:00:00Z"})", "f");
    ledger.ingest_line(R"({"message":{"role":"assistant","usage":{"input_tokens":5}})", "f");  // cut off
    ledger.ingest_line("garbage", "f");
    ledger.ingest_line("", "f");
    CHECK_EQ(ledger.responses(), 0u);
}

TEST(claude_cutoff_and_prune) {
    claude::Ledger ledger(claude::parse_iso8601("2026-12-01T00:00:00Z"));
    ledger.ingest_line(assistant("old", "r", "2026-11-20T00:00:00Z", 5), "f");
    ledger.ingest_line(assistant("new", "r", "2026-12-05T00:00:00Z", 5), "f");
    CHECK_EQ(ledger.responses(), 1u);
    ledger.prune(claude::parse_iso8601("2026-12-06T00:00:00Z"));
    CHECK_EQ(ledger.responses(), 0u);
}

TEST(claude_message_is_valid_and_private) {
    claude::Ledger ledger(0);
    ledger.ingest_line(assistant("msg_1", "req_1", "2026-12-07T21:00:00Z", 40), "file");
    ledger.ingest_line(assistant("msg_2", "req_2", "2026-12-06T09:00:00Z", 7, true, "s2"), "file");
    int64_t now = claude::parse_iso8601("2026-12-07T21:30:00Z");
    claude::Limits limits;
    limits.five_hour = claude::Limits::Window{42.04, now + 3600};
    limits.seven_day = claude::Limits::Window{10, now - 10};  // already reset: left out
    limits.reported_at = now - 60;
    std::string text = ledger.message(now, utc_day, limits, true);

    json::Value m;
    CHECK(json::parse(text, m, {6, 4096}));
    CHECK(*m.string_at("t") == "claude");
    CHECK(m.bool_at("hook").value_or(false));
    const json::Value* days = m.find("days");
    CHECK(days && days->items.size() == 2);
    CHECK_EQ(days->items[1].number_at("d").value_or(0), 20261207);
    CHECK_EQ(days->items[1].number_at("o").value_or(0), 40);
    const json::Value* hours = m.find("hours");
    CHECK(hours && hours->items.size() == 1);   // only the last five clock hours
    const json::Value* sessions = m.find("sessions");
    CHECK(sessions && sessions->items.size() == 2);
    CHECK(*sessions->items[0].string_at("p") == "halcyon");   // folder name only, never the path
    CHECK(sessions->items[0].bool_at("w").value_or(false));    // its last reply asked nothing of a tool
    CHECK(!sessions->items[1].bool_at("w").value_or(true));    // still running a tool
    CHECK(text.find("Users") == std::string::npos);
    CHECK(text.find("Here is") == std::string::npos);
    const json::Value* l = m.find("limits");
    CHECK(l && l->find("five") && !l->find("week"));
    CHECK_EQ(l->find("five")->number_at("p").value_or(0), 42.0);
}

TEST(claude_status_line_limits) {
    const char* status = R"({"session_id":"abc","model":{"id":"claude-opus-5-5","display_name":"Opus"},)"
                         R"("workspace":{"current_dir":"C:/x"},"rate_limits":{"five_hour":{"used_percentage":23.5,)"
                         R"("resets_at":1738425600},"seven_day":{"used_percentage":41,"resets_at":"2026-12-10T00:00:00Z"}}})";
    auto limits = claude::parse_status(status, 99);
    CHECK(limits.has_value());
    CHECK(limits && limits->five_hour && limits->five_hour->used == 23.5);
    CHECK(limits && limits->five_hour && limits->five_hour->resets_at == 1738425600);
    CHECK(limits && limits->seven_day && limits->seven_day->resets_at == claude::parse_iso8601("2026-12-10T00:00:00Z"));
    CHECK(!claude::parse_status(R"({"session_id":"abc"})", 1).has_value());
    CHECK(!claude::parse_status(R"({"rate_limits":{"five_hour":{}}})", 1).has_value());
    CHECK(!claude::parse_status(R"({"rate_limits":{)", 1).has_value());
}
