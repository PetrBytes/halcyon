// A deliberately small and strict JSON reader and writer.
//
// The reader takes bytes from the network, so it is written to be boring: no recursion
// beyond a fixed depth, a cap on the number of values, no extensions (comments, trailing
// commas, NaN), strings must be valid UTF-8, and duplicate keys are an error so that two
// parsers can never disagree about what a message says.
#pragma once

#include <cstdint>
#include <optional>
#include <string>
#include <string_view>
#include <utility>
#include <vector>

namespace hl::json {

enum class Type : uint8_t { Null, Bool, Number, String, Array, Object };

struct Value {
    Type type = Type::Null;
    bool boolean = false;
    double number = 0;
    /// String: the decoded text. Number: the token exactly as it was written.
    std::string string;
    std::vector<Value> items;
    std::vector<std::pair<std::string, Value>> members;

    bool is_object() const { return type == Type::Object; }
    bool is_array() const { return type == Type::Array; }

    const Value* find(std::string_view key) const;
    /// The member's text if it is a string, else nullptr.
    const std::string* string_at(std::string_view key) const;
    std::optional<double> number_at(std::string_view key) const;
    std::optional<bool> bool_at(std::string_view key) const;
};

struct Limits {
    size_t max_depth = 8;
    size_t max_values = 512;
};

/// Parses one JSON document whose top level is an object. False on anything malformed.
bool parse(std::string_view text, Value& out, const Limits& limits = {});

/// Builds JSON text. Commas and quoting are handled; the caller keeps begin/end balanced.
class Writer {
public:
    Writer& begin_object();
    Writer& end_object();
    Writer& begin_array();
    Writer& end_array();
    Writer& key(std::string_view name);
    Writer& value(std::string_view text);
    Writer& value(const char* text) { return value(std::string_view(text)); }
    Writer& value(const std::string& text) { return value(std::string_view(text)); }
    Writer& value(bool b);
    Writer& value(double d);
    Writer& value(uint64_t n);
    Writer& value(int64_t n);
    Writer& value(int n) { return value(static_cast<int64_t>(n)); }
    Writer& value(unsigned n) { return value(static_cast<uint64_t>(n)); }
    /// A number token that was already validated by the parser (see Value::string).
    Writer& raw_number(std::string_view token);
    Writer& null();

    template <typename T>
    Writer& field(std::string_view name, const T& v) {
        key(name);
        return value(v);
    }

    const std::string& str() const { return out_; }
    std::string take() { return std::move(out_); }

private:
    void separate();
    std::string out_;
    std::vector<bool> first_;
    bool after_key_ = false;
};

/// Appends `text` as a quoted JSON string. Invalid UTF-8 becomes U+FFFD so the output is
/// always something a strict decoder accepts.
void quote(std::string& out, std::string_view text);

}  // namespace hl::json
