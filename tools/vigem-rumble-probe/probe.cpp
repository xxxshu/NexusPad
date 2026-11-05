#define WIN32_LEAN_AND_MEAN
#define NOMINMAX
#include <Windows.h>
#include <Xinput.h>
#include <hidsdi.h>
#include <setupapi.h>

#include <ViGEm/Client.h>

#include <algorithm>
#include <atomic>
#include <chrono>
#include <condition_variable>
#include <cstdint>
#include <cwctype>
#include <iomanip>
#include <iostream>
#include <mutex>
#include <set>
#include <sstream>
#include <string>
#include <thread>
#include <utility>
#include <vector>

namespace {

using Clock = std::chrono::steady_clock;
using namespace std::chrono_literals;

constexpr const char* kSdkCommit = "b66d02d57e32cc8595369c53418b843e958649b4";
constexpr const char* kTouchCaseVersion = "ds4-touch-v1.1";
constexpr std::uint8_t kXboxLarge = 0x52;
constexpr std::uint8_t kXboxSmall = 0xA7;
constexpr std::uint8_t kDs4Large = 0x61;
constexpr std::uint8_t kDs4Small = 0xB2;

std::string vigem_error(VIGEM_ERROR error);

struct MotorSample {
    std::uint8_t large = 0;
    std::uint8_t small = 0;
    Clock::time_point at{};
};

class SampleLog {
public:
    void push(std::uint8_t large, std::uint8_t small) {
        {
            std::lock_guard<std::mutex> lock(mutex_);
            samples_.push_back({large, small, Clock::now()});
        }
        cv_.notify_all();
    }

    std::size_t mark() const {
        std::lock_guard<std::mutex> lock(mutex_);
        return samples_.size();
    }

    bool wait_for(
        std::size_t from,
        std::uint8_t large,
        std::uint8_t small,
        std::chrono::milliseconds timeout) {
        std::unique_lock<std::mutex> lock(mutex_);
        return cv_.wait_for(lock, timeout, [&] {
            return std::any_of(
                samples_.begin() + static_cast<std::ptrdiff_t>(std::min(from, samples_.size())),
                samples_.end(),
                [&](const MotorSample& sample) {
                    return sample.large == large && sample.small == small;
                });
        });
    }

    bool has_nonzero_since(std::size_t from) const {
        std::lock_guard<std::mutex> lock(mutex_);
        const auto begin = samples_.begin() +
            static_cast<std::ptrdiff_t>(std::min(from, samples_.size()));
        return std::any_of(begin, samples_.end(), [](const MotorSample& sample) {
            return sample.large != 0 || sample.small != 0;
        });
    }

    std::string describe_since(std::size_t from) const {
        std::lock_guard<std::mutex> lock(mutex_);
        std::ostringstream out;
        const auto begin = samples_.begin() +
            static_cast<std::ptrdiff_t>(std::min(from, samples_.size()));
        for (auto it = begin; it != samples_.end(); ++it) {
            if (it != begin) {
                out << ", ";
            }
            out << '(' << static_cast<unsigned>(it->large)
                << ',' << static_cast<unsigned>(it->small) << ')';
        }
        return out.str();
    }

private:
    mutable std::mutex mutex_;
    std::condition_variable cv_;
    std::vector<MotorSample> samples_;
};

VOID CALLBACK on_xbox_feedback(
    PVIGEM_CLIENT,
    PVIGEM_TARGET,
    UCHAR large,
    UCHAR small,
    UCHAR,
    LPVOID user_data) {
    static_cast<SampleLog*>(user_data)->push(large, small);
}

VOID CALLBACK on_ds4_legacy_feedback(
    PVIGEM_CLIENT,
    PVIGEM_TARGET,
    UCHAR large,
    UCHAR small,
    DS4_LIGHTBAR_COLOR,
    LPVOID user_data) {
    static_cast<SampleLog*>(user_data)->push(large, small);
}

std::wstring lower(std::wstring value) {
    std::transform(value.begin(), value.end(), value.begin(), [](wchar_t ch) {
        return static_cast<wchar_t>(std::towlower(ch));
    });
    return value;
}

std::vector<std::wstring> enumerate_hid_paths(USHORT vid, USHORT pid) {
    GUID hid_guid{};
    HidD_GetHidGuid(&hid_guid);

    HDEVINFO info = SetupDiGetClassDevsW(
        &hid_guid,
        nullptr,
        nullptr,
        DIGCF_PRESENT | DIGCF_DEVICEINTERFACE);
    if (info == INVALID_HANDLE_VALUE) {
        return {};
    }

    std::vector<std::wstring> paths;
    for (DWORD index = 0;; ++index) {
        SP_DEVICE_INTERFACE_DATA interface_data{};
        interface_data.cbSize = sizeof(interface_data);
        if (!SetupDiEnumDeviceInterfaces(info, nullptr, &hid_guid, index, &interface_data)) {
            if (GetLastError() == ERROR_NO_MORE_ITEMS) {
                break;
            }
            continue;
        }

        DWORD required = 0;
        SetupDiGetDeviceInterfaceDetailW(
            info,
            &interface_data,
            nullptr,
            0,
            &required,
            nullptr);
        if (required < sizeof(SP_DEVICE_INTERFACE_DETAIL_DATA_W)) {
            continue;
        }

        std::vector<std::uint8_t> storage(required);
        auto* detail = reinterpret_cast<SP_DEVICE_INTERFACE_DETAIL_DATA_W*>(storage.data());
        detail->cbSize = sizeof(SP_DEVICE_INTERFACE_DETAIL_DATA_W);
        if (!SetupDiGetDeviceInterfaceDetailW(
                info,
                &interface_data,
                detail,
                required,
                nullptr,
                nullptr)) {
            continue;
        }

        HANDLE handle = CreateFileW(
            detail->DevicePath,
            0,
            FILE_SHARE_READ | FILE_SHARE_WRITE,
            nullptr,
            OPEN_EXISTING,
            0,
            nullptr);
        if (handle == INVALID_HANDLE_VALUE) {
            continue;
        }

        HIDD_ATTRIBUTES attributes{};
        attributes.Size = sizeof(attributes);
        const bool matches = HidD_GetAttributes(handle, &attributes) &&
            attributes.VendorID == vid && attributes.ProductID == pid;
        CloseHandle(handle);
        if (matches) {
            paths.emplace_back(detail->DevicePath);
        }
    }

    SetupDiDestroyDeviceInfoList(info);
    return paths;
}

std::set<std::wstring> path_set(const std::vector<std::wstring>& paths) {
    std::set<std::wstring> result;
    for (const auto& path : paths) {
        result.insert(lower(path));
    }
    return result;
}

bool wait_for_new_ds4_path(
    const std::set<std::wstring>& baseline,
    std::wstring& selected,
    std::chrono::milliseconds timeout) {
    const auto deadline = Clock::now() + timeout;
    do {
        for (const auto& path : enumerate_hid_paths(0x054C, 0x05C4)) {
            if (baseline.find(lower(path)) == baseline.end()) {
                selected = path;
                return true;
            }
        }
        std::this_thread::sleep_for(20ms);
    } while (Clock::now() < deadline);
    return false;
}

bool wait_until_path_gone(const std::wstring& path, std::chrono::milliseconds timeout) {
    const auto needle = lower(path);
    const auto deadline = Clock::now() + timeout;
    do {
        const auto current = path_set(enumerate_hid_paths(0x054C, 0x05C4));
        if (current.find(needle) == current.end()) {
            return true;
        }
        std::this_thread::sleep_for(20ms);
    } while (Clock::now() < deadline);
    return false;
}

bool write_ds4_output(
    const std::wstring& path,
    std::uint8_t large,
    std::uint8_t small,
    std::vector<std::uint8_t>& submitted,
    std::string& error) {
    HANDLE handle = CreateFileW(
        path.c_str(),
        GENERIC_READ | GENERIC_WRITE,
        FILE_SHARE_READ | FILE_SHARE_WRITE,
        nullptr,
        OPEN_EXISTING,
        0,
        nullptr);
    if (handle == INVALID_HANDLE_VALUE) {
        error = "CreateFileW failed: " + std::to_string(GetLastError());
        return false;
    }

    USHORT output_length = 32;
    PHIDP_PREPARSED_DATA preparsed = nullptr;
    if (HidD_GetPreparsedData(handle, &preparsed)) {
        HIDP_CAPS caps{};
        if (HidP_GetCaps(preparsed, &caps) == HIDP_STATUS_SUCCESS &&
            caps.OutputReportByteLength >= 9) {
            output_length = caps.OutputReportByteLength;
        }
        HidD_FreePreparsedData(preparsed);
    }

    submitted.assign(output_length, 0);
    submitted[0] = 0x05;
    submitted[1] = 0x07;
    submitted[4] = small;
    submitted[5] = large;
    submitted[6] = 0x10;
    submitted[7] = 0x20;
    submitted[8] = 0x30;

    DWORD written = 0;
    const BOOL ok = WriteFile(
        handle,
        submitted.data(),
        static_cast<DWORD>(submitted.size()),
        &written,
        nullptr);
    const DWORD last_error = ok ? ERROR_SUCCESS : GetLastError();
    CloseHandle(handle);

    if (!ok || written != submitted.size()) {
        error = "WriteFile failed/short: error=" + std::to_string(last_error) +
            " written=" + std::to_string(written) +
            " expected=" + std::to_string(submitted.size());
        return false;
    }
    return true;
}

class HidInputReader {
public:
    bool open(const std::wstring& path, std::string& error) {
        handle_ = CreateFileW(
            path.c_str(),
            GENERIC_READ | GENERIC_WRITE,
            FILE_SHARE_READ | FILE_SHARE_WRITE,
            nullptr,
            OPEN_EXISTING,
            FILE_FLAG_OVERLAPPED,
            nullptr);
        if (handle_ == INVALID_HANDLE_VALUE) {
            error = "DS4 input CreateFileW failed: " + std::to_string(GetLastError());
            return false;
        }

        PHIDP_PREPARSED_DATA preparsed = nullptr;
        if (!HidD_GetPreparsedData(handle_, &preparsed)) {
            error = "HidD_GetPreparsedData failed: " + std::to_string(GetLastError());
            return false;
        }
        HIDP_CAPS caps{};
        const auto status = HidP_GetCaps(preparsed, &caps);
        HidD_FreePreparsedData(preparsed);
        if (status != HIDP_STATUS_SUCCESS || caps.InputReportByteLength < 64) {
            error = "virtual DS4 input report is shorter than 64 bytes";
            return false;
        }
        input_length_ = caps.InputReportByteLength;
        return true;
    }

    bool wait_for(
        const DS4_REPORT_EX& expected,
        std::chrono::milliseconds timeout,
        std::vector<std::uint8_t>& observed,
        std::string& error) {
        const auto* expected_bytes = expected.ReportBuffer;
        const auto deadline = Clock::now() + timeout;
        do {
            std::vector<std::uint8_t> report(input_length_, 0);
            OVERLAPPED overlapped{};
            overlapped.hEvent = CreateEventW(nullptr, TRUE, FALSE, nullptr);
            if (overlapped.hEvent == nullptr) {
                error = "CreateEventW failed: " + std::to_string(GetLastError());
                return false;
            }

            DWORD read = 0;
            BOOL ok = ReadFile(
                handle_,
                report.data(),
                static_cast<DWORD>(report.size()),
                &read,
                &overlapped);
            if (!ok && GetLastError() == ERROR_IO_PENDING) {
                const auto remaining = std::chrono::duration_cast<std::chrono::milliseconds>(
                    deadline - Clock::now());
                const DWORD wait_ms = static_cast<DWORD>(std::max<std::int64_t>(
                    0,
                    remaining.count()));
                if (WaitForSingleObject(overlapped.hEvent, wait_ms) == WAIT_OBJECT_0) {
                    ok = GetOverlappedResult(handle_, &overlapped, &read, FALSE);
                } else {
                    CancelIoEx(handle_, &overlapped);
                    GetOverlappedResult(handle_, &overlapped, &read, TRUE);
                    ok = FALSE;
                }
            }
            CloseHandle(overlapped.hEvent);

            if (ok && read >= 64 && report[0] == 0x01 &&
                std::equal(expected_bytes, expected_bytes + 63, report.begin() + 1)) {
                observed = std::move(report);
                return true;
            }
            if (ok && read >= 64) {
                observed = std::move(report);
            }
        } while (Clock::now() < deadline);

        error = "timed out waiting for an exact DS4 HID input report";
        return false;
    }

    ~HidInputReader() {
        if (handle_ != INVALID_HANDLE_VALUE) {
            CloseHandle(handle_);
        }
    }

private:
    HANDLE handle_ = INVALID_HANDLE_VALUE;
    USHORT input_length_ = 0;
};

void set_touch_point(
    DS4_TOUCH& touch,
    int slot,
    bool active,
    std::uint8_t tracking_id,
    std::uint16_t x,
    std::uint16_t y) {
    auto& tracking = slot == 0 ? touch.bIsUpTrackingNum1 : touch.bIsUpTrackingNum2;
    auto* data = slot == 0 ? touch.bTouchData1 : touch.bTouchData2;
    tracking = static_cast<BYTE>((active ? 0 : 0x80) | (tracking_id & 0x7F));
    data[0] = static_cast<BYTE>(x & 0xFF);
    data[1] = static_cast<BYTE>(((y & 0x0F) << 4) | ((x >> 8) & 0x0F));
    data[2] = static_cast<BYTE>((y >> 4) & 0xFF);
}

DS4_TOUCH touch_report(
    std::uint8_t counter,
    bool active_1,
    std::uint8_t tracking_1,
    std::uint16_t x_1,
    std::uint16_t y_1,
    bool active_2,
    std::uint8_t tracking_2,
    std::uint16_t x_2,
    std::uint16_t y_2) {
    DS4_TOUCH touch{};
    touch.bPacketCounter = counter;
    set_touch_point(touch, 0, active_1, tracking_1, x_1, y_1);
    set_touch_point(touch, 1, active_2, tracking_2, x_2, y_2);
    return touch;
}

bool submit_and_observe(
    PVIGEM_CLIENT client,
    PVIGEM_TARGET target,
    HidInputReader& reader,
    const DS4_REPORT_EX& report,
    std::string& error) {
    const auto update = vigem_target_ds4_update_ex(client, target, report);
    if (!VIGEM_SUCCESS(update)) {
        error = "vigem_target_ds4_update_ex failed: " + vigem_error(update);
        return false;
    }
    std::vector<std::uint8_t> observed;
    if (!reader.wait_for(report, 2s, observed, error)) {
        if (!observed.empty()) {
            error += "; last_report_size=" + std::to_string(observed.size());
        }
        return false;
    }
    return true;
}

bool run_touch_cases(
    PVIGEM_CLIENT client,
    PVIGEM_TARGET target,
    const std::wstring& ds4_path,
    std::string& error) {
    HidInputReader reader;
    if (!reader.open(ds4_path, error)) {
        return false;
    }

    DS4_REPORT_EX report{};
    report.Report.bThumbLX = 0x11;
    report.Report.bThumbLY = 0x22;
    report.Report.bThumbRX = 0x33;
    report.Report.bThumbRY = 0x44;
    report.Report.wButtons = 0x1828;
    report.Report.bSpecial = 0x03;
    report.Report.bTriggerL = 0x55;
    report.Report.bTriggerR = 0x66;
    report.Report.wTimestamp = 0x7788;
    report.Report.wGyroX = 0x1234;
    report.Report.wGyroY = -0x1234;
    report.Report.wGyroZ = 0x2345;
    report.Report.wAccelX = -0x2345;
    report.Report.wAccelY = 0x3456;
    report.Report.wAccelZ = -0x3456;

    const auto first = touch_report(0xFE, true, 0x7F, 0, 0, false, 0, 0, 0);
    report.Report.bTouchPacketsN = 1;
    report.Report.sCurrentTouch = first;
    if (!submit_and_observe(client, target, reader, report, error)) {
        error = "single-finger origin: " + error;
        return false;
    }

    const auto second = touch_report(0xFF, true, 0x7F, 1919, 942, true, 0, 0x6AB, 0x2CD);
    report.Report.bTouchPacketsN = 2;
    report.Report.sCurrentTouch = second;
    report.Report.sPreviousTouch[0] = first;
    if (!submit_and_observe(client, target, reader, report, error)) {
        error = "dual-finger endpoints: " + error;
        return false;
    }

    const auto third = touch_report(0x00, false, 0x7F, 1919, 942, true, 0, 800, 400);
    report.Report.bTouchPacketsN = 3;
    report.Report.sCurrentTouch = third;
    report.Report.sPreviousTouch[0] = second;
    report.Report.sPreviousTouch[1] = first;
    if (!submit_and_observe(client, target, reader, report, error)) {
        error = "per-finger release and history: " + error;
        return false;
    }

    const auto fourth = touch_report(0x01, false, 0x7F, 1919, 942, false, 0, 800, 400);
    report.Report.bSpecial = 0x01;
    report.Report.sCurrentTouch = fourth;
    report.Report.sPreviousTouch[0] = third;
    report.Report.sPreviousTouch[1] = second;
    if (!submit_and_observe(client, target, reader, report, error)) {
        error = "all-up release: " + error;
        return false;
    }

    const auto fifth = touch_report(0x02, true, 0x01, 960, 471, false, 0, 800, 400);
    report.Report.sCurrentTouch = fifth;
    report.Report.sPreviousTouch[0] = fourth;
    report.Report.sPreviousTouch[1] = third;
    if (!submit_and_observe(client, target, reader, report, error)) {
        error = "tracking increment after repress: " + error;
        return false;
    }

    const auto final_up = touch_report(0x03, false, 0x01, 960, 471, false, 0, 800, 400);
    report.Report.sCurrentTouch = final_up;
    report.Report.sPreviousTouch[0] = fifth;
    report.Report.sPreviousTouch[1] = fourth;
    if (!submit_and_observe(client, target, reader, report, error)) {
        error = "repressed finger release: " + error;
        return false;
    }

    report.Report.bSpecial = 0x03;
    if (!submit_and_observe(client, target, reader, report, error)) {
        error = "touchpad button down: " + error;
        return false;
    }
    std::this_thread::sleep_for(32ms);
    report.Report.bSpecial = 0x01;
    if (!submit_and_observe(client, target, reader, report, error)) {
        error = "touchpad button pulse release: " + error;
        return false;
    }
    return true;
}

std::string hex_report(const DS4_OUTPUT_BUFFER& report, std::size_t count = 12) {
    std::ostringstream out;
    out << std::hex << std::setfill('0');
    for (std::size_t i = 0; i < count; ++i) {
        if (i != 0) {
            out << ' ';
        }
        out << std::setw(2) << static_cast<unsigned>(report.Buffer[i]);
    }
    return out.str();
}

bool await_ds4(
    PVIGEM_CLIENT client,
    PVIGEM_TARGET target,
    DWORD timeout_ms,
    DS4_OUTPUT_BUFFER& report,
    VIGEM_ERROR& error) {
    report = {};
    error = vigem_target_ds4_await_output_report_timeout(
        client,
        target,
        timeout_ms,
        &report);
    return VIGEM_SUCCESS(error);
}

void drain_ds4(PVIGEM_CLIENT client, PVIGEM_TARGET target) {
    for (int i = 0; i < 8; ++i) {
        DS4_OUTPUT_BUFFER ignored{};
        VIGEM_ERROR error{};
        if (!await_ds4(client, target, 0, ignored, error)) {
            break;
        }
    }
}

std::string vigem_error(VIGEM_ERROR error) {
    std::ostringstream out;
    out << "0x" << std::hex << std::uppercase << static_cast<unsigned long>(error);
    return out.str();
}

class ClientOwner {
public:
    bool connect(std::string& error) {
        client_ = vigem_alloc();
        if (client_ == nullptr) {
            error = "vigem_alloc returned null";
            return false;
        }
        const auto result = vigem_connect(client_);
        if (!VIGEM_SUCCESS(result)) {
            error = "vigem_connect failed: " + vigem_error(result);
            return false;
        }
        connected_ = true;
        return true;
    }

    ~ClientOwner() {
        if (connected_) {
            vigem_disconnect(client_);
        }
        if (client_ != nullptr) {
            vigem_free(client_);
        }
    }

    PVIGEM_CLIENT get() const { return client_; }

private:
    PVIGEM_CLIENT client_ = nullptr;
    bool connected_ = false;
};

class TargetOwner {
public:
    TargetOwner(PVIGEM_CLIENT client, PVIGEM_TARGET target)
        : client_(client), target_(target) {}

    bool add(std::string& error) {
        if (target_ == nullptr) {
            error = "target allocation returned null";
            return false;
        }
        const auto result = vigem_target_add(client_, target_);
        if (!VIGEM_SUCCESS(result)) {
            error = "vigem_target_add failed: " + vigem_error(result);
            return false;
        }
        added_ = true;
        return true;
    }

    void remove() {
        if (added_) {
            vigem_target_remove(client_, target_);
            added_ = false;
        }
    }

    ~TargetOwner() {
        remove();
        if (target_ != nullptr) {
            vigem_target_free(target_);
        }
    }

    PVIGEM_TARGET get() const { return target_; }

private:
    PVIGEM_CLIENT client_ = nullptr;
    PVIGEM_TARGET target_ = nullptr;
    bool added_ = false;
};

struct CycleResult {
    bool xbox_nonzero = false;
    bool xbox_zero = false;
    bool ds4_nonzero = false;
    bool ds4_zero = false;
    bool ds4_legacy_nonzero = true;
    bool ds4_legacy_zero = true;
    bool isolation = true;
    bool touch = true;
    std::string error;
};

CycleResult run_cycle(PVIGEM_CLIENT client, int cycle) {
    CycleResult result;
    const auto baseline = path_set(enumerate_hid_paths(0x054C, 0x05C4));
    std::wstring ds4_path;

    TargetOwner xbox(client, vigem_target_x360_alloc());
    TargetOwner ds4(client, vigem_target_ds4_alloc());
    if (!xbox.add(result.error) || !ds4.add(result.error)) {
        return result;
    }

    if (!wait_for_new_ds4_path(baseline, ds4_path, 3s)) {
        result.error = "virtual DS4 HID path did not appear";
        return result;
    }

    if (cycle == 1 && !run_touch_cases(client, ds4.get(), ds4_path, result.error)) {
        result.touch = false;
        return result;
    }

    SampleLog xbox_log;
    const auto xbox_register = vigem_target_x360_register_notification(
        client,
        xbox.get(),
        on_xbox_feedback,
        &xbox_log);
    if (!VIGEM_SUCCESS(xbox_register)) {
        result.error = "Xbox notification registration failed: " + vigem_error(xbox_register);
        return result;
    }

    SampleLog ds4_legacy_log;
    const bool cross_check_legacy = cycle == 1;
    if (cross_check_legacy) {
        const auto ds4_register = vigem_target_ds4_register_notification(
            client,
            ds4.get(),
            on_ds4_legacy_feedback,
            &ds4_legacy_log);
        if (!VIGEM_SUCCESS(ds4_register)) {
            vigem_target_x360_unregister_notification(xbox.get());
            result.error = "DS4 legacy cross-check registration failed: " +
                vigem_error(ds4_register);
            return result;
        }
    }

    ULONG user_index = 0;
    VIGEM_ERROR user_index_error{};
    const auto index_deadline = Clock::now() + 2s;
    do {
        user_index_error = vigem_target_x360_get_user_index(client, xbox.get(), &user_index);
        if (VIGEM_SUCCESS(user_index_error)) {
            break;
        }
        std::this_thread::sleep_for(20ms);
    } while (Clock::now() < index_deadline);
    if (!VIGEM_SUCCESS(user_index_error)) {
        result.error = "Xbox user index lookup failed: " + vigem_error(user_index_error);
    } else {
        drain_ds4(client, ds4.get());
        const auto xbox_mark = xbox_log.mark();
        XINPUT_VIBRATION vibration{};
        vibration.wLeftMotorSpeed = static_cast<WORD>(kXboxLarge) << 8;
        vibration.wRightMotorSpeed = static_cast<WORD>(kXboxSmall) << 8;
        const DWORD set_nonzero = XInputSetState(user_index, &vibration);
        result.xbox_nonzero = set_nonzero == ERROR_SUCCESS &&
            xbox_log.wait_for(xbox_mark, kXboxLarge, kXboxSmall, 2s);

        vibration = {};
        const DWORD set_zero = XInputSetState(user_index, &vibration);
        result.xbox_zero = set_zero == ERROR_SUCCESS &&
            xbox_log.wait_for(xbox_mark, 0, 0, 2s);

        DS4_OUTPUT_BUFFER cross_report{};
        VIGEM_ERROR cross_error{};
        if (await_ds4(client, ds4.get(), 80, cross_report, cross_error) &&
            (cross_report.Buffer[4] != 0 || cross_report.Buffer[5] != 0)) {
            result.isolation = false;
            result.error = "Xbox feedback leaked into DS4 raw output: " +
                hex_report(cross_report);
        }
    }

    if (result.error.empty()) {
        const auto xbox_before_ds4 = xbox_log.mark();
        const auto legacy_mark = ds4_legacy_log.mark();
        std::vector<std::uint8_t> submitted;
        std::string write_error;
        if (!write_ds4_output(ds4_path, kDs4Large, kDs4Small, submitted, write_error)) {
            result.error = "DS4 nonzero output injection failed: " + write_error;
        } else {
            DS4_OUTPUT_BUFFER report{};
            VIGEM_ERROR await_error{};
            if (await_ds4(client, ds4.get(), 2'000, report, await_error)) {
                result.ds4_nonzero = report.Buffer[4] == kDs4Small &&
                    report.Buffer[5] == kDs4Large;
                if (!result.ds4_nonzero) {
                    result.error = "DS4 nonzero raw report mismatch: " + hex_report(report);
                }
            } else {
                result.error = "DS4 nonzero await failed: " + vigem_error(await_error);
            }
        }

        if (cross_check_legacy && result.error.empty()) {
            result.ds4_legacy_nonzero = ds4_legacy_log.wait_for(
                legacy_mark,
                kDs4Large,
                kDs4Small,
                2s);
            if (!result.ds4_legacy_nonzero) {
                result.error = "DS4 legacy nonzero cross-check missing: " +
                    ds4_legacy_log.describe_since(legacy_mark);
            }
        }

        if (result.error.empty()) {
            std::vector<std::uint8_t> submitted;
            std::string write_error;
            if (!write_ds4_output(ds4_path, 0, 0, submitted, write_error)) {
                result.error = "DS4 zero output injection failed: " + write_error;
            } else {
                DS4_OUTPUT_BUFFER report{};
                VIGEM_ERROR await_error{};
                if (await_ds4(client, ds4.get(), 2'000, report, await_error)) {
                    result.ds4_zero = report.Buffer[4] == 0 && report.Buffer[5] == 0;
                    if (!result.ds4_zero) {
                        result.error = "DS4 zero raw report mismatch: " + hex_report(report);
                    }
                } else {
                    result.error = "DS4 zero await failed: " + vigem_error(await_error);
                }
            }
        }

        if (cross_check_legacy && result.error.empty()) {
            result.ds4_legacy_zero = ds4_legacy_log.wait_for(legacy_mark, 0, 0, 2s);
            if (!result.ds4_legacy_zero) {
                result.error = "DS4 legacy zero cross-check missing: " +
                    ds4_legacy_log.describe_since(legacy_mark);
            }
        }

        std::this_thread::sleep_for(80ms);
        if (xbox_log.has_nonzero_since(xbox_before_ds4)) {
            result.isolation = false;
            if (result.error.empty()) {
                result.error = "DS4 feedback leaked into Xbox callback: " +
                    xbox_log.describe_since(xbox_before_ds4);
            }
        }
    }

    vigem_target_x360_unregister_notification(xbox.get());
    if (cross_check_legacy) {
        vigem_target_ds4_unregister_notification(ds4.get());
    }
    std::this_thread::sleep_for(20ms);

    ds4.remove();
    xbox.remove();
    if (!wait_until_path_gone(ds4_path, 2s) && result.error.empty()) {
        result.error = "virtual DS4 HID path remained present after target removal";
    }

    if (result.error.empty() &&
        (!result.xbox_nonzero || !result.xbox_zero ||
         !result.ds4_nonzero || !result.ds4_zero ||
         !result.ds4_legacy_nonzero || !result.ds4_legacy_zero ||
         !result.isolation || !result.touch)) {
        result.error = "one or more validation flags are false";
    }
    return result;
}

int parse_cycles(int argc, char** argv) {
    int cycles = 3;
    for (int i = 1; i + 1 < argc; ++i) {
        if (std::string(argv[i]) == "--cycles") {
            cycles = std::max(1, std::atoi(argv[i + 1]));
        }
    }
    return cycles;
}

}  // namespace

int main(int argc, char** argv) {
    const int cycles = parse_cycles(argc, argv);
    std::cout << "NexusPad ViGEm dual-target rumble probe\n"
              << "SDK_COMMIT=" << kSdkCommit << '\n'
              << "TOUCH_CASE_VERSION=" << kTouchCaseVersion << '\n'
              << "CYCLES_REQUESTED=" << cycles << '\n';

    ClientOwner client;
    std::string connect_error;
    if (!client.connect(connect_error)) {
        std::cerr << "[FAIL] " << connect_error << '\n';
        return 2;
    }

    int passed = 0;
    for (int cycle = 1; cycle <= cycles; ++cycle) {
        const auto started = Clock::now();
        const auto result = run_cycle(client.get(), cycle);
        const auto elapsed = std::chrono::duration_cast<std::chrono::milliseconds>(
            Clock::now() - started);
        if (!result.error.empty()) {
            std::cerr << "[FAIL] cycle=" << cycle
                      << " elapsed_ms=" << elapsed.count()
                      << " xbox_nonzero=" << result.xbox_nonzero
                      << " xbox_zero=" << result.xbox_zero
                      << " ds4_nonzero=" << result.ds4_nonzero
                      << " ds4_zero=" << result.ds4_zero
                      << " touch=" << result.touch
                      << " isolation=" << result.isolation
                      << " error=" << result.error << '\n';
            break;
        }

        ++passed;
        if (cycle == 1 || cycle == cycles || cycle % 10 == 0) {
            std::cout << "[PASS] cycle=" << cycle
                      << " elapsed_ms=" << elapsed.count() << '\n';
        }
    }

    std::cout << "CYCLES_PASSED=" << passed << '\n'
              << "XBOX_FEEDBACK=" << (passed == cycles ? "PASS" : "FAIL") << '\n'
              << "DS4_FEEDBACK=" << (passed == cycles ? "PASS" : "FAIL") << '\n'
              << "ROUTE_ISOLATION=" << (passed == cycles ? "PASS" : "FAIL") << '\n'
              << "DS4_TOUCH=" << (passed == cycles ? "PASS" : "FAIL") << '\n'
              << "GATE=" << (passed == cycles ? "PASS" : "FAIL") << '\n';
    return passed == cycles ? 0 : 1;
}
