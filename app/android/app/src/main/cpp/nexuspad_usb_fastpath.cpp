#include <jni.h>
#include <android/log.h>
#include <errno.h>
#include <fcntl.h>
#include <pthread.h>
#include <sched.h>
#include <sys/resource.h>
#include <unistd.h>

#include <chrono>
#include <array>
#include <condition_variable>
#include <cstdint>
#include <cstring>
#include <mutex>
#include <thread>
#include <vector>

namespace {

constexpr int64_t kPeriodNs = 1'000'000;

struct MotionSampleV1Wire {
    uint8_t flags;
    uint32_t sequence;
    uint64_t sample_time_micros;
    std::array<int16_t, 3> gyro;
    std::array<int16_t, 3> acceleration;
    uint8_t calibration;
    uint8_t precision;
};

constexpr void put_u16(std::array<uint8_t, 31>& target, size_t offset, uint16_t value) {
    target[offset] = static_cast<uint8_t>(value >> 8);
    target[offset + 1] = static_cast<uint8_t>(value);
}

constexpr void put_u32(std::array<uint8_t, 31>& target, size_t offset, uint32_t value) {
    for (size_t index = 0; index < 4; ++index) {
        target[offset + index] = static_cast<uint8_t>(value >> ((3 - index) * 8));
    }
}

constexpr void put_u64(std::array<uint8_t, 31>& target, size_t offset, uint64_t value) {
    for (size_t index = 0; index < 8; ++index) {
        target[offset + index] = static_cast<uint8_t>(value >> ((7 - index) * 8));
    }
}

constexpr std::array<uint8_t, 31> encode_motion_v1(const MotionSampleV1Wire& sample) {
    std::array<uint8_t, 31> frame{};
    frame[0] = 0x06;
    put_u16(frame, 1, 28);
    frame[3] = 0x01;
    frame[4] = sample.flags;
    put_u32(frame, 5, sample.sequence);
    put_u64(frame, 9, sample.sample_time_micros);
    for (size_t index = 0; index < 3; ++index) {
        put_u16(frame, 17 + index * 2, static_cast<uint16_t>(sample.gyro[index]));
        put_u16(frame, 23 + index * 2, static_cast<uint16_t>(sample.acceleration[index]));
    }
    frame[29] = sample.calibration;
    frame[30] = sample.precision;
    return frame;
}

constexpr MotionSampleV1Wire kMotionGoldenSample{
    0x03,
    0x01020304,
    0x0102030405060708ULL,
    {4096, -2048, 1024},
    {2512, -1024, 128},
    2,
    1,
};

constexpr auto kMotionGolden = encode_motion_v1(kMotionGoldenSample);
static_assert(kMotionGolden[0] == 0x06 && kMotionGolden[2] == 0x1c);
static_assert(kMotionGolden[17] == 0x10 && kMotionGolden[19] == 0xf8);
static_assert(kMotionGolden[23] == 0x09 && kMotionGolden[24] == 0xd0);
static_assert(kMotionGolden[29] == 0x02 && kMotionGolden[30] == 0x01);

std::mutex g_lock;
std::condition_variable g_cv;
std::thread g_thread;
std::vector<uint8_t> g_latest_frame;
std::vector<uint8_t> g_latest_motion_frame;
std::vector<uint8_t> g_latest_touch_frame;
uint64_t g_latest_seq = 0;
int g_fd = -1;
bool g_running = false;
bool g_enabled = false;

bool write_all(int fd, const uint8_t* data, size_t len) {
    size_t offset = 0;
    while (offset < len) {
        ssize_t written = write(fd, data + offset, len - offset);
        if (written > 0) {
            offset += static_cast<size_t>(written);
            continue;
        }
        if (written < 0 && errno == EINTR) {
            continue;
        }
        return false;
    }
    return true;
}

void boost_thread() {
    pthread_setname_np(pthread_self(), "NPUsbFastTx");
    setpriority(PRIO_PROCESS, 0, -20);

    sched_param param{};
    param.sched_priority = 2;
    sched_setscheduler(0, SCHED_FIFO, &param);
}

void tx_loop() {
    boost_thread();

    uint64_t sent_seq = 0;
    auto next_repeat = std::chrono::steady_clock::now();

    while (true) {
        std::vector<uint8_t> frame;
        uint64_t seq = 0;
        int fd = -1;
        bool fresh = false;

        {
            std::unique_lock<std::mutex> lock(g_lock);
            g_cv.wait(lock, [&] {
                return !g_running || (g_enabled && g_fd >= 0 && !g_latest_frame.empty());
            });
            if (!g_running) {
                break;
            }

            auto now = std::chrono::steady_clock::now();
            if (g_latest_seq == sent_seq && now < next_repeat) {
                g_cv.wait_until(lock, next_repeat, [&] {
                    return !g_running || !g_enabled || g_latest_seq != sent_seq;
                });
                if (!g_running) {
                    break;
                }
                if (!g_enabled || g_fd < 0 || g_latest_frame.empty()) {
                    continue;
                }
            }

            fresh = g_latest_seq != sent_seq;
            frame = g_latest_frame;
            frame.insert(frame.end(), g_latest_motion_frame.begin(), g_latest_motion_frame.end());
            frame.insert(frame.end(), g_latest_touch_frame.begin(), g_latest_touch_frame.end());
            seq = g_latest_seq;
            fd = g_fd;
        }

        if (fd < 0 || frame.empty()) {
            continue;
        }

        if (write_all(fd, frame.data(), frame.size())) {
            sent_seq = seq;
        } else {
            if (errno == EBADF || errno == ENODEV || errno == EPIPE) {
                std::lock_guard<std::mutex> lock(g_lock);
                g_enabled = false;
            }
        }

        auto after_write = std::chrono::steady_clock::now();
        if (fresh) {
            next_repeat = after_write + std::chrono::nanoseconds(kPeriodNs);
        } else {
            next_repeat += std::chrono::nanoseconds(kPeriodNs);
            if (next_repeat <= after_write) {
                next_repeat = after_write + std::chrono::nanoseconds(kPeriodNs);
            }
        }
    }
}

void stop_locked() {
    g_running = false;
    g_enabled = false;
    if (g_fd >= 0) {
        close(g_fd);
        g_fd = -1;
    }
    g_latest_frame.clear();
    g_latest_motion_frame.clear();
    g_latest_touch_frame.clear();
    g_latest_seq++;
}

} // namespace

extern "C" JNIEXPORT jboolean JNICALL
Java_com_nexuspad_nexuspad_1app_UsbHostPlugin_nativeStartGamepadTx(
    JNIEnv*, jobject, jint fd) {
    std::thread old_thread;
    {
        std::lock_guard<std::mutex> lock(g_lock);
        stop_locked();
        if (g_thread.joinable()) {
            old_thread = std::move(g_thread);
        }
    }
    g_cv.notify_all();
    if (old_thread.joinable()) {
        old_thread.join();
    }

    int dup_fd = dup(fd);
    close(fd);
    if (dup_fd < 0) {
        __android_log_print(ANDROID_LOG_WARN, "NexusPadUsb", "dup(fd) failed: %s", strerror(errno));
        return JNI_FALSE;
    }

    {
        std::lock_guard<std::mutex> lock(g_lock);
        g_fd = dup_fd;
        g_running = true;
        g_enabled = false;
        g_latest_frame.clear();
        g_latest_motion_frame.clear();
        g_latest_touch_frame.clear();
        g_latest_seq = 0;
        g_thread = std::thread(tx_loop);
    }
    return JNI_TRUE;
}

extern "C" JNIEXPORT void JNICALL
Java_com_nexuspad_nexuspad_1app_UsbHostPlugin_nativeStopGamepadTx(
    JNIEnv*, jobject) {
    std::thread old_thread;
    {
        std::lock_guard<std::mutex> lock(g_lock);
        stop_locked();
        if (g_thread.joinable()) {
            old_thread = std::move(g_thread);
        }
    }
    g_cv.notify_all();
    if (old_thread.joinable()) {
        old_thread.join();
    }
}

extern "C" JNIEXPORT void JNICALL
Java_com_nexuspad_nexuspad_1app_UsbHostPlugin_nativeSetGamepadTxEnabled(
    JNIEnv*, jobject, jboolean enabled) {
    {
        std::lock_guard<std::mutex> lock(g_lock);
        g_enabled = enabled == JNI_TRUE;
        if (!g_enabled) {
            g_latest_frame.clear();
            g_latest_motion_frame.clear();
            g_latest_touch_frame.clear();
        }
    }
    g_cv.notify_all();
}

extern "C" JNIEXPORT jboolean JNICALL
Java_com_nexuspad_nexuspad_1app_UsbHostPlugin_nativePublishGamepadFrame(
    JNIEnv* env, jobject, jbyteArray frame) {
    if (frame == nullptr) {
        return JNI_FALSE;
    }
    jsize len = env->GetArrayLength(frame);
    if (len <= 0 || len > 1024) {
        return JNI_FALSE;
    }

    std::vector<uint8_t> next(static_cast<size_t>(len));
    env->GetByteArrayRegion(frame, 0, len, reinterpret_cast<jbyte*>(next.data()));

    {
        std::lock_guard<std::mutex> lock(g_lock);
        if (!g_running || g_fd < 0 || !g_enabled) {
            return JNI_FALSE;
        }
        g_latest_frame = std::move(next);
        if (g_latest_frame.size() < 16 || g_latest_frame[0] != 0x03 ||
            g_latest_frame[15] != 0x01) {
            g_latest_motion_frame.clear();
        }
        g_latest_seq++;
    }
    g_cv.notify_one();
    return JNI_TRUE;
}

extern "C" JNIEXPORT jboolean JNICALL
Java_com_nexuspad_nexuspad_1app_UsbHostPlugin_nativePublishTouchFrame(
    JNIEnv* env, jobject, jbyteArray frame) {
    if (frame == nullptr) {
        return JNI_FALSE;
    }
    jsize len = env->GetArrayLength(frame);
    if (len != 25) {
        return JNI_FALSE;
    }

    std::vector<uint8_t> next(static_cast<size_t>(len));
    env->GetByteArrayRegion(frame, 0, len, reinterpret_cast<jbyte*>(next.data()));
    if (next[0] != 0x09 || next[1] != 0x00 || next[2] != 0x16) {
        return JNI_FALSE;
    }

    {
        std::lock_guard<std::mutex> lock(g_lock);
        if (!g_running || g_fd < 0 || !g_enabled || g_latest_frame.empty()) {
            return JNI_FALSE;
        }
        g_latest_touch_frame = std::move(next);
        g_latest_seq++;
    }
    g_cv.notify_one();
    return JNI_TRUE;
}

extern "C" JNIEXPORT jboolean JNICALL
Java_com_nexuspad_nexuspad_1app_UsbHostPlugin_nativePublishMotionFrame(
    JNIEnv* env, jobject, jbyteArray frame) {
    if (frame == nullptr) {
        return JNI_FALSE;
    }
    jsize len = env->GetArrayLength(frame);
    if (len != 31) {
        return JNI_FALSE;
    }

    std::vector<uint8_t> next(static_cast<size_t>(len));
    env->GetByteArrayRegion(frame, 0, len, reinterpret_cast<jbyte*>(next.data()));
    if (next[0] != 0x06 || next[1] != 0x00 || next[2] != 0x1c) {
        return JNI_FALSE;
    }

    {
        std::lock_guard<std::mutex> lock(g_lock);
        if (!g_running || g_fd < 0 || !g_enabled || g_latest_frame.empty()) {
            return JNI_FALSE;
        }
        g_latest_motion_frame = std::move(next);
        g_latest_seq++;
    }
    g_cv.notify_one();
    return JNI_TRUE;
}
