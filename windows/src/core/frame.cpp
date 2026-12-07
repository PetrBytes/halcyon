#include "frame.h"

namespace hl {

void FrameDecoder::encode_into(Bytes& out, ByteView payload) {
    uint32_t n = static_cast<uint32_t>(payload.size());
    out.push_back(static_cast<uint8_t>(n >> 24));
    out.push_back(static_cast<uint8_t>(n >> 16));
    out.push_back(static_cast<uint8_t>(n >> 8));
    out.push_back(static_cast<uint8_t>(n));
    out.insert(out.end(), payload.begin(), payload.end());
}

Bytes FrameDecoder::encode(ByteView payload) {
    Bytes out;
    out.reserve(payload.size() + 4);
    encode_into(out, payload);
    return out;
}

}  // namespace hl
