#include "claude.h"

#include <algorithm>
#include <cmath>
#include <set>

#include "json.h"

namespace hl::claude {

namespace {

constexpr size_t npos = std::string_view::npos;

size_t find(std::string_view s, std::string_view pattern, size_t from, size_t to) {
    if (from >= to || to > s.size()) return npos;
    size_t at = s.substr(0, to).find(pattern, from);
    return at;
}

/// Index just past the `}` matching the `{` at `start`, skipping over strings. npos if the
/// object doesn't end inside `s`.
size_t object_end(std::string_view s, size_t start) {
    if (start >= s.size() || s[start] != '{') return npos;
    int depth = 0;
    bool in_string = false, escaped = false;
    for (size_t i = start; i < s.size(); i++) {
        char c = s[i];
        if (in_string) {
            if (escaped) escaped = false;
            else if (c == '\\') escaped = true;
            else if (c == '"') in_string = false;
            continue;
        }
        if (c == '"') in_string = true;
        else if (c == '{') depth++;
        else if (c == '}' && --depth == 0) return i + 1;
    }
    return npos;
}

/// The JSON string that follows `pattern` (which ends with the opening quote), unescaped.
/// Searches [from, to). Strings longer than `max_bytes` are refused.
std::optional<std::string> string_after(std::string_view s, std::string_view pattern, size_t from, size_t to,
                                        size_t max_bytes = 256) {
    size_t at = find(s, pattern, from, to);
    if (at == npos) return std::nullopt;
    std::string out;
    for (size_t i = at + pattern.size(); i < s.size(); i++) {
        char c = s[i];
        if (c == '"') return out;
        if (c == '\\' && i + 1 < s.size()) {
            char e = s[++i];
            switch (e) {
            case 'n': out += '\n'; break;
            case 't': out += '\t'; break;
            case 'r': case 'b': case 'f': break;
            case 'u': out += '?'; i += std::min<size_t>(4, s.size() - 1 - i); break;
            default: out += e; break;  // \" \\ \/
            }
        } else {
            out += c;
        }
        if (out.size() > max_bytes) return std::nullopt;
    }
    return std::nullopt;
}

/// Searches outside the message object: before it, then after it.
std::optional<std::string> outside(std::string_view s, std::string_view pattern, size_t msg_start, size_t msg_end,
                                   size_t max_bytes = 256) {
    if (auto v = string_after(s, pattern, 0, msg_start, max_bytes)) return v;
    return string_after(s, pattern, msg_end, s.size(), max_bytes);
}

uint64_t count(const json::Value& o, std::string_view key) {
    auto v = o.number_at(key);
    if (!v || !std::isfinite(*v) || *v < 0 || *v > 1e12) return 0;
    return static_cast<uint64_t>(*v);
}

/// The last path component of a working directory, Windows or POSIX style.
std::string folder_name(const std::string& path) {
    std::string trimmed = path;
    while (!trimmed.empty() && (trimmed.back() == '\\' || trimmed.back() == '/')) trimmed.pop_back();
    size_t cut = trimmed.find_last_of("\\/");
    std::string name = cut == std::string::npos ? trimmed : trimmed.substr(cut + 1);
    if (name.size() > 64) name.resize(64);
    return name;
}

int64_t days_from_civil(int64_t y, unsigned m, unsigned d) {
    y -= m <= 2;
    const int64_t era = (y >= 0 ? y : y - 399) / 400;
    const unsigned yoe = static_cast<unsigned>(y - era * 400);
    const unsigned doy = (153 * (m + (m > 2 ? -3 : 9)) + 2) / 5 + d - 1;
    const unsigned doe = yoe * 365 + yoe / 4 - yoe / 100 + doy;
    return era * 146097 + static_cast<int64_t>(doe) - 719468;
}

void write_tokens(json::Writer& w, const Tokens& t) {
    w.field("i", t.input);
    w.field("o", t.output);
    if (t.write5m) w.field("w5", t.write5m);
    if (t.write1h) w.field("w1", t.write1h);
    if (t.read) w.field("r", t.read);
}

}  // namespace

int64_t parse_iso8601(std::string_view t) {
    auto digits = [&](size_t at, size_t n, int& out) {
        if (at + n > t.size()) return false;
        int v = 0;
        for (size_t i = 0; i < n; i++) {
            char c = t[at + i];
            if (c < '0' || c > '9') return false;
            v = v * 10 + (c - '0');
        }
        out = v;
        return true;
    };
    int y, mo, d, h, mi, s;
    if (!digits(0, 4, y) || t.size() < 19 || t[4] != '-' || !digits(5, 2, mo) || t[7] != '-' || !digits(8, 2, d) ||
        (t[10] != 'T' && t[10] != ' ') || !digits(11, 2, h) || t[13] != ':' || !digits(14, 2, mi) || t[16] != ':' ||
        !digits(17, 2, s))
        return 0;
    if (mo < 1 || mo > 12 || d < 1 || d > 31 || h > 23 || mi > 59 || s > 60) return 0;
    size_t at = 19;
    if (at < t.size() && t[at] == '.') {
        at++;
        while (at < t.size() && t[at] >= '0' && t[at] <= '9') at++;
    }
    int64_t offset = 0;
    if (at < t.size() && (t[at] == '+' || t[at] == '-')) {
        int oh = 0, om = 0;
        if (!digits(at + 1, 2, oh)) return 0;
        size_t m_at = at + 3 < t.size() && t[at + 3] == ':' ? at + 4 : at + 3;
        digits(m_at, 2, om);
        offset = (oh * 3600 + om * 60) * (t[at] == '+' ? 1 : -1);
    }
    return days_from_civil(y, static_cast<unsigned>(mo), static_cast<unsigned>(d)) * 86400 + h * 3600 + mi * 60 + s -
           offset;
}

std::optional<Limits> parse_status(std::string_view text, int64_t reported_at) {
    // The status payload is small, but it carries a few nested objects (model, workspace,
    // cost, context_window...). Only `rate_limits` is read, so only that object is parsed.
    size_t at = text.find("\"rate_limits\"");
    if (at == npos) return std::nullopt;
    size_t open = text.find('{', at);
    if (open == npos) return std::nullopt;
    size_t end = object_end(text, open);
    if (end == npos) return std::nullopt;
    json::Value root;
    if (!json::parse(text.substr(open, end - open), root, {4, 64})) return std::nullopt;
    Limits limits;
    limits.reported_at = reported_at;
    auto window = [&](std::string_view key) -> std::optional<Limits::Window> {
        const json::Value* w = root.find(key);
        if (!w || !w->is_object()) return std::nullopt;
        auto used = w->number_at("used_percentage");
        if (!used || !std::isfinite(*used)) return std::nullopt;
        Limits::Window out;
        out.used = std::clamp(*used, 0.0, 1000.0);
        if (auto r = w->number_at("resets_at"); r && std::isfinite(*r) && *r > 0) out.resets_at = static_cast<int64_t>(*r);
        else if (const std::string* s = w->string_at("resets_at")) out.resets_at = parse_iso8601(*s);
        return out;
    };
    limits.five_hour = window("five_hour");
    limits.seven_day = window("seven_day");
    if (limits.empty()) return std::nullopt;
    return limits;
}

void Ledger::ingest_line(std::string_view line, std::string_view file_session) {
    size_t m = line.find("\"message\":{");
    if (m == npos) return;
    size_t msg_start = m + 10;  // the "{"
    size_t msg_end = object_end(line, msg_start);
    if (msg_end == npos) return;
    auto role = string_after(line, "\"role\":\"", msg_start, msg_end, 16);
    if (!role) return;
    const bool assistant = *role == "assistant";

    std::string session_id = outside(line, "\"sessionId\":\"", msg_start, msg_end, 80).value_or(std::string(file_session));
    if (session_id.empty()) return;
    int64_t time = 0;
    if (auto ts = outside(line, "\"timestamp\":\"", msg_start, msg_end, 40)) time = parse_iso8601(*ts);

    Session& session = sessions_[session_id];
    if (time > 0) {
        if (session.started == 0 || time < session.started) session.started = time;
        session.last = std::max(session.last, time);
    }
    if (session.project.empty()) {
        if (auto cwd = outside(line, "\"cwd\":\"", msg_start, msg_end, 1024)) session.project = folder_name(*cwd);
    }

    if (!assistant) {
        session.waiting = false;
        return;
    }
    session.waiting = find(line, "\"type\":\"tool_use\"", msg_start, msg_end) == npos;

    // The usage object is the message's last one (content blocks come first).
    size_t u = npos;
    for (size_t at = find(line, "\"usage\":{", msg_start, msg_end); at != npos;
         at = find(line, "\"usage\":{", at + 1, msg_end))
        u = at;
    if (u == npos || time <= 0 || time < cutoff_) return;
    size_t u_open = u + 8;
    size_t u_end = object_end(line, u_open);
    if (u_end == npos || u_end > msg_end) return;
    json::Value usage;
    if (!json::parse(line.substr(u_open, u_end - u_open), usage, {4, 128})) return;

    Tokens t;
    t.input = count(usage, "input_tokens");
    t.output = count(usage, "output_tokens");
    t.read = count(usage, "cache_read_input_tokens");
    t.write5m = count(usage, "cache_creation_input_tokens");
    if (const json::Value* split = usage.find("cache_creation"); split && split->is_object()) {
        uint64_t w5 = count(*split, "ephemeral_5m_input_tokens"), w1 = count(*split, "ephemeral_1h_input_tokens");
        if (w5 + w1 > 0) {
            t.write5m = w5;
            t.write1h = w1;
        }
    }
    if (t.total() == 0) return;

    std::string model = string_after(line, "\"model\":\"", msg_start, msg_end, 100).value_or("unknown");
    session.model = model;
    // One response can appear on several lines (one per content block, and again when a
    // session is resumed): count it once by message id and request id, keeping the line
    // with the most output.
    std::string key;
    if (auto id = string_after(line, "\"id\":\"", msg_start, msg_end, 120)) {
        key = *id;
        key += '\x1f';
        key += outside(line, "\"requestId\":\"", msg_start, msg_end, 120).value_or("");
    } else {
        key = "#" + std::to_string(++anonymous_);
    }
    auto [it, inserted] = responses_.try_emplace(key);
    if (!inserted && it->second.tokens.output > t.output) return;
    it->second = Response{time, std::move(model), session_id, t};
}

void Ledger::prune(int64_t cutoff) {
    cutoff_ = cutoff;
    std::erase_if(responses_, [&](const auto& item) { return item.second.time < cutoff; });
    std::erase_if(sessions_, [&](const auto& item) { return item.second.last > 0 && item.second.last < cutoff; });
}

Tokens Ledger::total() const {
    Tokens sum;
    for (const auto& [key, r] : responses_) sum += r.tokens;
    return sum;
}

std::string Ledger::message(int64_t now, const std::function<int(int64_t)>& local_day,
                            const std::optional<Limits>& limits, bool hook) const {
    struct Bucket {
        Tokens tokens;
        uint64_t n = 0;
    };
    // (day, model) and (hour, model), for the last 31 days and the last 5 clock hours.
    std::map<std::pair<int, std::string>, Bucket> days;
    std::map<std::pair<int64_t, std::string>, Bucket> hours;
    std::map<std::string, Bucket> per_session;
    const int64_t this_hour = now / 3600;
    const int64_t month_ago = now - 31 * 86400;
    for (const auto& [key, r] : responses_) {
        if (r.time < month_ago) continue;
        Bucket& d = days[{local_day(r.time), r.model}];
        d.tokens += r.tokens;
        d.n++;
        int64_t hour = r.time / 3600;
        if (hour > this_hour - 5 && hour <= this_hour) {
            Bucket& h = hours[{hour, r.model}];
            h.tokens += r.tokens;
            h.n++;
        }
        if (r.time >= now - 7 * 86400) {
            Bucket& s = per_session[r.session];
            s.tokens += r.tokens;
            s.n++;
        }
    }

    json::Writer w;
    w.begin_object();
    w.field("t", "claude");
    w.field("shared", true);
    w.field("has", !sessions_.empty());
    w.field("hook", hook);
    w.key("days").begin_array();
    for (const auto& [k, b] : days) {
        w.begin_object();
        w.field("d", k.first);
        w.field("m", k.second);
        write_tokens(w, b.tokens);
        w.field("n", b.n);
        w.end_object();
    }
    w.end_array();
    w.key("hours").begin_array();
    for (const auto& [k, b] : hours) {
        w.begin_object();
        w.field("h", k.first);
        w.field("m", k.second);
        write_tokens(w, b.tokens);
        w.field("n", b.n);
        w.end_object();
    }
    w.end_array();

    // The 12 most recently active sessions of the last week.
    std::vector<std::pair<std::string, const Session*>> recent;
    for (const auto& [id, s] : sessions_) {
        if (s.last >= now - 7 * 86400 && per_session.count(id)) recent.emplace_back(id, &s);
    }
    std::sort(recent.begin(), recent.end(), [](const auto& a, const auto& b) { return a.second->last > b.second->last; });
    if (recent.size() > 12) recent.resize(12);
    w.key("sessions").begin_array();
    for (const auto& [id, s] : recent) {
        const Bucket& b = per_session.at(id);
        w.begin_object();
        w.field("id", id.substr(0, 80));
        w.field("p", s->project);
        w.field("m", s->model);
        w.field("s", s->started);
        w.field("l", s->last);
        w.field("w", s->waiting);
        write_tokens(w, b.tokens);
        w.field("n", b.n);
        w.end_object();
    }
    w.end_array();

    if (limits && !limits->empty()) {
        w.key("limits").begin_object();
        auto window = [&](const char* name, const std::optional<Limits::Window>& win) {
            if (!win || (win->resets_at > 0 && win->resets_at <= now)) return;  // already reset
            w.key(name).begin_object();
            w.field("p", std::round(win->used * 10) / 10);
            if (win->resets_at > 0) w.field("r", win->resets_at);
            w.end_object();
        };
        window("five", limits->five_hour);
        window("week", limits->seven_day);
        w.field("at", limits->reported_at);
        w.end_object();
    }
    w.end_object();
    return w.take();
}

}  // namespace hl::claude
