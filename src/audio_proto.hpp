#pragma once

#include <algorithm>
#include <array>
#include <cmath>
#include <cstdint>
#include <cstring>
#include <mutex>
#include <vector>

namespace switchkit {

class PcmRingBuffer {
public:
    explicit PcmRingBuffer(size_t capacity_bytes = 48000 * 4 / 5) // ~200 ms stereo S16LE @ 48kHz
        : buf_(capacity_bytes, 0), capacity_(capacity_bytes) {}

    void clear() {
        std::lock_guard<std::mutex> lk(mu_);
        read_pos_ = 0;
        write_pos_ = 0;
        size_ = 0;
    }

    size_t push(const uint8_t* data, size_t len) {
        if (!data || len == 0 || capacity_ == 0) return 0;
        std::lock_guard<std::mutex> lk(mu_);
        if (len >= capacity_) {
            data += (len - capacity_);
            len = capacity_;
            std::memcpy(buf_.data(), data, capacity_);
            read_pos_ = 0;
            write_pos_ = 0;
            size_ = capacity_;
            return len;
        }
        size_t free_space = capacity_ - size_;
        if (len > free_space) {
            size_t drop = len - free_space;
            read_pos_ = (read_pos_ + drop) % capacity_;
            size_ -= drop;
        }
        size_t first = std::min(len, capacity_ - write_pos_);
        std::memcpy(buf_.data() + write_pos_, data, first);
        if (first < len) {
            std::memcpy(buf_.data(), data + first, len - first);
        }
        write_pos_ = (write_pos_ + len) % capacity_;
        size_ += len;
        return len;
    }

    size_t pop(uint8_t* out, size_t len) {
        if (!out || len == 0) return 0;
        std::lock_guard<std::mutex> lk(mu_);
        size_t n = std::min(len, size_);
        size_t first = std::min(n, capacity_ - read_pos_);
        std::memcpy(out, buf_.data() + read_pos_, first);
        if (first < n) {
            std::memcpy(out + first, buf_.data(), n - first);
        }
        read_pos_ = (read_pos_ + n) % capacity_;
        size_ -= n;
        if (n < len) {
            std::memset(out + n, 0, len - n);
        }
        return n;
    }

    size_t available() const {
        std::lock_guard<std::mutex> lk(mu_);
        return size_;
    }

    static float compute_rms_s16le(const uint8_t* data, size_t len) {
        size_t samples = len / 2;
        if (samples == 0) return 0.0f;
        double sum_sq = 0.0;
        for (size_t i = 0; i < samples; ++i) {
            int16_t s = static_cast<int16_t>(static_cast<uint16_t>(data[i * 2]) |
                                             (static_cast<uint16_t>(data[i * 2 + 1]) << 8));
            double norm = static_cast<double>(s) / 32768.0;
            sum_sq += norm * norm;
        }
        return static_cast<float>(std::min(1.0, std::sqrt(sum_sq / static_cast<double>(samples))));
    }

private:
    mutable std::mutex mu_;
    std::vector<uint8_t> buf_;
    size_t capacity_ = 0;
    size_t read_pos_ = 0;
    size_t write_pos_ = 0;
    size_t size_ = 0;
};

struct SysDvrPacketHeader {
    uint32_t magic = 0;
    uint32_t data_size = 0;
    uint64_t timestamp = 0;
    uint8_t meta = 0;
    uint8_t replay_slot = 0;
};

inline std::array<uint8_t, 16> make_sysdvr_audio_handshake() {
    // SysDVR protocol handshake: magic 0xAAAAAAAA, audio-only batching/flags
    std::array<uint8_t, 16> pkt{};
    pkt[0] = 0xAA; pkt[1] = 0xAA; pkt[2] = 0xAA; pkt[3] = 0xAA;
    pkt[4] = 0x02; // audio channel bit
    return pkt;
}

class SysDvrAudioParser {
public:
    static constexpr uint32_t kPacketMagic = 0xCCCCCCCCu;
    static constexpr size_t kHeaderSize = 18;
    static constexpr size_t kMaxPayload = 256 * 1024;

    void reset() { acc_.clear(); }

    template <typename Callback>
    size_t feed(const uint8_t* data, size_t len, Callback&& on_payload) {
        if (!data || len == 0) return 0;
        acc_.insert(acc_.end(), data, data + len);
        size_t packets = 0;

        while (acc_.size() >= kHeaderSize) {
            uint32_t magic = read_u32(acc_.data());
            if (magic != kPacketMagic) {
                // Resync to next 0xCC byte sequence
                size_t shift = 1;
                while (shift + 4 <= acc_.size() && read_u32(acc_.data() + shift) != kPacketMagic) {
                    ++shift;
                }
                if (shift + 4 > acc_.size()) {
                    // Keep at most 3 trailing bytes in case magic spans chunks
                    size_t keep = std::min<size_t>(3, acc_.size());
                    acc_.erase(acc_.begin(), acc_.end() - static_cast<std::ptrdiff_t>(keep));
                    break;
                }
                acc_.erase(acc_.begin(), acc_.begin() + static_cast<std::ptrdiff_t>(shift));
                if (acc_.size() < kHeaderSize) break;
            }

            uint32_t dsize = read_u32(acc_.data() + 4);
            if (dsize > kMaxPayload) {
                acc_.erase(acc_.begin(), acc_.begin() + 4);
                continue;
            }
            if (acc_.size() < kHeaderSize + dsize) {
                break;
            }

            if (dsize > 0) {
                on_payload(acc_.data() + kHeaderSize, dsize);
            }
            acc_.erase(acc_.begin(), acc_.begin() + static_cast<std::ptrdiff_t>(kHeaderSize + dsize));
            ++packets;
        }
        return packets;
    }

private:
    static uint32_t read_u32(const uint8_t* p) {
        return static_cast<uint32_t>(p[0]) |
               (static_cast<uint32_t>(p[1]) << 8) |
               (static_cast<uint32_t>(p[2]) << 16) |
               (static_cast<uint32_t>(p[3]) << 24);
    }

    std::vector<uint8_t> acc_;
};

} // namespace switchkit
