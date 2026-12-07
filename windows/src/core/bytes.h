// Small byte helpers shared by everything in core/. Portable C++20, no Windows headers.
#pragma once

#include <cstddef>
#include <cstdint>
#include <span>
#include <string>
#include <string_view>
#include <vector>

namespace hl {

using Bytes = std::vector<uint8_t>;
using ByteView = std::span<const uint8_t>;

inline ByteView view(std::string_view s) {
    return {reinterpret_cast<const uint8_t*>(s.data()), s.size()};
}
inline std::string_view text(ByteView b) {
    return {reinterpret_cast<const char*>(b.data()), b.size()};
}
inline void append(Bytes& out, ByteView more) { out.insert(out.end(), more.begin(), more.end()); }
inline void append(Bytes& out, std::string_view more) { append(out, view(more)); }

std::string to_hex(ByteView bytes);
/// Lowercase or uppercase hex, even length. False on anything else.
bool from_hex(std::string_view hex, Bytes& out);

std::string base64_encode(ByteView bytes);
/// Strict standard base64: padding required, no whitespace, no stray bits.
/// Fails when the decoded size would exceed max_len.
bool base64_decode(std::string_view text, Bytes& out, size_t max_len);

/// Comparison whose timing doesn't depend on where the inputs differ.
bool ct_equal(ByteView a, ByteView b);

/// Overwrites memory in a way the optimiser won't remove.
void secure_zero(void* p, size_t n);

/// True when `s` is well-formed UTF-8 (no overlongs, no surrogates, nothing past U+10FFFF).
bool valid_utf8(std::string_view s);

}  // namespace hl
