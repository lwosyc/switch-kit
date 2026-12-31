#pragma once

#include "i18n.hpp"

#include <atomic>
#include <cstdint>
#include <string>
#include <vector>

namespace switchkit {

struct AudioInputDevice {
    uint32_t device_id = 0;
    std::string uid;
    std::string name;
};

enum class AudioBridgeMode {
    LineIn = 0,
    SysDvrTcp = 1,
};

std::vector<AudioInputDevice> list_input_audio_devices();

class AudioBridge {
public:
    AudioBridge();
    ~AudioBridge();

    bool start_line_in(const std::string& input_uid, Lang lang, std::string& err_out);
    bool start_sysdvr_tcp(const std::string& ip, uint16_t port, Lang lang, std::string& err_out);
    void stop();

    bool is_running() const { return running_.load(); }
    void set_gain(float g) { gain_.store(g); }
    float gain() const { return gain_.load(); }
    float peak_level() const { return peak_.load(); }
    std::string status_text() const;

private:
    struct Impl;
    Impl* impl_ = nullptr;
    std::atomic<bool> running_{false};
    std::atomic<float> gain_{1.0f};
    std::atomic<float> peak_{0.0f};
};

} // namespace switchkit
