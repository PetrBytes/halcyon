#include "json.h"

#include <charconv>
#include <cmath>
#include <cstdio>

#include "bytes.h"

namespace hl::json {

const Value* Value::find(std::string_view key) const {
    if (type != Type::Object) return nullptr;
    for (const auto& m : members)
        if (m.first == key) return &m.second;
    return nullptr;
}

const std::string* Value::string_at(std::string_view key) const {
    const Value* v = find(key);
    return v && v->type == Type::String ? &v->string : nullptr;
}

std::optional<double> Value::number_at(std::string_view key) const {
    const Value* v = find(key);
    if (v && v->type == Type::Number) return v->number;
    return std::nullopt;
}

std::optional<bool> Value::bool_at(std::string_view key) const {
    const Value* v = find(key);
    if (v && v->type == Type::Bool) return v->boolean;
    return std::nullopt;
}

namespace {

bool is_digit(char c) { return c >= '0' && c <= '9'; }

void put_utf8(std::string& out, uint32_t cp) {
    if (cp < 0x80) {
        out.push_back(static_cast<char>(cp));
    } else if (cp < 0x800) {
        out.push_back(static_cast<char>(0xC0 | cp >> 6));
        out.push_back(static_cast<char>(0x80 | (cp & 0x3F)));
    } else if (cp < 0x10000) {
        out.push_back(static_cast<char>(0xE0 | cp >> 12));
        out.push_back(static_cast<char>(0x80 | ((cp >> 6) & 0x3F)));
        out.push_back(static_cast<char>(0x80 | (cp & 0x3F)));
    } else {
        out.push_back(static_cast<char>(0xF0 | cp >> 18));
        out.push_back(static_cast<char>(0x80 | ((cp >> 12) & 0x3F)));
        out.push_back(static_cast<char>(0x80 | ((cp >> 6) & 0x3F)));
        out.push_back(static_cast<char>(0x80 | (cp & 0x3F)));
    }
}

struct Parser {
    std::string_view s;
    const Limits& limits;
    size_t i = 0;
    size_t values = 0;

    bool at_end() const { return i >= s.size(); }

    void skip_space() {
        while (i < s.size() && (s[i] == ' ' || s[i] == '\t' || s[i] == '\n' || s[i] == '\r')) i++;
    }

    bool literal(std::string_view word) {
        if (s.substr(i, word.size()) != word) return false;
        i += word.size();
        return true;
    }

    bool value(Value& v, size_t depth) {
        if (++values > limits.max_values) return false;
        skip_space();
        if (at_end()) return false;
        switch (s[i]) {
        case '{': return object(v, depth);
        case '[': return array(v, depth);
        case '"':
            v.type = Type::String;
            return string(v.string);
        case 't':
            v.type = Type::Bool;
            v.boolean = true;
            return literal("true");
        case 'f':
            v.type = Type::Bool;
            v.boolean = false;
            return literal("false");
        case 'n':
            v.type = Type::Null;
            return literal("null");
        default: return number(v);
        }
    }

    bool object(Value& v, size_t depth) {
        if (depth >= limits.max_depth) return false;
        v.type = Type::Object;
        i++;  // {
        skip_space();
        if (!at_end() && s[i] == '}') {
            i++;
            return true;
        }
        for (;;) {
            skip_space();
            if (at_end() || s[i] != '"') return false;
            std::string key;
            if (!string(key)) return false;
            for (const auto& m : v.members)
                if (m.first == key) return false;  // duplicate keys are ambiguous: refuse
            skip_space();
            if (at_end() || s[i] != ':') return false;
            i++;
            v.members.emplace_back(std::move(key), Value{});
            if (!value(v.members.back().second, depth + 1)) return false;
            skip_space();
            if (at_end()) return false;
            if (s[i] == ',') {
                i++;
                continue;
            }
            if (s[i] == '}') {
                i++;
                return true;
            }
            return false;
        }
    }

    bool array(Value& v, size_t depth) {
        if (depth >= limits.max_depth) return false;
        v.type = Type::Array;
        i++;  // [
        skip_space();
        if (!at_end() && s[i] == ']') {
            i++;
            return true;
        }
        for (;;) {
            v.items.emplace_back();
            if (!value(v.items.back(), depth + 1)) return false;
            skip_space();
            if (at_end()) return false;
            if (s[i] == ',') {
                i++;
                continue;
            }
            if (s[i] == ']') {
                i++;
                return true;
            }
            return false;
        }
    }

    bool hex4(uint32_t& out) {
        if (i + 4 > s.size()) return false;
        uint32_t v = 0;
        for (int k = 0; k < 4; k++) {
            char c = s[i + k];
            uint32_t d;
            if (c >= '0' && c <= '9') d = c - '0';
            else if (c >= 'a' && c <= 'f') d = c - 'a' + 10;
            else if (c >= 'A' && c <= 'F') d = c - 'A' + 10;
            else return false;
            v = v << 4 | d;
        }
        i += 4;
        out = v;
        return true;
    }

    bool string(std::string& out) {
        i++;  // opening quote
        out.clear();
        while (i < s.size()) {
            unsigned char c = static_cast<unsigned char>(s[i]);
            if (c == '"') {
                i++;
                return valid_utf8(out);
            }
            if (c < 0x20) return false;
            if (c != '\\') {
                out.push_back(static_cast<char>(c));
                i++;
                continue;
            }
            i++;
            if (at_end()) return false;
            char e = s[i++];
            switch (e) {
            case '"': out.push_back('"'); break;
            case '\\': out.push_back('\\'); break;
            case '/': out.push_back('/'); break;
            case 'b': out.push_back('\b'); break;
            case 'f': out.push_back('\f'); break;
            case 'n': out.push_back('\n'); break;
            case 'r': out.push_back('\r'); break;
            case 't': out.push_back('\t'); break;
            case 'u': {
                uint32_t cp;
                if (!hex4(cp)) return false;
                if (cp >= 0xD800 && cp <= 0xDBFF) {
                    // A high surrogate must be followed by an escaped low surrogate.
                    if (i + 2 > s.size() || s[i] != '\\' || s[i + 1] != 'u') return false;
                    i += 2;
                    uint32_t lo;
                    if (!hex4(lo) || lo < 0xDC00 || lo > 0xDFFF) return false;
                    cp = 0x10000 + ((cp - 0xD800) << 10) + (lo - 0xDC00);
                } else if (cp >= 0xDC00 && cp <= 0xDFFF) {
                    return false;
                }
                put_utf8(out, cp);
                break;
            }
            default: return false;
            }
        }
        return false;  // ran out of input inside the string
    }

    bool number(Value& v) {
        size_t start = i;
        if (!at_end() && s[i] == '-') i++;
        if (at_end()) return false;
        if (s[i] == '0') {
            i++;
        } else if (s[i] >= '1' && s[i] <= '9') {
            while (!at_end() && is_digit(s[i])) i++;
        } else {
            return false;
        }
        if (!at_end() && s[i] == '.') {
            i++;
            if (at_end() || !is_digit(s[i])) return false;
            while (!at_end() && is_digit(s[i])) i++;
        }
        if (!at_end() && (s[i] == 'e' || s[i] == 'E')) {
            i++;
            if (!at_end() && (s[i] == '+' || s[i] == '-')) i++;
            if (at_end() || !is_digit(s[i])) return false;
            while (!at_end() && is_digit(s[i])) i++;
        }
        std::string_view token = s.substr(start, i - start);
        if (token.size() > 64) return false;
        double d = 0;
        auto r = std::from_chars(token.data(), token.data() + token.size(), d);
        if (r.ec != std::errc() || r.ptr != token.data() + token.size() || !std::isfinite(d)) return false;
        v.type = Type::Number;
        v.number = d;
        v.string.assign(token);
        return true;
    }
};

}  // namespace

bool parse(std::string_view text, Value& out, const Limits& limits) {
    out = Value{};
    Parser p{text, limits};
    p.skip_space();
    if (p.at_end() || text[p.i] != '{') return false;
    if (!p.value(out, 0)) {
        out = Value{};
        return false;
    }
    p.skip_space();
    if (!p.at_end()) {
        out = Value{};
        return false;
    }
    return true;
}

void quote(std::string& out, std::string_view text) {
    static const char hex[] = "0123456789abcdef";
    out.push_back('"');
    size_t i = 0, n = text.size();
    while (i < n) {
        unsigned char c = static_cast<unsigned char>(text[i]);
        if (c == '"') { out.append("\\\""); i++; continue; }
        if (c == '\\') { out.append("\\\\"); i++; continue; }
        if (c < 0x20) {
            switch (c) {
            case '\n': out.append("\\n"); break;
            case '\r': out.append("\\r"); break;
            case '\t': out.append("\\t"); break;
            default:
                out.append("\\u00");
                out.push_back(hex[c >> 4]);
                out.push_back(hex[c & 15]);
            }
            i++;
            continue;
        }
        if (c < 0x80) {
            out.push_back(static_cast<char>(c));
            i++;
            continue;
        }
        size_t len = (c & 0xE0) == 0xC0 ? 2 : (c & 0xF0) == 0xE0 ? 3 : (c & 0xF8) == 0xF0 ? 4 : 0;
        if (len != 0 && i + len <= n && valid_utf8(text.substr(i, len))) {
            out.append(text.substr(i, len));
            i += len;
        } else {
            out.append("\xEF\xBF\xBD");  // U+FFFD
            i++;
        }
    }
    out.push_back('"');
}

void Writer::separate() {
    if (after_key_) {
        after_key_ = false;
        return;
    }
    if (!first_.empty()) {
        if (first_.back()) first_.back() = false;
        else out_.push_back(',');
    }
}

Writer& Writer::begin_object() {
    separate();
    out_.push_back('{');
    first_.push_back(true);
    return *this;
}

Writer& Writer::end_object() {
    out_.push_back('}');
    if (!first_.empty()) first_.pop_back();
    return *this;
}

Writer& Writer::begin_array() {
    separate();
    out_.push_back('[');
    first_.push_back(true);
    return *this;
}

Writer& Writer::end_array() {
    out_.push_back(']');
    if (!first_.empty()) first_.pop_back();
    return *this;
}

Writer& Writer::key(std::string_view name) {
    separate();
    quote(out_, name);
    out_.push_back(':');
    after_key_ = true;
    return *this;
}

Writer& Writer::value(std::string_view text) {
    separate();
    quote(out_, text);
    return *this;
}

Writer& Writer::value(bool b) {
    separate();
    out_.append(b ? "true" : "false");
    return *this;
}

Writer& Writer::value(double d) {
    separate();
    if (!std::isfinite(d)) {
        out_.append("null");
        return *this;
    }
    char buf[40];
    auto r = std::to_chars(buf, buf + sizeof buf, d);
    out_.append(buf, r.ptr);
    return *this;
}

Writer& Writer::value(uint64_t n) {
    separate();
    char buf[24];
    auto r = std::to_chars(buf, buf + sizeof buf, n);
    out_.append(buf, r.ptr);
    return *this;
}

Writer& Writer::value(int64_t n) {
    separate();
    char buf[24];
    auto r = std::to_chars(buf, buf + sizeof buf, n);
    out_.append(buf, r.ptr);
    return *this;
}

Writer& Writer::raw_number(std::string_view token) {
    separate();
    out_.append(token);
    return *this;
}

Writer& Writer::null() {
    separate();
    out_.append("null");
    return *this;
}

}  // namespace hl::json
