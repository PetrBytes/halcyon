// Length-prefixed frames: a 4-byte big-endian length, then that many bytes.
#pragma once

#include "bytes.h"

namespace hl {

class FrameDecoder {
public:
    enum class Status { Ok, Empty, TooLarge };

    explicit FrameDecoder(size_t max_frame) : max_frame_(max_frame) {}

    /// Adds received bytes and calls `sink(ByteView)` for every complete frame, in order.
    /// A length of zero, or one over the limit, fails as soon as the 4 header bytes are in:
    /// nothing of an oversized frame is ever buffered. After a failure the decoder stays
    /// failed. `sink` may return false to stop early (the rest stays buffered).
    template <typename Sink>
    Status feed(ByteView bytes, Sink&& sink) {
        if (failed_ != Status::Ok) return failed_;
        buffer_.insert(buffer_.end(), bytes.begin(), bytes.end());
        size_t offset = 0;
        while (buffer_.size() - offset >= 4) {
            const uint8_t* p = buffer_.data() + offset;
            size_t length = size_t(p[0]) << 24 | size_t(p[1]) << 16 | size_t(p[2]) << 8 | size_t(p[3]);
            if (length == 0) {
                failed_ = Status::Empty;
                break;
            }
            if (length > max_frame_) {
                failed_ = Status::TooLarge;
                break;
            }
            if (buffer_.size() - offset - 4 < length) break;
            // Copy the frame out so the sink can't be handed memory that later moves.
            Bytes frame(p + 4, p + 4 + length);
            offset += 4 + length;
            if (!sink(ByteView(frame))) break;
        }
        if (failed_ != Status::Ok) {
            buffer_.clear();
            buffer_.shrink_to_fit();
            return failed_;
        }
        buffer_.erase(buffer_.begin(), buffer_.begin() + static_cast<ptrdiff_t>(offset));
        return Status::Ok;
    }

    size_t buffered() const { return buffer_.size(); }

    /// Header + payload.
    static Bytes encode(ByteView payload);
    static void encode_into(Bytes& out, ByteView payload);

private:
    size_t max_frame_;
    Bytes buffer_;
    Status failed_ = Status::Ok;
};

}  // namespace hl
