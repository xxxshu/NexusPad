/// USB AOA (Android Open Accessory) 传输通道
///
/// 实现 Tauri 服务端作为 USB Host，检测 Android 设备、执行 AOA 握手、
/// 通过 Bulk Transfer 交换 TLV 帧。
use std::sync::{
    atomic::{AtomicBool, Ordering},
    Arc,
};
use std::time::Duration;

use anyhow::{anyhow, Result};
use tokio::sync::{broadcast, mpsc, Mutex};
use tracing::{info, warn};

use crate::codec::{
    GamepadStateBinary, MotionSampleV1, TlvFrame, TouchSampleV1, FRAME_CONTROL, FRAME_GAMEPAD,
    FRAME_HEARTBEAT, FRAME_INPUT, FRAME_MOTION, FRAME_TOUCH,
};
use crate::protocol::{ClientMessage, ServerMsg};
use crate::server::ServerState;

#[cfg(target_os = "windows")]
fn launch_phone_app_via_adb() {
    use std::os::windows::process::CommandExt;
    use std::path::PathBuf;
    use std::process::Command;

    const CREATE_NO_WINDOW: u32 = 0x0800_0000;
    let mut candidates = vec![PathBuf::from("adb.exe")];
    for key in ["ANDROID_SDK_ROOT", "ANDROID_HOME"] {
        if let Some(root) = std::env::var_os(key) {
            candidates.push(PathBuf::from(root).join("platform-tools").join("adb.exe"));
        }
    }
    if let Some(local_app_data) = std::env::var_os("LOCALAPPDATA") {
        candidates.push(
            PathBuf::from(local_app_data)
                .join("Android")
                .join("Sdk")
                .join("platform-tools")
                .join("adb.exe"),
        );
    }

    for adb in candidates {
        let mut command = Command::new(&adb);
        command
            .args([
                "shell",
                "am",
                "start",
                "-n",
                "com.nexuspad.nexuspad_app/.MainActivity",
            ])
            .creation_flags(CREATE_NO_WINDOW);
        match command.spawn() {
            Ok(_) => {
                info!("USB: requested NexusPad phone app launch via {:?}", adb);
                return;
            }
            Err(error) => {
                warn!("USB: ADB launcher {:?} unavailable: {}", adb, error);
            }
        }
    }
}

fn schedule_phone_auto_launch(confirmed: Arc<AtomicBool>) -> tokio::task::JoinHandle<()> {
    tokio::spawn(async move {
        tokio::time::sleep(Duration::from_millis(800)).await;
        if confirmed.load(Ordering::SeqCst) {
            return;
        }
        #[cfg(target_os = "windows")]
        tokio::task::spawn_blocking(launch_phone_app_via_adb)
            .await
            .ok();
    })
}

// ─── AOA 协议常量 ──────────────────────────────────────────

/// 手机端在会话存活期间每 500ms 发送一次心跳帧（见手机端 WsService）。
pub const USB_HEARTBEAT_INTERVAL: Duration = Duration::from_millis(500);

/// 桌面端 liveness 看门狗：已确认会话超过该时长未收到任何帧（含心跳），
/// 判定对端失联（进程被杀/进入后台未告辞），进入统一复位。
/// 阈值 = 5 个心跳周期，覆盖 USB 调度抖动。
pub const USB_LIVENESS_TIMEOUT: Duration = Duration::from_millis(2500);

/// 未确认会话超时：通道打开后超过该时长仍未收到 usb_hello/首个有效帧，
/// 判定手机端不会建立会话（如手机未重插拔/未打开应用），关闭通道复位。
pub const USB_CONFIRM_TIMEOUT: Duration = Duration::from_secs(10);

/// 纯函数：liveness 是否过期（供单元测试与读循环共用）。
#[inline]
pub(crate) fn liveness_expired(last_frame: std::time::Instant, now: std::time::Instant) -> bool {
    now.duration_since(last_frame) > USB_LIVENESS_TIMEOUT
}

/// 会话代际闸门：`gen` 是否为 ServerState 当前的 USB 会话代际。
///
/// 旧会话被 abort 后可能泄漏读任务，其迟到事件（confirm/清理）以
/// `SESSION_USB` 常量身份分发，会污染新会话——所有旧会话副作用必须
/// 先经此闸门校验（问题 7 第 5 条：回调绑定 session identity）。
#[inline]
pub fn is_current_usb_session(state: &ServerState, gen: u64) -> bool {
    state.usb_session_gen.load(Ordering::SeqCst) == gen
}

/// USB 时间线日志：`%LOCALAPPDATA%\NexusPad\debug\usb.log`，
/// 每行 `<unix-millis> <message>`，256KB 轮转（与 BLE 日志同模式）。
/// 用于真机回归时采集统一时间戳时间线（交接第 0 阶段要求）。
pub(crate) fn usb_diagnostic(message: &str) {
    use std::io::Write;
    use std::sync::{Mutex, OnceLock};
    use std::time::{SystemTime, UNIX_EPOCH};

    static FILE_LOCK: OnceLock<Mutex<()>> = OnceLock::new();
    let _guard = FILE_LOCK
        .get_or_init(|| Mutex::new(()))
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner());
    let Some(base) = dirs::data_local_dir() else {
        return;
    };
    let directory = base.join("NexusPad").join("debug");
    if std::fs::create_dir_all(&directory).is_err() {
        return;
    }
    let path = directory.join("usb.log");
    if path.metadata().map(|meta| meta.len()).unwrap_or(0) > 256 * 1024 {
        let _ = std::fs::remove_file(&path);
    }
    let Ok(mut file) = std::fs::OpenOptions::new()
        .create(true)
        .append(true)
        .open(path)
    else {
        return;
    };
    let timestamp = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|duration| duration.as_millis())
        .unwrap_or(0);
    let _ = writeln!(file, "{timestamp} {message}");
}

/// 构造下行心跳帧（type=0xFF、空 payload 的 3 字节 TLV）。
pub(crate) fn heartbeat_frame_bytes() -> Vec<u8> {
    // 下行心跳携带桌面 wall-clock 时间戳（8B），供手机端时钟同步。
    TlvFrame {
        frame_type: FRAME_HEARTBEAT,
        payload: crate::perf::wall_micros().to_be_bytes().to_vec(),
    }
    .encode()
}

/// 周期向手机发送下行心跳，供手机端检测桌面失联（问题 2）。
/// 返回任务句柄；清理时调用方负责 abort。
pub(crate) fn spawn_downlink_heartbeat(
    send_tx: mpsc::UnboundedSender<Vec<u8>>,
) -> tokio::task::JoinHandle<()> {
    tokio::spawn(async move {
        let mut interval = tokio::time::interval(USB_HEARTBEAT_INTERVAL);
        // 首帧立即发送，缩短手机端就绪等待
        interval.tick().await;
        loop {
            interval.tick().await;
            if send_tx.send(heartbeat_frame_bytes()).is_err() {
                // 发送通道已关闭（会话清理中）
                break;
            }
        }
    })
}

/// 已知的 Android 设备 Vendor IDs
const ANDROID_VENDOR_IDS: &[u16] = &[
    0x18D1, // Google
    0x22B8, // Motorola
    0x04E8, // Samsung
    0x2717, // Xiaomi
    0x12D1, // Huawei
    0x0BB4, // HTC
    0x19D2, // ZTE
    0x109B, // Hisense (Nexus 6)
    0x17EF, // Lenovo
    0x0E8D, // MediaTek (various Chinese brands)
    0x22D9, // OPPO / OnePlus / Realme
    0x2A70, // OnePlus (alternate)
    0x1D91, // Vivo
    0x05C6, // Qualcomm (many Android devices)
    0x2A45, // Meizu
    0x271D, // Xiaomi (alternate)
    0x29A9, // ZTE (alternate)
    0x0FCE, // Sony Ericsson / Sony
    0x0489, // Foxconn (some Xiaomi)
    0x2C02, // Fairphone
];

/// AOA Product IDs (设备进入 Accessory 模式后)
const AOA_PID_ACCESSORY: u16 = 0x2D00;
const AOA_PID_ACCESSORY_ADB: u16 = 0x2D01;
const AOA_PID_AUDIO: u16 = 0x2D02;
const AOA_PID_AUDIO_ADB: u16 = 0x2D03;
const AOA_PID_ACCESSORY_AUDIO: u16 = 0x2D04;
const AOA_PID_ACCESSORY_AUDIO_ADB: u16 = 0x2D05;

/// AOA Control Transfer Requests
const AOA_GET_PROTOCOL_REQUEST: u8 = 51; // 0x33
const AOA_SET_STRING_REQUEST: u8 = 52; // 0x34
const AOA_START_ACCESSORY_REQUEST: u8 = 53; // 0x35

/// AOA String Indices
const AOA_STRING_MANUFACTURER: u16 = 0;
const AOA_STRING_MODEL: u16 = 1;
const AOA_STRING_DESCRIPTION: u16 = 2;
const AOA_STRING_VERSION: u16 = 3;
const AOA_STRING_URL: u16 = 4;
const AOA_STRING_SERIAL: u16 = 5;

/// NexusPad AOA 设备信息
const AOA_MANUFACTURER: &str = "NexusPad";
const AOA_MODEL: &str = "NexusPad Controller";
const AOA_DESCRIPTION: &str = "NexusPad USB Accessory";
const AOA_VERSION: &str = "1.0";
const AOA_URL: &str = "https://nexuspad.app";
const AOA_SERIAL: &str = "NP-001";

fn is_usb_hello_payload(payload: &[u8]) -> bool {
    let Ok(text) = std::str::from_utf8(payload) else {
        return false;
    };
    let Ok(value) = serde_json::from_str::<serde_json::Value>(text) else {
        return false;
    };
    value.get("a").and_then(|a| a.as_str()) == Some("usb_hello")
}

fn is_usb_disconnect_payload(payload: &[u8]) -> bool {
    let Ok(text) = std::str::from_utf8(payload) else {
        return false;
    };
    let Ok(value) = serde_json::from_str::<serde_json::Value>(text) else {
        return false;
    };
    value.get("a").and_then(|a| a.as_str()) == Some("disconnect")
}

#[derive(Clone, Copy, PartialEq)]
enum UsbFastFrame {
    Gamepad(GamepadStateBinary),
    Motion(MotionSampleV1),
    Touch(TouchSampleV1),
}

fn decode_usb_fast_frame(frame_type: u8, payload: &[u8]) -> Option<UsbFastFrame> {
    match frame_type {
        FRAME_GAMEPAD => GamepadStateBinary::decode(payload).map(UsbFastFrame::Gamepad),
        FRAME_MOTION => MotionSampleV1::decode(payload).map(UsbFastFrame::Motion),
        FRAME_TOUCH => TouchSampleV1::decode(payload).map(UsbFastFrame::Touch),
        _ => None,
    }
}

// ─── 设备检测 ──────────────────────────────────────────────

/// 检查是否为已知的 AOA Product ID
pub fn is_aoa_pid(pid: u16) -> bool {
    matches!(
        pid,
        AOA_PID_ACCESSORY
            | AOA_PID_ACCESSORY_ADB
            | AOA_PID_AUDIO
            | AOA_PID_AUDIO_ADB
            | AOA_PID_ACCESSORY_AUDIO
            | AOA_PID_ACCESSORY_AUDIO_ADB
    )
}

/// 扫描已连接的 USB 设备，寻找尚未进入 AOA 模式的 Android 设备
fn find_android_device() -> Result<Option<(rusb::Device<rusb::GlobalContext>, String)>> {
    let devices = rusb::devices()?;
    for device in devices.iter() {
        let desc = match device.device_descriptor() {
            Ok(d) => d,
            Err(e) => {
                warn!("USB: failed to read device descriptor: {}", e);
                continue;
            }
        };
        let vid = desc.vendor_id();
        let pid = desc.product_id();
        // 记录所有 USB 设备（调试用）
        if vid != 0 && pid != 0 {
            info!(
                "USB device: {:04X}:{:04X} (class={:02X})",
                vid,
                pid,
                desc.class_code()
            );
        }
        if ANDROID_VENDOR_IDS.contains(&vid) && !is_aoa_pid(pid) {
            let product = format!("Android {:04X}:{:04X}", vid, pid);
            info!(
                "Found Android device: {} — attempting AOA handshake",
                product
            );
            return Ok(Some((device, product)));
        }
    }
    info!(
        "USB: no Android devices found (scanned {} devices)",
        devices.len()
    );
    Ok(None)
}

/// 扫描已进入 AOA 模式的设备
fn find_aoa_device() -> Result<Option<(rusb::Device<rusb::GlobalContext>, String)>> {
    let devices = rusb::devices()?;
    for device in devices.iter() {
        let desc = match device.device_descriptor() {
            Ok(d) => d,
            Err(_) => continue,
        };
        if is_aoa_pid(desc.product_id()) {
            let name = format!(
                "NexusPad AOA {:04X}:{:04X}",
                desc.vendor_id(),
                desc.product_id()
            );
            info!("Found AOA device: {}", name);
            return Ok(Some((device, name)));
        }
    }
    Ok(None)
}

/// Probe whether the currently attached phone can start or resume an AOA
/// session. This only discovers a known Android device; opening the device here
/// can fail while ADB owns the WinUSB interface and would keep START disabled.
/// The actual open and AOA handshake happen only after START is pressed.
pub fn probe_ready_device() -> Option<String> {
    if let Ok(Some((device, name))) = find_aoa_device() {
        #[cfg(target_os = "windows")]
        if crate::usb_winusb::has_present_aoa_interface() {
            return Some(name);
        }
        if device.open().is_ok() {
            return Some(name);
        }
    }

    let Ok(Some((_device, name))) = find_android_device() else {
        return None;
    };
    Some(name)
}

async fn wait_for_aoa_device(
    timeout: Duration,
) -> Result<Option<(rusb::Device<rusb::GlobalContext>, String)>> {
    let deadline = std::time::Instant::now() + timeout;
    while std::time::Instant::now() < deadline {
        if let Some(device) = find_aoa_device()? {
            return Ok(Some(device));
        }
        tokio::time::sleep(Duration::from_millis(250)).await;
    }
    Ok(None)
}

// ─── AOA 握手 ──────────────────────────────────────────────

/// 向 Android 设备发送 AOA 字符串设置请求
fn set_aoa_string(
    handle: &rusb::DeviceHandle<rusb::GlobalContext>,
    index: u16,
    value: &str,
) -> Result<usize> {
    let request_type = rusb::request_type(
        rusb::Direction::Out,
        rusb::RequestType::Vendor,
        rusb::Recipient::Device,
    );
    handle
        .write_control(
            request_type,
            AOA_SET_STRING_REQUEST,
            0,
            index,
            value.as_bytes(),
            Duration::from_secs(1),
        )
        .map_err(|e| anyhow!("AOA set string {} failed: {}", index, e))
}

/// 查询 Android 设备支持的 AOA 协议版本
fn get_aoa_protocol(handle: &rusb::DeviceHandle<rusb::GlobalContext>) -> Result<u16> {
    let request_type = rusb::request_type(
        rusb::Direction::In,
        rusb::RequestType::Vendor,
        rusb::Recipient::Device,
    );
    let mut buf = [0u8; 2];
    handle
        .read_control(
            request_type,
            AOA_GET_PROTOCOL_REQUEST,
            0,
            0,
            &mut buf,
            Duration::from_secs(1),
        )
        .map_err(|e| anyhow!("AOA get protocol failed: {}", e))?;
    Ok(u16::from_le_bytes(buf))
}

/// 发送 AOA Start Accessory 命令
fn start_accessory(handle: &rusb::DeviceHandle<rusb::GlobalContext>) -> Result<usize> {
    let request_type = rusb::request_type(
        rusb::Direction::Out,
        rusb::RequestType::Vendor,
        rusb::Recipient::Device,
    );
    handle
        .write_control(
            request_type,
            AOA_START_ACCESSORY_REQUEST,
            0,
            0,
            &[],
            Duration::from_secs(1),
        )
        .map_err(|e| anyhow!("AOA start accessory failed: {}", e))
}

/// 对 Android 设备执行完整的 AOA 握手
///
/// 1. 设置 AOA 字符串（制造商、型号等）
/// 2. 发送 Start Accessory 命令
/// 3. 设备将重新枚举为 AOA Accessory
fn perform_aoa_handshake(device: &rusb::Device<rusb::GlobalContext>) -> Result<()> {
    let descriptor = device.device_descriptor()?;
    info!(
        "AOA: Attempting handshake with device VID:PID 0x{:04X}:0x{:04X}",
        descriptor.vendor_id(),
        descriptor.product_id()
    );
    usb_diagnostic(&format!(
        "aoa_open_attempt vid={:04X} pid={:04X}",
        descriptor.vendor_id(),
        descriptor.product_id()
    ));
    // 尝试打开设备——可能因 Windows MTP/ADB 驱动占用而失败
    let handle = match device.open() {
        Ok(h) => h,
        Err(rusb::Error::Access) => {
            usb_diagnostic("aoa_open_error err=Access");
            warn!("AOA: Access denied trying to open device directly, trying interfaces...");
            // 回退：尝试逐个接口打开
            let desc = device.device_descriptor()?;
            for iface_idx in 0..desc.num_configurations() {
                if let Ok(config) = device.config_descriptor(iface_idx) {
                    for iface in config.interfaces() {
                        for iface_desc in iface.descriptors() {
                            if let Ok(h) = device.open() {
                                // 尝试 claim this interface
                                let _ = h.claim_interface(iface_desc.interface_number());
                                info!(
                                    "AOA: opened device via interface {}",
                                    iface_desc.interface_number()
                                );
                                return perform_aoa_with_handle(&h);
                            }
                        }
                    }
                }
            }
            warn!("AOA handshake: failed to open device — Access denied");
            warn!("  → Windows 已识别 Android/AOA 设备，但当前驱动未允许 libusb 访问");
            return Err(anyhow!(
                "USB 权限不足。请在 Zadig 中为当前 Android/AOA 接口安装 WinUSB 驱动"
            ));
        }
        Err(e) => {
            usb_diagnostic(&format!("aoa_open_error err={e}"));
            warn!("AOA handshake: failed to open device — {}", e);
            return Err(anyhow!("无法打开 USB 设备: {}", e));
        }
    };

    usb_diagnostic("aoa_device_opened");
    perform_aoa_with_handle(&handle)
}

fn perform_aoa_with_handle(handle: &rusb::DeviceHandle<rusb::GlobalContext>) -> Result<()> {
    info!("AOA: Starting handshake procedure...");
    usb_diagnostic("aoa_get_protocol_start");
    // 某些设备需要先设置配置和 detach kernel driver
    #[cfg(any(target_os = "linux", target_os = "macos"))]
    {
        info!("AOA: Trying to set config 0 and detach kernel driver...");
        let _ = handle.set_active_configuration(0);
        let _ = handle.detach_kernel_driver(0);
    }
    let protocol = get_aoa_protocol(handle)?;
    info!("AOA: protocol version {}", protocol);
    usb_diagnostic(&format!("aoa_protocol version={protocol}"));
    if protocol == 0 {
        return Err(anyhow!("设备不支持 Android Open Accessory"));
    }

    info!("AOA handshake: setting accessory strings...");
    set_aoa_string(&handle, AOA_STRING_MANUFACTURER, AOA_MANUFACTURER)?;
    info!("AOA: Set manufacturer string");
    set_aoa_string(&handle, AOA_STRING_MODEL, AOA_MODEL)?;
    info!("AOA: Set model string");
    set_aoa_string(&handle, AOA_STRING_DESCRIPTION, AOA_DESCRIPTION)?;
    info!("AOA: Set description string");
    set_aoa_string(&handle, AOA_STRING_VERSION, AOA_VERSION)?;
    info!("AOA: Set version string");
    set_aoa_string(&handle, AOA_STRING_URL, AOA_URL)?;
    info!("AOA: Set URL string");
    set_aoa_string(&handle, AOA_STRING_SERIAL, AOA_SERIAL)?;
    info!("AOA: Set serial string");
    usb_diagnostic("aoa_strings_set");

    info!("AOA handshake: starting accessory mode...");
    start_accessory(&handle)?;
    info!("AOA: Start accessory command sent!");
    usb_diagnostic("aoa_start_command_sent");

    Ok(())
}

// ─── Bulk Transfer 读写 ────────────────────────────────────

/// 查找 Bulk In 和 Bulk Out 端点
fn find_bulk_endpoints(device: &rusb::Device<rusb::GlobalContext>) -> Result<(u8, u8, u16)> {
    let config_desc = device.config_descriptor(0)?;

    let mut bulk_in = None;
    let mut bulk_out = None;
    let mut max_packet_size = 512u16;

    for iface in config_desc.interfaces() {
        for iface_desc in iface.descriptors() {
            for ep in iface_desc.endpoint_descriptors() {
                if ep.transfer_type() == rusb::TransferType::Bulk {
                    if ep.direction() == rusb::Direction::In && bulk_in.is_none() {
                        bulk_in = Some(ep.address());
                        max_packet_size = ep.max_packet_size();
                    } else if ep.direction() == rusb::Direction::Out && bulk_out.is_none() {
                        bulk_out = Some(ep.address());
                    }
                }
            }
        }
    }

    let bulk_in = bulk_in.ok_or_else(|| anyhow!("No Bulk In endpoint found"))?;
    let bulk_out = bulk_out.ok_or_else(|| anyhow!("No Bulk Out endpoint found"))?;

    info!(
        "USB endpoints: Bulk In=0x{:02X}, Bulk Out=0x{:02X}, max_packet={}",
        bulk_in, bulk_out, max_packet_size
    );

    Ok((bulk_in, bulk_out, max_packet_size))
}

// ─── USB 通道发送器 ────────────────────────────────────────

/// USB 发送端，通过 mpsc channel 接收数据，写入 Bulk Out
struct UsbSender {
    tx: mpsc::UnboundedSender<Vec<u8>>,
}

impl UsbSender {
    fn new(tx: mpsc::UnboundedSender<Vec<u8>>) -> Self {
        Self { tx }
    }

    fn send(&self, data: Vec<u8>) -> Result<()> {
        self.tx
            .send(data)
            .map_err(|_| anyhow!("USB sender channel closed"))
    }
}

async fn confirm_usb_controller(
    state: &Arc<ServerState>,
    confirmed: &Arc<AtomicBool>,
    device_name: &str,
    confirm_tx: &mpsc::UnboundedSender<Vec<u8>>,
    ctrl_ok_bytes: &[u8],
    source: &str,
    session_gen: u64,
) {
    // 代际闸门：旧会话泄漏读任务的迟到确认不得污染新会话（问题 7）。
    if !is_current_usb_session(state, session_gen) {
        return;
    }
    if !confirmed.swap(true, Ordering::SeqCst) {
        *state.connected_device.lock().await = Some(device_name.to_string());
        state.emit_gui_event(
            "device-authenticated",
            serde_json::json!({ "device_name": device_name }),
        );
        state.send_event(format!("✅ {} (USB) 已连接", device_name));
        // IME 状态推送可能阻塞（跨进程 IMM32 查询），绝不能在 USB 读循环内
        // await——放到独立任务，避免冻结读取管道导致手机侧积压回放（问题 3）。
        let ime_state = state.clone();
        tokio::spawn(async move {
            ime_state.push_ime_status().await;
        });
        info!("USB controller confirmed by {}", source);
        usb_diagnostic(&format!(
            "session_ready source={source} device={device_name}"
        ));
    }
    let _ = confirm_tx.send(ctrl_ok_bytes.to_vec());
}

// ─── USB 主循环 ────────────────────────────────────────────

/// USB AOA 监听器主入口
///
/// 在后台 tokio task 中运行，持续监听 USB 设备连接。
/// 当检测到 AOA 设备时，建立 Bulk Transfer 通道并开始处理消息。
pub async fn start_usb_listener(
    state: Arc<ServerState>,
    mut stop_rx: broadcast::Receiver<()>,
    stop_flag: Arc<AtomicBool>,
) {
    info!("USB AOA listener started");
    usb_diagnostic("listener_start");

    // 会话结束后禁止在同一物理枚举上自动重建会话（问题 5）：
    // 记录上一会话的设备地址，只有观察到设备消失（重插拔）后才允许新会话。
    // 设备地址在每次重新枚举时变化，可作为「新物理连接事件」的身份。
    let mut last_session_addr: Option<u8> = None;
    let mut saw_absent = false;

    loop {
        // 停止标志优先于 broadcast：broadcast 消息会被会话内层 select 消费，
        // 仅靠 try_recv 会导致监听器残留并在同一枚举上重建会话（STOP 竞态）。
        if stop_flag.load(Ordering::SeqCst) {
            info!("USB AOA listener stopping (stop flag)");
            usb_diagnostic("listener_stop stop_flag");
            break;
        }
        // 检查是否收到停止信号
        if stop_rx.try_recv().is_ok() {
            info!("USB AOA listener stopping");
            usb_diagnostic("listener_stop broadcast");
            break;
        }

        // 阶段 1: 尝试查找已有的 AOA 设备
        match find_aoa_device() {
            Ok(Some((device, name))) => {
                usb_diagnostic(&format!("aoa_device_detected device={name}"));
                saw_absent = false;
                let addr = device.address();
                let same_enumeration = last_session_addr == Some(addr);
                if same_enumeration {
                    // 上一会话结束后设备未重插拔：不得自动重建会话。
                    info!(
                        "AOA device {} still on the same enumeration (addr={}) — waiting for replug",
                        name, addr
                    );
                    tokio::time::sleep(Duration::from_secs(1)).await;
                    continue;
                }
                info!("AOA device found: {}", name);
                if let Err(e) =
                    handle_aoa_device(device, name, &state, &mut stop_rx, &stop_flag).await
                {
                    warn!("AOA device handler error: {}", e);
                }
                // 会话已结束：同一枚举上不再自动重建。
                last_session_addr = Some(addr);
                tokio::time::sleep(Duration::from_secs(1)).await;
                continue;
            }
            Ok(None) => {
                // 设备消失：视为「拔线已发生」，允许下一次物理连接建立新会话。
                if last_session_addr.is_some() {
                    saw_absent = true;
                    last_session_addr = None;
                }
            }
            Err(e) => {
                warn!("USB scan error: {}", e);
                usb_diagnostic(&format!("aoa_scan_error err={e}"));
            }
        }

        // 阶段 2: 尝试查找未进入 AOA 模式的 Android 设备并握手
        match find_android_device() {
            Ok(Some((device, name))) => {
                info!("Android device found: {} — initiating AOA handshake", name);
                usb_diagnostic(&format!("android_device_detected device={name}"));
                match perform_aoa_handshake(&device) {
                    Ok(()) => {
                        info!("AOA handshake sent, waiting for device re-enumeration...");
                        usb_diagnostic("aoa_handshake_sent waiting_for_reenumeration");
                        match wait_for_aoa_device(Duration::from_secs(12)).await {
                            Ok(Some((aoa_device, aoa_name))) => {
                                info!("✅ AOA device ready: {}", aoa_name);
                                usb_diagnostic(&format!("aoa_reenumerated device={aoa_name}"));
                                if let Err(e) = handle_aoa_device(
                                    aoa_device,
                                    aoa_name,
                                    &state,
                                    &mut stop_rx,
                                    &stop_flag,
                                )
                                .await
                                {
                                    warn!("AOA device handler error: {}", e);
                                }
                            }
                            Ok(None) => {
                                warn!("⚠️ AOA handshake sent but device not re-enumerated");
                                warn!(
                                    "Check if your phone supports AOA and USB debugging is enabled"
                                );
                                usb_diagnostic("aoa_reenumeration_timeout");
                            }
                            Err(e) => {
                                warn!("Post-handshake scan error: {}", e);
                                usb_diagnostic(&format!("aoa_reenumeration_scan_error err={e}"));
                            }
                        }
                    }
                    Err(e) => {
                        warn!("AOA handshake failed: {}", e);
                        usb_diagnostic(&format!("aoa_handshake_error err={e}"));
                    }
                }
                tokio::time::sleep(Duration::from_secs(2)).await;
            }
            Ok(None) => {
                // 没有设备，等待后再扫描
                usb_diagnostic("android_scan_empty");
                tokio::time::sleep(Duration::from_secs(3)).await;
            }
            Err(e) => {
                warn!("USB device scan error: {}", e);
                usb_diagnostic(&format!("android_scan_error err={e}"));
                tokio::time::sleep(Duration::from_secs(3)).await;
            }
        }
    }
}

/// 处理一个 AOA 设备的完整生命周期
///
/// 1. 打开设备，找到 Bulk 端点
/// 2. 建立读写通道
/// 3. 无需认证，直接赋予控制权
/// 4. 进入消息循环
async fn handle_aoa_device(
    device: rusb::Device<rusb::GlobalContext>,
    device_name: String,
    state: &Arc<ServerState>,
    stop_rx: &mut broadcast::Receiver<()>,
    stop_flag: &Arc<AtomicBool>,
) -> Result<()> {
    info!("Handling AOA device: {}", device_name);

    // 打开设备并查找端点（带重枚举竞态防护——快速 START 僵持的根因）
    //
    // 手机进入 AOA 配件模式时有 ~1.6s 的「断开→重连→配置完成」窗口
    // （logcat 实测：setUsbConfig(none) DISCONNECT → CONNECT configured=false
    // → CONFIGURED configured=true）。窗口内 open/claim/读配置描述符会失败，
    // 且一旦失败，监听器会把本次枚举标记为「已会话」拒绝重试，与手机侧
    // 10s「Accessory mode enter timeout」互相驱动成无限循环。
    //
    // 这里：1) 先轮询 active_config_descriptor 直到 SET_CONFIGURATION 完成
    // （最多 2s，实测窗口 ~1.6s）；2) 对 open→claim→find_bulk_endpoints
    // 整体重试（8 次 × 400ms ≈ 3.2s），吸收残余竞态。
    let mut handle = None;
    let mut endpoints = None;
    let mut last_open_err: Option<String> = None;
    for attempt in 0u32..8 {
        let mut configured = false;
        for _ in 0..20 {
            if device.active_config_descriptor().is_ok() {
                configured = true;
                break;
            }
            tokio::time::sleep(Duration::from_millis(100)).await;
        }
        if !configured {
            last_open_err = Some("configuration not ready".into());
            usb_diagnostic(&format!(
                "open_race attempt={attempt} phase=config_wait device={device_name}"
            ));
            tokio::time::sleep(Duration::from_millis(400)).await;
            continue;
        }
        match device.open() {
            Ok(h) => {
                // Detach kernel driver if needed
                #[cfg(any(target_os = "linux", target_os = "macos"))]
                {
                    let _ = h.detach_kernel_driver(0);
                }
                match h.claim_interface(0) {
                    Ok(_) => {}
                    Err(e) => warn!("Failed to claim interface 0, continuing anyway: {}", e),
                }
                match find_bulk_endpoints(&device) {
                    Ok(ep) => {
                        endpoints = Some(ep);
                        handle = Some(h);
                        usb_diagnostic(&format!(
                            "open_race success attempt={attempt} device={device_name}"
                        ));
                        break;
                    }
                    Err(e) => {
                        last_open_err = Some(format!("find_bulk_endpoints: {e}"));
                        usb_diagnostic(&format!(
                            "open_race attempt={attempt} phase=endpoints err={e} device={device_name}"
                        ));
                    }
                }
            }
            Err(e) => {
                last_open_err = Some(format!("device.open: {e}"));
                usb_diagnostic(&format!(
                    "open_race attempt={attempt} phase=open err={e} device={device_name}"
                ));
            }
        }
        tokio::time::sleep(Duration::from_millis(400)).await;
    }

    let (handle, (bulk_in, bulk_out, _max_packet)) = match (handle, endpoints) {
        (Some(h), Some(ep)) => (h, ep),
        _ => {
            let err = last_open_err.unwrap_or_else(|| "unknown".into());
            warn!("Failed to open AOA device after retries: {}", err);
            #[cfg(target_os = "windows")]
            {
                warn!("Trying native WinUSB AOA backend...");
                return handle_aoa_device_winusb(device_name, state, stop_rx, stop_flag).await;
            }
            #[cfg(not(target_os = "windows"))]
            {
                return Err(anyhow!("Failed to open AOA device: {}", err));
            }
        }
    };
    info!("Successfully opened AOA device");

    // 创建发送通道
    let (send_tx, mut send_rx) = mpsc::unbounded_channel::<Vec<u8>>();

    // 标记为活跃控制器（免认证）
    {
        let mut active_usb = state.active_usb.lock().await;
        if active_usb.is_some() {
            warn!("USB: another USB device already active, rejecting");
            return Err(anyhow!("USB slot already occupied"));
        }
        *active_usb = Some(send_tx.clone());
    }
    // 新会话代际：旧会话的所有副作用（confirm/清理）都必须携带该代际校验。
    let session_gen = state.usb_session_gen.fetch_add(1, Ordering::SeqCst) + 1;
    usb_diagnostic(&format!(
        "session_start gen={session_gen} backend=libusb device={device_name}"
    ));

    *state.usb_device_name.lock().await = Some(device_name.clone());

    // 踢掉 WS 控制器（如果有）
    if let Some((_, old_ws_tx)) = state.active_ws.lock().await.take() {
        let kick = serde_json::json!({"a": "wait", "reason": "kicked"}).to_string();
        let _ = old_ws_tx.send(axum::extract::ws::Message::Text(kick.into()));
        let _ = old_ws_tx.send(axum::extract::ws::Message::Close(Some(
            axum::extract::ws::CloseFrame {
                code: 4001,
                reason: "USB controller".into(),
            },
        )));
    }

    // 释放旧手柄所有权；ctrl_ok 在收到 usb_hello/首个有效帧时由
    // confirm_usb_controller 发送——不提前确认（问题 3：控制面未验证前
    // 不得让手机进入已连接状态）。
    state.release_gamepad_for_owner_switch(crate::server::SESSION_USB);
    let ctrl_ok = serde_json::to_string(&ServerMsg::CtrlOk { proot: None }).unwrap();
    let ctrl_ok_frame = TlvFrame {
        frame_type: FRAME_CONTROL,
        payload: ctrl_ok.into_bytes(),
    };
    let ctrl_ok_bytes = ctrl_ok_frame.encode();

    state.emit_gui_event(
        "usb-aoa-ready",
        serde_json::json!({ "device_name": device_name }),
    );
    state.send_event(format!(
        "🔌 {} (USB) AOA 管道已打开，等待手机端确认",
        device_name
    ));
    info!(
        "USB bulk channel ready, waiting for first phone frame: {}",
        device_name
    );

    // ─── Bulk 读写循环 ──────────────────────────────────────

    // 读、写任务通过 Mutex 串行访问同一 libusb 句柄。
    // 实测：并发调用（Arc 直连）会在本机 libusb Windows 后端破坏下行写完成
    // （ctrl_ok 发出但手机收不到），导致握手循环失败——必须保持串行。
    // 读超时已收紧到 10ms，写不阻塞时锁持有时间极短，不影响上行吞吐。
    let read_handle = Arc::new(Mutex::new(handle));
    let write_handle = read_handle.clone();

    // 读线程: Bulk In → TLV 解码 → 消息分发
    let state_read = state.clone();
    let confirmed = Arc::new(AtomicBool::new(false));
    let confirmed_read = confirmed.clone();
    let auto_launch_task = schedule_phone_auto_launch(confirmed.clone());
    let device_name_read = device_name.clone();
    let confirm_tx = send_tx.clone();
    let ctrl_ok_on_confirm = ctrl_ok_bytes.clone();
    // 下行心跳：供手机端检测桌面进程失联（问题 2）
    let downlink_heartbeat = spawn_downlink_heartbeat(send_tx.clone());
    let mut read_task = tokio::spawn(async move {
        crate::perf::boost_current_thread();
        let mut buf = vec![0u8; 4096];
        let mut pending = Vec::new();
        // liveness 看门狗：任何成功读到的帧（含心跳）都会刷新 last_frame_at。
        // 手机进程被杀/退后台且未告辞时，AOA 设备可能仍保持枚举但不再产生数据；
        // 此时仅靠 detach_task 的枚举检测无法发现失联（问题 1）。
        let mut last_frame_at = std::time::Instant::now();
        // 首个输入帧诊断：记录确认后第一帧到达时间（问题 3 时间线）。
        let session_started_at = std::time::Instant::now();
        let mut first_input_logged = false;
        // 各 TLV 帧类型的首帧时间戳（问题 3 手机发送时间线诊断）。
        let mut first_seen_at: [Option<u128>; 256] = [None; 256];
        // 读循环活性诊断：每 2s 打点 + 前 20 次读结果（定位问题 3 卡点）。
        let mut read_counter: u64 = 0;
        let mut last_activity_log_at = std::time::Instant::now();
        // 吞吐率诊断：2s 窗口内收到的数据帧数 + 最大帧间隔（ms）。
        // 全速率健康标准：frames ≈ 2×上报率，gap_max_ms 远小于 16ms（60fps）。
        let mut data_frames_since_log: u64 = 0;
        let mut gap_max_ms: u64 = 0;
        'read_loop: loop {
            let n = {
                let h = read_handle.lock().await;
                match h.read_bulk(bulk_in, &mut buf, Duration::from_millis(10)) {
                    Ok(n) => n,
                    Err(rusb::Error::Timeout) => {
                        read_counter += 1;
                        if read_counter <= 20 {
                            usb_diagnostic(&format!(
                                "read_loop_diag gen={session_gen} read=timeout n={read_counter}"
                            ));
                        }
                        if last_activity_log_at.elapsed() >= Duration::from_secs(2) {
                            last_activity_log_at = std::time::Instant::now();
                            usb_diagnostic(&format!(
                                "read_loop_alive gen={session_gen} stage=timeout_branch reads={read_counter} pending={} last_frame_ms={}",
                                pending.len(),
                                last_frame_at.elapsed().as_millis()
                            ));
                        }
                        if confirmed_read.load(Ordering::SeqCst)
                            && liveness_expired(last_frame_at, std::time::Instant::now())
                        {
                            info!(
                                "USB: liveness timeout — no frames for {:?}, phone gone",
                                USB_LIVENESS_TIMEOUT
                            );
                            usb_diagnostic(&format!(
                                "liveness_timeout gen={session_gen} device={device_name_read}"
                            ));
                            break;
                        }
                        if !confirmed_read.load(Ordering::SeqCst)
                            && last_frame_at.elapsed() > USB_CONFIRM_TIMEOUT
                        {
                            info!(
                                "USB: no phone confirmation within {:?} — closing channel",
                                USB_CONFIRM_TIMEOUT
                            );
                            break;
                        }
                        // 设备消失由 detach_task（每 250ms 一次枚举）与 select 处理；
                        // 这里不再逐超时全量重枚举，避免拖慢初始握手窗口（问题 3）。
                        continue;
                    }
                    Err(rusb::Error::NoDevice) => {
                        info!("USB: device disconnected (NoDevice)");
                        break;
                    }
                    Err(rusb::Error::Pipe) => {
                        info!("USB: device disconnected (Pipe)");
                        break;
                    }
                    Err(e) => {
                        warn!("USB read error: {}", e);
                        break;
                    }
                }
            };

            if n == 0 {
                continue;
            }
            read_counter += 1;
            if read_counter <= 20 {
                usb_diagnostic(&format!(
                    "read_loop_diag gen={session_gen} read=data bytes={n} n={read_counter}"
                ));
            }
            let frame_at = std::time::Instant::now();
            let gap_ms = frame_at.duration_since(last_frame_at).as_millis() as u64;
            last_frame_at = frame_at;
            data_frames_since_log += 1;
            gap_max_ms = gap_max_ms.max(gap_ms);
            if gap_ms > 60 {
                usb_diagnostic(&format!("read_gap gen={session_gen} gap_ms={gap_ms}"));
            }
            if last_activity_log_at.elapsed() >= Duration::from_secs(2) {
                last_activity_log_at = std::time::Instant::now();
                usb_diagnostic(&format!(
                    "read_rate gen={session_gen} frames={data_frames_since_log} gap_max_ms={gap_max_ms}"
                ));
                data_frames_since_log = 0;
                gap_max_ms = 0;
            }

            // 追加到待处理缓冲区
            pending.extend_from_slice(&buf[..n]);

            // 尝试解码 TLV 帧
            while let Some((frame_type, payload_len, consumed)) = TlvFrame::header(&pending) {
                let payload_start = 3;
                let payload_end = payload_start + payload_len;
                // 各帧类型首帧时间戳（问题 3 诊断）
                let ft = frame_type as usize;
                if ft < 256 && first_seen_at[ft].is_none() {
                    let elapsed = session_started_at.elapsed().as_millis();
                    first_seen_at[ft] = Some(elapsed);
                    usb_diagnostic(&format!(
                        "first_frame_type gen={session_gen} type=0x{ft:02X} elapsed_ms={elapsed}"
                    ));
                }

                if frame_type == FRAME_CONTROL
                    && is_usb_disconnect_payload(&pending[payload_start..payload_end])
                {
                    pending.drain(..consumed);
                    info!("USB: phone requested session disconnect");
                    break 'read_loop;
                }

                if frame_type == FRAME_CONTROL
                    && is_usb_hello_payload(&pending[payload_start..payload_end])
                {
                    pending.drain(..consumed);
                    confirm_usb_controller(
                        &state_read,
                        &confirmed_read,
                        &device_name_read,
                        &confirm_tx,
                        &ctrl_ok_on_confirm,
                        "usb_hello",
                        session_gen,
                    )
                    .await;
                    continue;
                }

                if frame_type == FRAME_CONTROL {
                    // 手机端时间线 diag 帧（问题 3 诊断）：原样记录到达时间。
                    if let Ok(text) = std::str::from_utf8(&pending[payload_start..payload_end]) {
                        if let Ok(value) = serde_json::from_str::<serde_json::Value>(text) {
                            if value.get("a").and_then(|a| a.as_str()) == Some("diag") {
                                usb_diagnostic(&format!(
                                    "phone_diag gen={session_gen} arrival_ms={} payload={}",
                                    session_started_at.elapsed().as_millis(),
                                    text
                                ));
                            }
                        }
                    }
                }

                if !confirmed_read.load(Ordering::SeqCst) {
                    confirm_usb_controller(
                        &state_read,
                        &confirmed_read,
                        &device_name_read,
                        &confirm_tx,
                        &ctrl_ok_on_confirm,
                        "first valid frame",
                        session_gen,
                    )
                    .await;
                }

                if let Some(frame) =
                    decode_usb_fast_frame(frame_type, &pending[payload_start..payload_end])
                {
                    if !first_input_logged && confirmed_read.load(Ordering::SeqCst) {
                        first_input_logged = true;
                        usb_diagnostic(&format!(
                            "first_fastframe_dispatch gen={session_gen} type={frame_type} elapsed_ms={}",
                            session_started_at.elapsed().as_millis()
                        ));
                    }
                    let dispatch_t0 = std::time::Instant::now();
                    match frame {
                        UsbFastFrame::Gamepad(gamepad) => state_read
                            .handle_usb_gamepad_binary(&gamepad, crate::server::SESSION_USB),
                        UsbFastFrame::Motion(motion) => {
                            state_read.handle_motion_binary(&motion, crate::server::SESSION_USB)
                        }
                        UsbFastFrame::Touch(touch) => {
                            state_read.handle_touch_binary(&touch, crate::server::SESSION_USB)
                        }
                    }
                    let dispatch_ms = dispatch_t0.elapsed().as_millis() as u64;
                    if dispatch_ms > 20 {
                        usb_diagnostic(&format!(
                            "dispatch_slow gen={session_gen} type={frame_type} dur_ms={dispatch_ms}"
                        ));
                    }
                    pending.drain(..consumed);
                    continue;
                }

                let frame = TlvFrame {
                    frame_type,
                    payload: pending[payload_start..payload_end].to_vec(),
                };
                pending.drain(..consumed);

                // 上行心跳时钟同步字段（手机→桌面）：[8B p_send][8B d_echo][8B p_hold]
                // 用于手柄端到端延迟的绝对偏移估计（三传输通用）。
                if frame.frame_type == FRAME_HEARTBEAT && frame.payload.len() >= 24 {
                    let p_send =
                        u64::from_be_bytes(frame.payload[0..8].try_into().unwrap_or([0u8; 8]));
                    let d_echo =
                        u64::from_be_bytes(frame.payload[8..16].try_into().unwrap_or([0u8; 8]));
                    let p_hold =
                        u64::from_be_bytes(frame.payload[16..24].try_into().unwrap_or([0u8; 8]));
                    state_read
                        .gamepad_metrics
                        .lock()
                        .unwrap_or_else(|poisoned| poisoned.into_inner())
                        .record_heartbeat(p_send, d_echo, p_hold);
                }

                let msg = match frame.frame_type {
                    FRAME_INPUT => {
                        if frame.payload.is_empty() {
                            continue;
                        }
                        crate::codec::decode_input_move(&frame.payload)
                            .map(|(x, y)| ClientMessage::BinaryMove { x, y })
                            .or_else(|| {
                                crate::codec::decode_input_scroll(&frame.payload)
                                    .map(|(x, y)| ClientMessage::BinaryScroll { x, y })
                            })
                    }
                    FRAME_CONTROL => String::from_utf8(frame.payload)
                        .ok()
                        .and_then(|s| ClientMessage::from_text(&s)),
                    FRAME_HEARTBEAT => Some(ClientMessage::Heartbeat),
                    _ => None,
                };

                if let Some(msg) = msg {
                    // 首个非心跳输入帧时间线（问题 3 诊断）
                    if !first_input_logged
                        && !matches!(msg, ClientMessage::Heartbeat)
                        && confirmed_read.load(Ordering::SeqCst)
                    {
                        first_input_logged = true;
                        usb_diagnostic(&format!(
                            "first_input_dispatch gen={session_gen} elapsed_ms={}",
                            session_started_at.elapsed().as_millis()
                        ));
                    }
                    crate::server::handle_client_message_static(
                        msg,
                        &state_read,
                        crate::server::SESSION_USB,
                    )
                    .await;
                }
            }
        }
    });

    // 写线程: channel → Bulk Out
    let write_task = tokio::spawn(async move {
        crate::perf::boost_current_thread();
        while let Some(data) = send_rx.recv().await {
            let write_t0 = std::time::Instant::now();
            let result = {
                let h = write_handle.lock().await;
                h.write_bulk(bulk_out, &data, Duration::from_millis(100))
            };
            // 锁已释放后再落日志（诊断 IO 不再额外占锁）
            let total_ms = write_t0.elapsed().as_millis() as u64;
            if total_ms > 10 {
                usb_diagnostic(&format!(
                    "usb_write gen={session_gen} total_ms={total_ms} bytes={} result={:?}",
                    data.len(),
                    result.as_ref().err()
                ));
            }
            match result {
                Ok(_) => {}
                Err(rusb::Error::NoDevice) | Err(rusb::Error::Pipe) => {
                    info!("USB write: device disconnected");
                    break;
                }
                Err(e) => {
                    warn!("USB write error: {}", e);
                }
            }
        }
    });

    // 等待停止信号或设备断开
    let detach_flag = stop_flag.clone();
    let mut detach_task = tokio::spawn(async move {
        loop {
            tokio::time::sleep(Duration::from_millis(250)).await;
            if detach_flag.load(Ordering::SeqCst) || matches!(find_aoa_device(), Ok(None)) {
                break;
            }
        }
    });

    let (stopped_by_signal, read_task_finished) = tokio::select! {
        _ = stop_rx.recv() => {
            info!("USB: received stop signal");
            (true, false)
        }
        _ = &mut read_task => {
            info!("USB: read task ended (device disconnected)");
            (false, true)
        }
        _ = &mut detach_task => {
            if stop_flag.load(Ordering::SeqCst) {
                info!("USB: stop flag set");
                (true, false)
            } else {
                info!("USB: AOA device disappeared");
                (false, false)
            }
        }
    };

    detach_task.abort();
    auto_launch_task.abort();
    downlink_heartbeat.abort();
    if !read_task_finished {
        read_task.abort();
        let _ = tokio::time::timeout(Duration::from_millis(500), &mut read_task).await;
    }

    // 清理
    write_task.abort();
    let _ = write_task.await;

    if confirmed.load(Ordering::SeqCst) {
        state.send_event(format!("❌ {} (USB) 已断开", device_name));
    } else {
        state.send_event(format!(
            "⚠ {} (USB) AOA 管道已关闭，手机端未确认",
            device_name
        ));
    }

    // 统一幂等复位入口（清槽位、清设备名、销毁手柄、发 GUI 事件）。
    // 代际闸门：旧会话迟到的清理不得误清新会话（问题 7）。
    let reason = if stopped_by_signal {
        crate::server::ResetReason::ServerStop
    } else {
        crate::server::ResetReason::SessionEnd
    };
    if is_current_usb_session(state, session_gen) {
        usb_diagnostic(&format!(
            "session_end gen={session_gen} stopped_by_signal={stopped_by_signal} device={device_name}"
        ));
        state.reset_session(reason, Some(&device_name), false).await;
    } else {
        info!(
            "USB: skipping stale session cleanup (gen={}, current={})",
            session_gen,
            state.usb_session_gen.load(Ordering::SeqCst)
        );
    }

    info!("USB controller disconnected: {}", device_name);
    Ok(())
}

#[cfg(target_os = "windows")]
async fn handle_aoa_device_winusb(
    device_name: String,
    state: &Arc<ServerState>,
    stop_rx: &mut broadcast::Receiver<()>,
    stop_flag: &Arc<AtomicBool>,
) -> Result<()> {
    // WinUSB 路径同样防护重枚举竞态（快速 START 僵持根因）：
    // 手机进入配件模式的 ~1.6s「断开→重连→配置完成」窗口内 open 会失败，
    // 重试 8 次 × 400ms 吸收该窗口。
    let mut device = None;
    let mut last_err: Option<String> = None;
    for attempt in 0u32..8 {
        match crate::usb_winusb::WinUsbAoaDevice::open_any() {
            Ok(d) => {
                device = Some(d);
                usb_diagnostic(&format!("winusb_open_retry success attempt={attempt}"));
                break;
            }
            Err(e) => {
                last_err = Some(e.to_string());
                usb_diagnostic(&format!("winusb_open_retry attempt={attempt} err={e}"));
                tokio::time::sleep(Duration::from_millis(400)).await;
            }
        }
    }
    let device = device.ok_or_else(|| {
        anyhow!(
            "Failed to open WinUSB AOA device after retries: {}",
            last_err.unwrap_or_else(|| "unknown".into())
        )
    })?;
    let device_name = format!("{} (WinUSB)", device_name);

    let (send_tx, mut send_rx) = mpsc::unbounded_channel::<Vec<u8>>();

    {
        let mut active_usb = state.active_usb.lock().await;
        if active_usb.is_some() {
            warn!("USB: another USB device already active, rejecting");
            return Err(anyhow!("USB slot already occupied"));
        }
        *active_usb = Some(send_tx.clone());
    }
    // 新会话代际：旧会话的所有副作用（confirm/清理）都必须携带该代际校验。
    let session_gen = state.usb_session_gen.fetch_add(1, Ordering::SeqCst) + 1;
    usb_diagnostic(&format!(
        "session_start gen={session_gen} backend=winusb device={device_name}"
    ));

    *state.usb_device_name.lock().await = Some(device_name.clone());

    if let Some((_, old_ws_tx)) = state.active_ws.lock().await.take() {
        let kick = serde_json::json!({"a": "wait", "reason": "kicked"}).to_string();
        let _ = old_ws_tx.send(axum::extract::ws::Message::Text(kick.into()));
        let _ = old_ws_tx.send(axum::extract::ws::Message::Close(Some(
            axum::extract::ws::CloseFrame {
                code: 4001,
                reason: "USB controller".into(),
            },
        )));
    }

    state.release_gamepad_for_owner_switch(crate::server::SESSION_USB);
    let ctrl_ok = serde_json::to_string(&ServerMsg::CtrlOk { proot: None }).unwrap();
    let ctrl_ok_frame = TlvFrame {
        frame_type: FRAME_CONTROL,
        payload: ctrl_ok.into_bytes(),
    };
    let ctrl_ok_bytes = ctrl_ok_frame.encode();

    state.emit_gui_event(
        "usb-aoa-ready",
        serde_json::json!({ "device_name": device_name }),
    );
    state.send_event(format!(
        "🔌 {} (USB) AOA 管道已打开，等待手机端确认",
        device_name
    ));
    info!(
        "USB WinUSB bulk channel ready, waiting for first phone frame: {}",
        device_name
    );

    // WinUSB supports concurrent transfers on separate IN/OUT bulk pipes.
    // Serializing both directions behind one mutex can starve keepalives while
    // a blocking read is in progress, so share the interface handle directly.
    let shared_device = Arc::new(device);
    let read_device = shared_device.clone();
    let write_device = shared_device.clone();

    let state_read = state.clone();
    let confirmed = Arc::new(AtomicBool::new(false));
    let confirmed_read = confirmed.clone();
    let auto_launch_task = schedule_phone_auto_launch(confirmed.clone());
    let device_name_read = device_name.clone();
    let confirm_tx = send_tx.clone();
    let ctrl_ok_on_confirm = ctrl_ok_bytes.clone();
    // 下行心跳：供手机端检测桌面进程失联（问题 2）
    let downlink_heartbeat = spawn_downlink_heartbeat(send_tx.clone());
    let mut read_task = tokio::spawn(async move {
        crate::perf::boost_current_thread();
        let mut buf = vec![0u8; 4096];
        let mut pending = Vec::new();
        // liveness 看门狗：WinUSB 读带 10ms 超时，任何成功读到的帧刷新 last_frame_at。
        let mut last_frame_at = std::time::Instant::now();
        // 首个输入帧诊断：记录确认后第一帧到达时间（问题 3 时间线）。
        let session_started_at = std::time::Instant::now();
        let mut first_input_logged = false;
        // 各 TLV 帧类型的首帧时间戳（问题 3 手机发送时间线诊断）。
        let mut first_seen_at: [Option<u128>; 256] = [None; 256];
        // 读循环活性诊断：每 2s 打点 + 前 20 次读结果（定位问题 3 卡点）。
        let mut read_counter: u64 = 0;
        let mut last_activity_log_at = std::time::Instant::now();
        // 吞吐率诊断：2s 窗口内收到的数据帧数 + 最大帧间隔（ms）。
        // 全速率健康标准：frames ≈ 2×上报率，gap_max_ms 远小于 16ms（60fps）。
        let mut data_frames_since_log: u64 = 0;
        let mut gap_max_ms: u64 = 0;
        'read_loop: loop {
            let n = {
                match read_device.read(&mut buf) {
                    Ok(Some(n)) => n,
                    Ok(None) => {
                        read_counter += 1;
                        if read_counter <= 20 {
                            usb_diagnostic(&format!(
                                "read_loop_diag gen={session_gen} read=timeout n={read_counter}"
                            ));
                        }
                        if last_activity_log_at.elapsed() >= Duration::from_secs(2) {
                            last_activity_log_at = std::time::Instant::now();
                            usb_diagnostic(&format!(
                                "read_loop_alive gen={session_gen} stage=timeout_branch reads={read_counter} pending={} last_frame_ms={}",
                                pending.len(),
                                last_frame_at.elapsed().as_millis()
                            ));
                        }
                        if confirmed_read.load(Ordering::SeqCst)
                            && liveness_expired(last_frame_at, std::time::Instant::now())
                        {
                            info!(
                                "USB WinUSB: liveness timeout — no frames for {:?}, phone gone",
                                USB_LIVENESS_TIMEOUT
                            );
                            usb_diagnostic(&format!(
                                "liveness_timeout gen={session_gen} device={device_name_read}"
                            ));
                            break;
                        }
                        if !confirmed_read.load(Ordering::SeqCst)
                            && last_frame_at.elapsed() > USB_CONFIRM_TIMEOUT
                        {
                            info!(
                                "USB WinUSB: no phone confirmation within {:?} — closing channel",
                                USB_CONFIRM_TIMEOUT
                            );
                            break;
                        }
                        // 接口消失由 detach_task 与 select 处理，不逐超时重枚举。
                        continue;
                    }
                    Err(e) => {
                        warn!("WinUSB read error: {}", e);
                        break;
                    }
                }
            };

            if n == 0 {
                continue;
            }
            read_counter += 1;
            if read_counter <= 20 {
                usb_diagnostic(&format!(
                    "read_loop_diag gen={session_gen} read=data bytes={n} n={read_counter}"
                ));
            }
            let frame_at = std::time::Instant::now();
            let gap_ms = frame_at.duration_since(last_frame_at).as_millis() as u64;
            last_frame_at = frame_at;
            data_frames_since_log += 1;
            gap_max_ms = gap_max_ms.max(gap_ms);
            if gap_ms > 60 {
                usb_diagnostic(&format!("read_gap gen={session_gen} gap_ms={gap_ms}"));
            }
            if last_activity_log_at.elapsed() >= Duration::from_secs(2) {
                last_activity_log_at = std::time::Instant::now();
                usb_diagnostic(&format!(
                    "read_rate gen={session_gen} frames={data_frames_since_log} gap_max_ms={gap_max_ms}"
                ));
                data_frames_since_log = 0;
                gap_max_ms = 0;
            }

            pending.extend_from_slice(&buf[..n]);

            while let Some((frame_type, payload_len, consumed)) = TlvFrame::header(&pending) {
                let payload_start = 3;
                let payload_end = payload_start + payload_len;
                // 各帧类型首帧时间戳（问题 3 诊断）
                let ft = frame_type as usize;
                if ft < 256 && first_seen_at[ft].is_none() {
                    let elapsed = session_started_at.elapsed().as_millis();
                    first_seen_at[ft] = Some(elapsed);
                    usb_diagnostic(&format!(
                        "first_frame_type gen={session_gen} type=0x{ft:02X} elapsed_ms={elapsed}"
                    ));
                }

                if frame_type == FRAME_CONTROL
                    && is_usb_disconnect_payload(&pending[payload_start..payload_end])
                {
                    pending.drain(..consumed);
                    info!("USB WinUSB: phone requested session disconnect");
                    break 'read_loop;
                }

                if frame_type == FRAME_CONTROL
                    && is_usb_hello_payload(&pending[payload_start..payload_end])
                {
                    pending.drain(..consumed);
                    confirm_usb_controller(
                        &state_read,
                        &confirmed_read,
                        &device_name_read,
                        &confirm_tx,
                        &ctrl_ok_on_confirm,
                        "winusb usb_hello",
                        session_gen,
                    )
                    .await;
                    continue;
                }

                if !confirmed_read.load(Ordering::SeqCst) {
                    confirm_usb_controller(
                        &state_read,
                        &confirmed_read,
                        &device_name_read,
                        &confirm_tx,
                        &ctrl_ok_on_confirm,
                        "winusb first valid frame",
                        session_gen,
                    )
                    .await;
                }

                if let Some(frame) =
                    decode_usb_fast_frame(frame_type, &pending[payload_start..payload_end])
                {
                    if !first_input_logged && confirmed_read.load(Ordering::SeqCst) {
                        first_input_logged = true;
                        usb_diagnostic(&format!(
                            "first_fastframe_dispatch gen={session_gen} type={frame_type} elapsed_ms={}",
                            session_started_at.elapsed().as_millis()
                        ));
                    }
                    let dispatch_t0 = std::time::Instant::now();
                    match frame {
                        UsbFastFrame::Gamepad(gamepad) => state_read
                            .handle_usb_gamepad_binary(&gamepad, crate::server::SESSION_USB),
                        UsbFastFrame::Motion(motion) => {
                            state_read.handle_motion_binary(&motion, crate::server::SESSION_USB)
                        }
                        UsbFastFrame::Touch(touch) => {
                            state_read.handle_touch_binary(&touch, crate::server::SESSION_USB)
                        }
                    }
                    let dispatch_ms = dispatch_t0.elapsed().as_millis() as u64;
                    if dispatch_ms > 20 {
                        usb_diagnostic(&format!(
                            "dispatch_slow gen={session_gen} type={frame_type} dur_ms={dispatch_ms}"
                        ));
                    }
                    pending.drain(..consumed);
                    continue;
                }

                let frame = TlvFrame {
                    frame_type,
                    payload: pending[payload_start..payload_end].to_vec(),
                };
                pending.drain(..consumed);

                // 上行心跳时钟同步字段（手机→桌面）：[8B p_send][8B d_echo][8B p_hold]
                // 用于手柄端到端延迟的绝对偏移估计（三传输通用）。
                if frame.frame_type == FRAME_HEARTBEAT && frame.payload.len() >= 24 {
                    let p_send =
                        u64::from_be_bytes(frame.payload[0..8].try_into().unwrap_or([0u8; 8]));
                    let d_echo =
                        u64::from_be_bytes(frame.payload[8..16].try_into().unwrap_or([0u8; 8]));
                    let p_hold =
                        u64::from_be_bytes(frame.payload[16..24].try_into().unwrap_or([0u8; 8]));
                    state_read
                        .gamepad_metrics
                        .lock()
                        .unwrap_or_else(|poisoned| poisoned.into_inner())
                        .record_heartbeat(p_send, d_echo, p_hold);
                }

                let msg = match frame.frame_type {
                    FRAME_INPUT => {
                        if frame.payload.is_empty() {
                            continue;
                        }
                        crate::codec::decode_input_move(&frame.payload)
                            .map(|(x, y)| ClientMessage::BinaryMove { x, y })
                            .or_else(|| {
                                crate::codec::decode_input_scroll(&frame.payload)
                                    .map(|(x, y)| ClientMessage::BinaryScroll { x, y })
                            })
                    }
                    FRAME_CONTROL => String::from_utf8(frame.payload)
                        .ok()
                        .and_then(|s| ClientMessage::from_text(&s)),
                    FRAME_HEARTBEAT => Some(ClientMessage::Heartbeat),
                    _ => None,
                };

                if let Some(msg) = msg {
                    // 首个非心跳输入帧时间线（问题 3 诊断）
                    if !first_input_logged
                        && !matches!(msg, ClientMessage::Heartbeat)
                        && confirmed_read.load(Ordering::SeqCst)
                    {
                        first_input_logged = true;
                        usb_diagnostic(&format!(
                            "first_input_dispatch gen={session_gen} elapsed_ms={}",
                            session_started_at.elapsed().as_millis()
                        ));
                    }
                    crate::server::handle_client_message_static(
                        msg,
                        &state_read,
                        crate::server::SESSION_USB,
                    )
                    .await;
                }
            }
        }
    });

    let write_task = tokio::spawn(async move {
        crate::perf::boost_current_thread();
        while let Some(data) = send_rx.recv().await {
            if let Err(e) = write_device.write(&data) {
                warn!("WinUSB write error: {}", e);
                tokio::time::sleep(Duration::from_millis(50)).await;
            }
        }
    });

    let detach_flag = stop_flag.clone();
    let mut detach_task = tokio::spawn(async move {
        loop {
            tokio::time::sleep(Duration::from_millis(250)).await;
            if detach_flag.load(Ordering::SeqCst) || !crate::usb_winusb::has_present_aoa_interface()
            {
                break;
            }
        }
    });

    let (stopped_by_signal, read_task_finished) = tokio::select! {
        _ = stop_rx.recv() => {
            info!("USB WinUSB: received stop signal");
            (true, false)
        }
        _ = &mut read_task => {
            info!("USB WinUSB: read task ended");
            (false, true)
        }
        _ = &mut detach_task => {
            if stop_flag.load(Ordering::SeqCst) {
                info!("USB WinUSB: stop flag set");
                (true, false)
            } else {
                info!("USB WinUSB: AOA interface disappeared");
                (false, false)
            }
        }
    };

    detach_task.abort();
    auto_launch_task.abort();
    downlink_heartbeat.abort();
    if !read_task_finished {
        read_task.abort();
        let _ = tokio::time::timeout(Duration::from_millis(500), &mut read_task).await;
    }
    write_task.abort();
    let _ = write_task.await;
    drop(shared_device);

    if confirmed.load(Ordering::SeqCst) {
        state.send_event(format!("❌ {} (USB) 已断开", device_name));
    } else {
        state.send_event(format!(
            "⚠ {} (USB) AOA 管道已关闭，手机端未确认",
            device_name
        ));
    }

    // 统一幂等复位入口（清槽位、清设备名、销毁手柄、发 GUI 事件）。
    // 代际闸门：旧会话迟到的清理不得误清新会话（问题 7）。
    let reason = if stopped_by_signal {
        crate::server::ResetReason::ServerStop
    } else {
        crate::server::ResetReason::SessionEnd
    };
    if is_current_usb_session(state, session_gen) {
        usb_diagnostic(&format!(
            "session_end gen={session_gen} stopped_by_signal={stopped_by_signal} device={device_name}"
        ));
        state.reset_session(reason, Some(&device_name), false).await;
    } else {
        info!(
            "USB WinUSB: skipping stale session cleanup (gen={}, current={})",
            session_gen,
            state.usb_session_gen.load(Ordering::SeqCst)
        );
    }

    info!("USB WinUSB controller disconnected: {}", device_name);
    Ok(())
}

// ─── 驱动检测 ──────────────────────────────────────────────

/// 检查 USB 支持是否可用
/// - 只要 libusb 能正常初始化，就返回 true
/// - 如果发现有设备但无法访问，会提供更详细的信息
pub fn check_usb_driver() -> bool {
    match rusb::devices() {
        Ok(devices) => {
            info!("USB check: libusb OK, found {} USB devices", devices.len());

            // 检查是否有 AOA 设备已经可以访问
            for device in devices.iter() {
                let desc = match device.device_descriptor() {
                    Ok(d) => d,
                    Err(_) => continue,
                };
                if is_aoa_pid(desc.product_id()) {
                    if device.open().is_ok() {
                        info!("USB check: found accessible AOA device");
                        return true;
                    }
                }
            }

            // 如果没有 AOA 设备，或者无法访问，也返回 true，因为 libusb 本身工作正常
            // 我们不因为设备驱动问题而阻止用户尝试
            true
        }
        Err(e) => {
            warn!("USB check: libusb not available: {}", e);
            false // libusb 本身不可用，这才是真正的问题
        }
    }
}

#[cfg(target_os = "windows")]
pub fn driver_version() -> Option<String> {
    use std::os::windows::process::CommandExt;
    use std::process::Command;

    const CREATE_NO_WINDOW: u32 = 0x08000000;

    let script = r#"$paths = @((Join-Path $env:windir 'System32\drivers\WinUSB.sys'), (Join-Path $env:windir 'System32\winusb.dll')); foreach ($p in $paths) { if (Test-Path $p) { $v = (Get-Item $p).VersionInfo.FileVersion; if ($v) { $v; break } } }"#;
    let output = Command::new("powershell")
        .args(["-NoProfile", "-NonInteractive", "-Command", script])
        .creation_flags(CREATE_NO_WINDOW)
        .output()
        .ok()?;
    let version = String::from_utf8_lossy(&output.stdout).trim().to_string();
    (!version.is_empty()).then_some(version)
}

#[cfg(not(target_os = "windows"))]
pub fn driver_version() -> Option<String> {
    None
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn usb_fast_frame_decoder_accepts_touch_alongside_gamepad_and_motion() {
        let touch_payload = [
            0x01, 0x07, 0x01, 0x02, 0x03, 0x04, 0x01, 0x02, 0x03, 0x04, 0x05, 0x06, 0x07, 0x08,
            0x2A, 0xAB, 0xD6, 0x2C, 0x7F, 0x7F, 0xE7, 0x3A,
        ];
        let decoded = decode_usb_fast_frame(FRAME_TOUCH, &touch_payload)
            .expect("USB touch frame should be dispatched");
        let UsbFastFrame::Touch(touch) = decoded else {
            panic!("USB touch frame decoded as the wrong fast-frame type");
        };
        assert_eq!(touch.sequence, 0x0102_0304);
        assert!(touch.slots[0].active);
        assert_eq!((touch.slots[0].x, touch.slots[0].y), (0x06AB, 0x02CD));
        assert!(touch.touchpad_button_down);

        assert!(decode_usb_fast_frame(FRAME_TOUCH, &touch_payload[..21]).is_none());
        assert!(decode_usb_fast_frame(FRAME_CONTROL, &touch_payload).is_none());
    }

    #[test]
    fn liveness_watchdog_fires_only_after_full_timeout() {
        let last = std::time::Instant::now();

        // 未超时：心跳间隔、2 倍间隔、恰好等于阈值都不触发
        assert!(!liveness_expired(last, last + USB_HEARTBEAT_INTERVAL));
        assert!(!liveness_expired(last, last + USB_HEARTBEAT_INTERVAL * 2));
        assert!(!liveness_expired(last, last + USB_LIVENESS_TIMEOUT));

        // 超过阈值（即使只多 1ms）触发
        assert!(liveness_expired(
            last,
            last + USB_LIVENESS_TIMEOUT + Duration::from_millis(1)
        ));
    }

    #[test]
    fn liveness_watchdog_resets_on_each_frame() {
        let base = std::time::Instant::now();
        // 每次有帧后刷新 last_frame_at；模拟 1s 一帧，永不超时
        let mut last = base;
        for _ in 0..10 {
            last = last + Duration::from_secs(1);
            assert!(!liveness_expired(last, last));
        }
        // 若 1s 一帧，检查中间时刻也不会误报（1s < 2.5s 阈值）
        assert!(!liveness_expired(
            base,
            base + USB_LIVENESS_TIMEOUT - Duration::from_millis(100)
        ));
    }

    #[test]
    fn downlink_heartbeat_carries_desktop_timestamp() {
        let frame = heartbeat_frame_bytes();
        // [0xFF][0x00 0x08][8B desktop wall-clock micros] = 11 字节
        assert_eq!(frame.len(), 11, "心跳帧应携带 8B 时间戳");
        assert_eq!(frame[0], FRAME_HEARTBEAT);
        assert_eq!(frame[1], 0x00);
        assert_eq!(frame[2], 0x08);
        let header = TlvFrame::header(&frame).expect("心跳帧头应可解析");
        assert_eq!((header.0, header.1, header.2), (FRAME_HEARTBEAT, 8, 11));
        let ts = u64::from_be_bytes(frame[3..11].try_into().unwrap());
        assert!(ts > 1_700_000_000_000_000, "时间戳应为 wall-clock micros");
    }
}
