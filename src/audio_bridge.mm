#import <AudioToolbox/AudioToolbox.h>
#import <CoreAudio/CoreAudio.h>
#import <Foundation/Foundation.h>

#include "audio_bridge.hpp"
#include "audio_proto.hpp"

#include <arpa/inet.h>
#include <errno.h>
#include <fcntl.h>
#include <netinet/in.h>
#include <poll.h>
#include <sys/socket.h>
#include <unistd.h>

#include <algorithm>
#include <cstring>
#include <mutex>
#include <thread>

namespace switchkit {

namespace {

constexpr size_t kNumBuffers = 4;
constexpr UInt32 kBufferBytes = 1920; // 10ms @ 48kHz stereo S16LE (480 frames * 4 bytes)

AudioStreamBasicDescription make_pcm_format() {
    AudioStreamBasicDescription fmt{};
    fmt.mSampleRate = 48000.0;
    fmt.mFormatID = kAudioFormatLinearPCM;
    fmt.mFormatFlags = kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked;
    fmt.mBytesPerPacket = 4;
    fmt.mFramesPerPacket = 1;
    fmt.mBytesPerFrame = 4;
    fmt.mChannelsPerFrame = 2;
    fmt.mBitsPerChannel = 16;
    return fmt;
}

} // namespace

std::vector<AudioInputDevice> list_input_audio_devices() {
    std::vector<AudioInputDevice> out;

    AudioObjectPropertyAddress prop = {
        kAudioHardwarePropertyDevices,
        kAudioObjectPropertyScopeGlobal,
        kAudioObjectPropertyElementMain
    };
    UInt32 dataSize = 0;
    if (AudioObjectGetPropertyDataSize(kAudioObjectSystemObject, &prop, 0, nullptr, &dataSize) != noErr ||
        dataSize == 0) {
        return out;
    }

    std::vector<AudioDeviceID> devs(dataSize / sizeof(AudioDeviceID));
    if (AudioObjectGetPropertyData(kAudioObjectSystemObject, &prop, 0, nullptr, &dataSize, devs.data()) != noErr) {
        return out;
    }

    for (AudioDeviceID dev : devs) {
        AudioObjectPropertyAddress cfgProp = {
            kAudioDevicePropertyStreamConfiguration,
            kAudioDevicePropertyScopeInput,
            kAudioObjectPropertyElementMain
        };
        UInt32 cfgSize = 0;
        if (AudioObjectGetPropertyDataSize(dev, &cfgProp, 0, nullptr, &cfgSize) != noErr || cfgSize == 0) {
            continue;
        }
        std::vector<uint8_t> cfgBuf(cfgSize);
        auto* list = reinterpret_cast<AudioBufferList*>(cfgBuf.data());
        if (AudioObjectGetPropertyData(dev, &cfgProp, 0, nullptr, &cfgSize, list) != noErr) {
            continue;
        }
        UInt32 channels = 0;
        for (UInt32 i = 0; i < list->mNumberBuffers; ++i) {
            channels += list->mBuffers[i].mNumberChannels;
        }
        if (channels == 0) continue;

        CFStringRef nameRef = nullptr;
        UInt32 nameSize = sizeof(nameRef);
        AudioObjectPropertyAddress nameProp = {
            kAudioDevicePropertyDeviceNameCFString,
            kAudioObjectPropertyScopeGlobal,
            kAudioObjectPropertyElementMain
        };
        std::string name = "Audio Input";
        if (AudioObjectGetPropertyData(dev, &nameProp, 0, nullptr, &nameSize, &nameRef) == noErr && nameRef) {
            name = [(__bridge NSString*)nameRef UTF8String];
            CFRelease(nameRef);
        }

        CFStringRef uidRef = nullptr;
        UInt32 uidSize = sizeof(uidRef);
        AudioObjectPropertyAddress uidProp = {
            kAudioDevicePropertyDeviceUID,
            kAudioObjectPropertyScopeGlobal,
            kAudioObjectPropertyElementMain
        };
        std::string uid;
        if (AudioObjectGetPropertyData(dev, &uidProp, 0, nullptr, &uidSize, &uidRef) == noErr && uidRef) {
            uid = [(__bridge NSString*)uidRef UTF8String];
            CFRelease(uidRef);
        }

        if (!uid.empty()) {
            out.push_back({static_cast<uint32_t>(dev), uid, name});
        }
    }
    return out;
}

struct AudioBridge::Impl {
    PcmRingBuffer ring;
    AudioQueueRef inQueue = nullptr;
    AudioQueueRef outQueue = nullptr;
    std::thread netThread;
    std::atomic<int> sockFd{-1};
    std::mutex statusMu;
    std::string status;
    std::atomic<bool>* runningPtr = nullptr;
    std::atomic<float>* gainPtr = nullptr;
    std::atomic<float>* peakPtr = nullptr;

    void set_status(const std::string& s) {
        std::lock_guard<std::mutex> lk(statusMu);
        status = s;
    }

    static void input_cb(void* userData,
                         AudioQueueRef inAQ,
                         AudioQueueBufferRef inBuffer,
                         const AudioTimeStamp*,
                         UInt32,
                         const AudioStreamPacketDescription*) {
        auto* self = static_cast<Impl*>(userData);
        if (!self->runningPtr->load()) return;
        if (inBuffer->mAudioDataByteSize > 0) {
            const auto* bytes = static_cast<const uint8_t*>(inBuffer->mAudioData);
            self->ring.push(bytes, inBuffer->mAudioDataByteSize);
            self->peakPtr->store(PcmRingBuffer::compute_rms_s16le(bytes, inBuffer->mAudioDataByteSize));
        }
        AudioQueueEnqueueBuffer(inAQ, inBuffer, 0, nullptr);
    }

    static void output_cb(void* userData, AudioQueueRef outAQ, AudioQueueBufferRef outBuffer) {
        auto* self = static_cast<Impl*>(userData);
        if (!self->runningPtr->load()) return;
        auto* dst = static_cast<uint8_t*>(outBuffer->mAudioData);
        self->ring.pop(dst, kBufferBytes);

        float g = self->gainPtr->load();
        if (std::abs(g - 1.0f) > 0.01f) {
            auto* samples = reinterpret_cast<int16_t*>(dst);
            size_t count = kBufferBytes / 2;
            for (size_t i = 0; i < count; ++i) {
                float scaled = static_cast<float>(samples[i]) * g;
                scaled = std::max(-32768.0f, std::min(32767.0f, scaled));
                samples[i] = static_cast<int16_t>(scaled);
            }
        }
        outBuffer->mAudioDataByteSize = kBufferBytes;
        AudioQueueEnqueueBuffer(outAQ, outBuffer, 0, nullptr);
    }

    bool start_output_queue(std::string& err_out) {
        AudioStreamBasicDescription fmt = make_pcm_format();
        OSStatus st = AudioQueueNewOutput(&fmt, output_cb, this, nullptr, nullptr, 0, &outQueue);
        if (st != noErr || !outQueue) {
            err_out = "AudioQueueNewOutput failed (" + std::to_string(st) + ")";
            return false;
        }
        for (size_t i = 0; i < kNumBuffers; ++i) {
            AudioQueueBufferRef buf = nullptr;
            if (AudioQueueAllocateBuffer(outQueue, kBufferBytes, &buf) != noErr || !buf) {
                err_out = "AudioQueueAllocateBuffer(out) failed";
                return false;
            }
            std::memset(buf->mAudioData, 0, kBufferBytes);
            buf->mAudioDataByteSize = kBufferBytes;
            AudioQueueEnqueueBuffer(outQueue, buf, 0, nullptr);
        }
        st = AudioQueueStart(outQueue, nullptr);
        if (st != noErr) {
            err_out = "AudioQueueStart(out) failed (" + std::to_string(st) + ")";
            return false;
        }
        return true;
    }
};

AudioBridge::AudioBridge() : impl_(new Impl()) {
    impl_->runningPtr = &running_;
    impl_->gainPtr = &gain_;
    impl_->peakPtr = &peak_;
}

AudioBridge::~AudioBridge() {
    stop();
    delete impl_;
}

std::string AudioBridge::status_text() const {
    std::lock_guard<std::mutex> lk(impl_->statusMu);
    return impl_->status;
}

bool AudioBridge::start_line_in(const std::string& input_uid, Lang lang, std::string& err_out) {
    stop();
    err_out.clear();
    impl_->ring.clear();
    running_.store(true);

    AudioStreamBasicDescription fmt = make_pcm_format();
    OSStatus st = AudioQueueNewInput(&fmt, Impl::input_cb, impl_, nullptr, nullptr, 0, &impl_->inQueue);
    if (st != noErr || !impl_->inQueue) {
        running_.store(false);
        err_out = tr(lang, "Не удалось открыть аудиовход CoreAudio", "Failed to open CoreAudio input");
        return false;
    }

    if (!input_uid.empty()) {
        CFStringRef uidRef = CFStringCreateWithCString(kCFAllocatorDefault, input_uid.c_str(), kCFStringEncodingUTF8);
        if (uidRef) {
            AudioQueueSetProperty(impl_->inQueue, kAudioQueueProperty_CurrentDevice, &uidRef, sizeof(uidRef));
            CFRelease(uidRef);
        }
    }

    for (size_t i = 0; i < kNumBuffers; ++i) {
        AudioQueueBufferRef buf = nullptr;
        if (AudioQueueAllocateBuffer(impl_->inQueue, kBufferBytes, &buf) != noErr || !buf) {
            stop();
            err_out = "AudioQueueAllocateBuffer(in) failed";
            return false;
        }
        AudioQueueEnqueueBuffer(impl_->inQueue, buf, 0, nullptr);
    }

    if (!impl_->start_output_queue(err_out)) {
        stop();
        return false;
    }

    st = AudioQueueStart(impl_->inQueue, nullptr);
    if (st != noErr) {
        stop();
        err_out = tr(lang, "Ошибка запуска захвата аудио", "Failed to start audio capture");
        return false;
    }

    impl_->set_status(tr(lang, "Активен: USB / Line-In → выход Mac", "Active: USB / Line-In → Mac output"));
    return true;
}

bool AudioBridge::start_sysdvr_tcp(const std::string& ip, uint16_t port, Lang lang, std::string& err_out) {
    stop();
    err_out.clear();
    impl_->ring.clear();

    sockaddr_in dst{};
    dst.sin_family = AF_INET;
    dst.sin_port = htons(port);
    if (inet_pton(AF_INET, ip.c_str(), &dst.sin_addr) != 1) {
        err_out = tr(lang, "Некорректный IP-адрес Switch", "Invalid Switch IP address");
        return false;
    }

    running_.store(true);
    if (!impl_->start_output_queue(err_out)) {
        stop();
        return false;
    }

    impl_->set_status(tr(lang, "Подключение к SysDVR TCP...", "Connecting to SysDVR TCP..."));
    impl_->netThread = std::thread([this, dst, ip, port, lang]() {
        int fd = ::socket(AF_INET, SOCK_STREAM, 0);
        if (fd < 0) {
            impl_->set_status(tr(lang, "Ошибка создания TCP-сокета", "Failed to create TCP socket"));
            running_.store(false);
            return;
        }
        impl_->sockFd.store(fd);

        timeval tv{5, 0};
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, sizeof(tv));
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, sizeof(tv));

        if (::connect(fd, reinterpret_cast<const sockaddr*>(&dst), sizeof(dst)) != 0) {
            impl_->set_status(std::string(tr(lang, "Не удалось подключиться к ", "Failed to connect to ")) +
                              ip + ":" + std::to_string(port));
            ::close(fd);
            impl_->sockFd.store(-1);
            running_.store(false);
            return;
        }

        // Read SysDVR hello ("SysDVR|03\0") if sent, then send audio-only handshake
        uint8_t hello[32]{};
        ::recv(fd, hello, sizeof(hello), 0);
        auto hs = make_sysdvr_audio_handshake();
        ::send(fd, hs.data(), hs.size(), 0);

        impl_->set_status(std::string(tr(lang, "Активен: SysDVR ", "Active: SysDVR ")) +
                          ip + ":" + std::to_string(port));

        SysDvrAudioParser parser;
        uint8_t rbuf[8192];
        while (running_.load()) {
            pollfd pfd{fd, POLLIN, 0};
            int pr = ::poll(&pfd, 1, 250);
            if (pr < 0) break;
            if (pr == 0) continue;
            ssize_t n = ::recv(fd, rbuf, sizeof(rbuf), 0);
            if (n <= 0) break;
            parser.feed(rbuf, static_cast<size_t>(n), [this](const uint8_t* pcm, size_t plen) {
                impl_->ring.push(pcm, plen);
                peak_.store(PcmRingBuffer::compute_rms_s16le(pcm, plen));
            });
        }

        ::close(fd);
        impl_->sockFd.store(-1);
        if (running_.load()) {
            impl_->set_status(tr(lang, "SysDVR: соединение закрыто", "SysDVR: connection closed"));
            running_.store(false);
        }
    });

    return true;
}

void AudioBridge::stop() {
    running_.store(false);
    peak_.store(0.0f);

    int fd = impl_->sockFd.exchange(-1);
    if (fd >= 0) {
        ::shutdown(fd, SHUT_RDWR);
        ::close(fd);
    }
    if (impl_->netThread.joinable()) {
        impl_->netThread.join();
    }
    if (impl_->inQueue) {
        AudioQueueStop(impl_->inQueue, true);
        AudioQueueDispose(impl_->inQueue, true);
        impl_->inQueue = nullptr;
    }
    if (impl_->outQueue) {
        AudioQueueStop(impl_->outQueue, true);
        AudioQueueDispose(impl_->outQueue, true);
        impl_->outQueue = nullptr;
    }
}

} // namespace switchkit
