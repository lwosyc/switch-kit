#include "audio_proto.hpp"

#include <cassert>
#include <cstring>
#include <iostream>
#include <vector>

int main() {
    // 1. Test PcmRingBuffer wrap-around and overrun drop-oldest
    switchkit::PcmRingBuffer rb(16);
    uint8_t a[12] = {1,2,3,4,5,6,7,8,9,10,11,12};
    rb.push(a, sizeof(a));
    assert(rb.available() == 12);

    uint8_t b[8] = {13,14,15,16,17,18,19,20};
    rb.push(b, sizeof(b));
    assert(rb.available() == 16); // oldest 4 bytes dropped

    uint8_t out[16]{};
    rb.pop(out, 16);
    assert(out[0] == 5 && out[15] == 20);
    assert(rb.available() == 0);

    // 2. Test RMS calculation
    uint8_t silence[8]{};
    assert(switchkit::PcmRingBuffer::compute_rms_s16le(silence, sizeof(silence)) == 0.0f);

    // 3. Test SysDvrAudioParser with garbage prefix + split packets
    switchkit::SysDvrAudioParser parser;
    std::vector<uint8_t> stream;
    // garbage prefix
    stream.push_back(0x11);
    stream.push_back(0x22);
    stream.push_back(0x33);
    // valid header: magic 0xCCCCCCCC, size=4, ts=0, meta=0, slot=0xff
    uint8_t hdr[18]{};
    hdr[0] = 0xCC; hdr[1] = 0xCC; hdr[2] = 0xCC; hdr[3] = 0xCC;
    hdr[4] = 4;    hdr[5] = 0;    hdr[6] = 0;    hdr[7] = 0;
    hdr[17] = 0xFF;
    stream.insert(stream.end(), hdr, hdr + 18);
    stream.push_back(0x10);
    stream.push_back(0x20);
    stream.push_back(0x30);
    stream.push_back(0x40);

    std::vector<uint8_t> captured;
    size_t count = 0;
    // feed in 2 chunks to verify cross-chunk buffering
    count += parser.feed(stream.data(), 10, [&](const uint8_t* p, size_t n) {
        captured.insert(captured.end(), p, p + n);
    });
    count += parser.feed(stream.data() + 10, stream.size() - 10, [&](const uint8_t* p, size_t n) {
        captured.insert(captured.end(), p, p + n);
    });
    assert(count == 1);
    assert(captured.size() == 4);
    assert(captured[0] == 0x10 && captured[3] == 0x40);

    auto hs = switchkit::make_sysdvr_audio_handshake();
    assert(hs[0] == 0xAA && hs[3] == 0xAA && hs[4] == 0x02);

    std::cout << "ALL SWITCHKIT AUDIO PROTO TESTS PASSED\n";
    return 0;
}
