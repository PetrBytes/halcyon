// The parts of crypto.h that are built from the primitives rather than being primitives.
#include <algorithm>

#include "crypto.h"

namespace hl::crypto {

Bytes random_bytes(size_t n) {
    Bytes out(n);
    if (n > 0) random_bytes(out.data(), n);
    return out;
}

uint32_t random_below(uint32_t bound) {
    if (bound <= 1) return 0;
    // Reject the few values that would make some results more likely than others.
    uint32_t threshold = (0u - bound) % bound;
    for (;;) {
        uint32_t v = 0;
        random_bytes(reinterpret_cast<uint8_t*>(&v), sizeof v);
        if (v >= threshold) return v % bound;
    }
}

Bytes hkdf_sha256(ByteView ikm, ByteView salt, ByteView info, size_t length) {
    static const uint8_t zeros[32] = {};
    Key32 prk = hmac_sha256(salt.empty() ? ByteView(zeros, sizeof zeros) : salt, ikm);
    Bytes okm;
    okm.reserve(length);
    Key32 block{};
    size_t block_size = 0;
    Bytes input;
    for (uint8_t counter = 1; okm.size() < length && counter != 0; counter++) {
        input.assign(block.begin(), block.begin() + static_cast<ptrdiff_t>(block_size));
        append(input, info);
        input.push_back(counter);
        block = hmac_sha256(prk, input);
        block_size = block.size();
        size_t take = std::min(block.size(), length - okm.size());
        okm.insert(okm.end(), block.begin(), block.begin() + static_cast<ptrdiff_t>(take));
    }
    secure_zero(prk.data(), prk.size());
    secure_zero(block.data(), block.size());
    secure_zero(input.data(), input.size());
    return okm;
}

}  // namespace hl::crypto
