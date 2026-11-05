use std::net::SocketAddr;
use std::sync::{Arc, Mutex as StdMutex, MutexGuard as StdMutexGuard};

use anyhow::Result;
use axum::extract::ws::{Message, WebSocket, WebSocketUpgrade};
use axum::extract::ConnectInfo;
use axum::extract::State as AxumState;
use axum::http::HeaderMap;
use axum::response::IntoResponse;
use axum::routing::get;
use axum::Router;
use futures_util::{SinkExt, StreamExt};
use serde_json;
use tauri::Emitter;
use tokio::net::TcpListener;
use tokio::sync::{broadcast, mpsc, oneshot, Mutex};
use tracing::{info, warn};

use crate::codec::{
    GamepadStateBinary, MotionSampleV1, TlvFrame, TouchSampleV1, UdpFastPacketV1, FRAME_GAMEPAD,
    FRAME_HEARTBEAT, FRAME_MOTION, FRAME_RUMBLE, FRAME_TOUCH,
};
use crate::gamepad::{GamepadManager, RumbleSink};
use crate::input::InputSimulator;
use crate::perf::{
    DiagnosticsSnapshot, GamepadMetrics, GamepadMetricsSnapshot, MotionDiagnostics, SequenceGuard,
};
use crate::platform::{self, PlatformHandler};
use crate::protocol::{ClientMessage, ClientMsg, ServerMsg};

pub const SESSION_USB: &str = "usb";
pub const SESSION_BLE: &str = "ble";

/// 会话复位原因：决定 `device-disconnected` 事件的 `by_stop` 语义。
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum ResetReason {
    /// 服务 STOP（终端帧已由 `stop_server_cmd` 先行发送）。
    ServerStop,
    /// 传输/会话自身结束（EOF、对端断开、读错误、看门狗超时等）。
    SessionEnd,
}

struct OwnedGamepad {
    manager: GamepadManager,
    owner: Option<String>,
}

struct UdpFastSession {
    owner: SocketAddr,
    token: [u8; 16],
    sequence: SequenceGuard,
}

impl OwnedGamepad {
    fn new() -> Self {
        Self {
            manager: GamepadManager::new(),
            owner: None,
        }
    }
}

/// Shared server state
pub struct ServerState {
    pub input: Arc<Mutex<InputSimulator>>,
    /// Platform-specific IME handler
    pub platform: Box<dyn PlatformHandler>,
    /// Custom IME toggle key (e.g. "shift", "ctrl+space"), None = platform default
    pub ime_toggle_key: Option<String>,
    /// Active controller: (addr, sender_to_ws)
    pub active_ws: Arc<Mutex<Option<(SocketAddr, mpsc::UnboundedSender<Message>)>>>,
    /// Connected device name (from User-Agent)
    pub connected_device: Arc<Mutex<Option<String>>>,
    /// Pending controller waiting for approval
    pub pending_ws: Arc<Mutex<Option<SocketAddr>>>,
    /// Channel to send approval response from active → pending handler
    pub approval_tx: Arc<Mutex<Option<oneshot::Sender<String>>>>,
    /// Address of device currently in the connecting/auth phase (before becoming active)
    pub connecting_addr: Arc<Mutex<Option<SocketAddr>>>,
    /// PIN code for authentication (wrapped in Mutex for interior mutability)
    pub pin: Mutex<String>,
    pub event_tx: broadcast::Sender<String>,
    /// Tauri app handle for emitting events to the GUI
    pub app_handle: Option<tauri::AppHandle>,
    /// Last known IME status (for background monitor diff)
    pub last_ime_status: Arc<Mutex<String>>,
    /// Virtual gamepad manager (ViGEmBus)
    gamepad: Arc<StdMutex<OwnedGamepad>>,
    udp_fast_session: Arc<StdMutex<Option<UdpFastSession>>>,
    udp_fast_port: Arc<StdMutex<Option<u16>>>,
    diagnostics: Arc<StdMutex<MotionDiagnostics>>,
    /// Active USB controller sender (for writing TLV frames to USB device)
    pub active_usb: Arc<Mutex<Option<mpsc::UnboundedSender<Vec<u8>>>>>,
    /// Connected USB device name
    pub usb_device_name: Arc<Mutex<Option<String>>>,
    /// Active BLE controller sender (for writing TLV frames via Notify)
    pub active_ble: Arc<Mutex<Option<mpsc::UnboundedSender<Vec<u8>>>>>,
    /// Connected BLE device name
    pub ble_device_name: Arc<Mutex<Option<String>>>,
    /// USB 会话代际：每次 `handle_aoa_device` 建立新会话时递增。
    /// 旧会话泄漏任务/迟到的 confirm 与清理必须携带各自代际并通过
    /// `is_current_usb_session` 校验，防止污染新会话（问题 7）。
    pub usb_session_gen: Arc<std::sync::atomic::AtomicU64>,
    /// 手柄端到端指标（真实回报率 + 输入延迟），三传输共用。
    pub gamepad_metrics: Arc<StdMutex<GamepadMetrics>>,
}

/// Generate a random 6-digit PIN
fn generate_pin() -> String {
    use rand::Rng;
    let pin = rand::rng().random_range(100000u32..=999999);
    format!("{}", pin)
}

impl ServerState {
    pub fn new(
        input: InputSimulator,
        ime_toggle_key: Option<String>,
        app_handle: Option<tauri::AppHandle>,
    ) -> Self {
        let (event_tx, _) = broadcast::channel(100);
        Self {
            input: Arc::new(Mutex::new(input)),
            platform: platform::get_platform(),
            ime_toggle_key,
            active_ws: Arc::new(Mutex::new(None)),
            connected_device: Arc::new(Mutex::new(None)),
            pending_ws: Arc::new(Mutex::new(None)),
            approval_tx: Arc::new(Mutex::new(None)),
            connecting_addr: Arc::new(Mutex::new(None)),
            pin: Mutex::new(generate_pin()),
            event_tx,
            app_handle,
            last_ime_status: Arc::new(Mutex::new("EN".to_string())),
            gamepad: Arc::new(StdMutex::new(OwnedGamepad::new())),
            udp_fast_session: Arc::new(StdMutex::new(None)),
            udp_fast_port: Arc::new(StdMutex::new(None)),
            diagnostics: Arc::new(StdMutex::new(MotionDiagnostics::new())),
            active_usb: Arc::new(Mutex::new(None)),
            usb_device_name: Arc::new(Mutex::new(None)),
            active_ble: Arc::new(Mutex::new(None)),
            ble_device_name: Arc::new(Mutex::new(None)),
            usb_session_gen: Arc::new(std::sync::atomic::AtomicU64::new(0)),
            gamepad_metrics: Arc::new(StdMutex::new(GamepadMetrics::new())),
        }
    }

    fn gamepad_lock(&self) -> StdMutexGuard<'_, OwnedGamepad> {
        self.gamepad
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
    }

    async fn rumble_sink_for(&self, addr: &str) -> Option<RumbleSink> {
        if addr == SESSION_USB {
            let tx = self.active_usb.lock().await.clone()?;
            return Some(Arc::new(move |payload| {
                tx.send(
                    TlvFrame {
                        frame_type: FRAME_RUMBLE,
                        payload: payload.encode(),
                    }
                    .encode(),
                )
                .is_ok()
            }));
        }

        if addr == SESSION_BLE {
            let tx = self.active_ble.lock().await.clone()?;
            return Some(Arc::new(move |payload| {
                tx.send(
                    TlvFrame {
                        frame_type: FRAME_RUMBLE,
                        payload: payload.encode(),
                    }
                    .encode(),
                )
                .is_ok()
            }));
        }

        let expected_addr = addr.parse::<SocketAddr>().ok()?;
        let active = self.active_ws.lock().await;
        let (active_addr, tx) = active.as_ref()?;
        if *active_addr != expected_addr {
            return None;
        }
        let tx = tx.clone();
        Some(Arc::new(move |payload| {
            let frame = TlvFrame {
                frame_type: FRAME_RUMBLE,
                payload: payload.encode(),
            }
            .encode();
            tx.send(Message::Binary(frame.into())).is_ok()
        }))
    }

    pub fn destroy_gamepad(&self) {
        let mut gamepad = self.gamepad_lock();
        gamepad.manager.destroy();
        gamepad.owner = None;
        drop(gamepad);
        self.reset_diagnostics();
    }

    pub fn destroy_gamepad_for(&self, addr: &str) -> bool {
        let mut gamepad = self.gamepad_lock();
        if gamepad.owner.as_deref() != Some(addr) {
            return false;
        }
        gamepad.manager.destroy();
        gamepad.owner = None;
        drop(gamepad);
        self.reset_diagnostics();
        true
    }

    pub fn release_gamepad_for_owner_switch(&self, next_owner: &str) -> bool {
        let mut gamepad = self.gamepad_lock();
        if gamepad.owner.is_none() || gamepad.owner.as_deref() == Some(next_owner) {
            return false;
        }
        gamepad.manager.destroy();
        gamepad.owner = None;
        drop(gamepad);
        self.reset_diagnostics();
        true
    }

    /// 统一、幂等的会话复位入口（三种传输共用）。
    ///
    /// 职责：
    /// 1. 关闭并释放 WebSocket 控制器槽位；
    /// 2. 释放 USB / BLE 发送槽位；
    /// 3. 清空三种设备名与 `connected_device`（桌面 UI 据此回到 `START/就绪`）；
    /// 4. 销毁虚拟手柄并清空 owner；
    /// 5. 发出 `device-disconnected` GUI 事件与日志。
    ///
    /// 重复调用安全：所有清空操作对 `None` 幂等。旧会话迟到的清理由调用方
    /// 通过 session generation 保证不会误清新会话（见 `usb.rs`）。
    ///
    /// `recovering`：BLE 服务在客户端断开后仍保持广播（等待重新连接），
    /// 此时 GUI 事件携带 `recovering: true`，UI 保持服务运行并回到等待状态。
    pub async fn reset_session(
        &self,
        reason: ResetReason,
        device_name: Option<&str>,
        recovering: bool,
    ) -> bool {
        let mut cleared = false;

        // 1. 关闭并释放 WS 控制器槽位
        if let Some((_, tx)) = self.active_ws.lock().await.take() {
            let _ = tx.send(Message::Close(Some(axum::extract::ws::CloseFrame {
                code: 1000,
                reason: "session reset".into(),
            })));
            cleared = true;
        }

        // 2. 释放 USB / BLE 槽位
        if self.active_usb.lock().await.take().is_some() {
            cleared = true;
        }
        if self.active_ble.lock().await.take().is_some() {
            cleared = true;
        }

        // 3. 清空设备名与连接状态
        if self.usb_device_name.lock().await.take().is_some() {
            cleared = true;
        }
        if self.ble_device_name.lock().await.take().is_some() {
            cleared = true;
        }
        if self.connected_device.lock().await.take().is_some() {
            cleared = true;
        }

        // 4. 销毁虚拟手柄（幂等）
        self.destroy_gamepad();

        // 5. GUI 事件与日志
        let by_stop = matches!(reason, ResetReason::ServerStop);
        self.emit_gui_event(
            "device-disconnected",
            serde_json::json!({
                "device_name": device_name.unwrap_or(""),
                "by_stop": by_stop,
                "recovering": recovering,
            }),
        );
        self.send_event(match reason {
            ResetReason::ServerStop => "连接已复位（服务停止）".to_string(),
            ResetReason::SessionEnd => "连接已复位（会话结束）".to_string(),
        });

        cleared
    }

    pub fn handle_usb_gamepad_binary(&self, gp: &GamepadStateBinary, addr: &str) {
        let mut gamepad = self.gamepad_lock();
        if gamepad.owner.as_deref() != Some(addr) {
            return;
        }
        self.gamepad_metrics
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .record_frame(gp, "usb");
        match gamepad.manager.update_binary(gp) {
            Err(e) => {
                warn!("USB gamepad fast-path update error from {}: {}", addr, e);
            }
            Ok(()) => {}
        }
    }

    pub fn handle_motion_binary(&self, motion: &MotionSampleV1, addr: &str) {
        let mut gamepad = self.gamepad_lock();
        if gamepad.owner.as_deref() != Some(addr) {
            return;
        }
        let accepted = match gamepad.manager.update_motion(motion) {
            Ok(value) => value,
            Err(error) => {
                if rand::random::<u8>() < 5 {
                    warn!("Motion update error from {}: {}", addr, error);
                }
                false
            }
        };
        drop(gamepad);
        if accepted {
            let (transport, fallback) = match addr {
                SESSION_USB => ("usb", false),
                SESSION_BLE => ("ble", false),
                _ => ("websocket-fallback", true),
            };
            self.diagnostics
                .lock()
                .unwrap_or_else(|error| error.into_inner())
                .record_motion(motion, transport, fallback);
        }
    }

    pub fn handle_touch_binary(&self, touch: &TouchSampleV1, addr: &str) {
        let mut gamepad = self.gamepad_lock();
        if gamepad.owner.as_deref() != Some(addr) {
            return;
        }
        if let Err(error) = gamepad.manager.update_touch(touch) {
            if rand::random::<u8>() < 5 {
                warn!("Touch update error from {}: {}", addr, error);
            }
        }
    }

    fn handle_fast_snapshots(
        &self,
        gamepad_state: Option<GamepadStateBinary>,
        motion: Option<MotionSampleV1>,
        touch: Option<TouchSampleV1>,
        owner: &str,
    ) {
        let mut gamepad = self.gamepad_lock();
        if gamepad.owner.as_deref() != Some(owner) {
            return;
        }
        let mut accepted_motion = None;
        if let Some(state) = gamepad_state {
            if let Err(error) = gamepad.manager.update_binary(&state) {
                warn!("UDP gamepad update error from {}: {}", owner, error);
            }
        }
        if let Some(sample) = motion {
            match gamepad.manager.update_motion(&sample) {
                Ok(true) => accepted_motion = Some(sample),
                Ok(false) => {}
                Err(error) => warn!("UDP motion update error from {}: {}", owner, error),
            }
        }
        if let Some(sample) = touch {
            if let Err(error) = gamepad.manager.update_touch(&sample) {
                warn!("UDP touch update error from {}: {}", owner, error);
            }
        }
        drop(gamepad);
        if let Some(sample) = accepted_motion {
            self.diagnostics
                .lock()
                .unwrap_or_else(|error| error.into_inner())
                .record_motion(&sample, "wifi-udp", false);
        }
    }

    pub fn reset_diagnostics(&self) {
        self.diagnostics
            .lock()
            .unwrap_or_else(|error| error.into_inner())
            .reset();
    }

    pub fn start_diagnostics_session(&self) {
        self.diagnostics
            .lock()
            .unwrap_or_else(|error| error.into_inner())
            .reset_measurements();
    }

    fn set_ble_diagnostics(&self, mtu: Option<u16>, phy: Option<String>) {
        self.diagnostics
            .lock()
            .unwrap_or_else(|error| error.into_inner())
            .set_ble_link(mtu, phy);
    }

    pub fn diagnostics_snapshot(&self) -> DiagnosticsSnapshot {
        let submit_count = self.gamepad_lock().manager.submit_count();
        self.diagnostics
            .lock()
            .unwrap_or_else(|error| error.into_inner())
            .snapshot(submit_count)
    }

    pub fn gamepad_metrics_snapshot(&self) -> GamepadMetricsSnapshot {
        self.gamepad_metrics
            .lock()
            .unwrap_or_else(|error| error.into_inner())
            .snapshot()
    }

    pub fn reset_gamepad_metrics(&self) {
        self.gamepad_metrics
            .lock()
            .unwrap_or_else(|error| error.into_inner())
            .reset();
    }

    /// 当前虚拟手柄类型（诊断面板显示），无会话时为 "none"。
    pub fn gamepad_kind_name(&self) -> &'static str {
        self.gamepad_lock().manager.kind_name()
    }

    fn activate_udp_fast_session(&self, owner: SocketAddr) {
        *self
            .udp_fast_session
            .lock()
            .unwrap_or_else(|e| e.into_inner()) = Some(UdpFastSession {
            owner,
            token: rand::random(),
            sequence: SequenceGuard::default(),
        });
    }

    fn clear_udp_fast_session(&self, owner: SocketAddr) {
        let mut session = self
            .udp_fast_session
            .lock()
            .unwrap_or_else(|e| e.into_inner());
        if session
            .as_ref()
            .is_some_and(|session| session.owner == owner)
        {
            *session = None;
        }
    }

    fn udp_fast_config(&self, owner: &str) -> Option<(u16, String)> {
        let owner = owner.parse::<SocketAddr>().ok()?;
        let port = (*self.udp_fast_port.lock().unwrap_or_else(|e| e.into_inner()))?;
        let session = self
            .udp_fast_session
            .lock()
            .unwrap_or_else(|e| e.into_inner());
        let session = session.as_ref().filter(|session| session.owner == owner)?;
        Some((port, hex_token(&session.token)))
    }

    pub fn send_event(&self, msg: String) {
        let _ = self.event_tx.send(msg);
    }

    /// Send a text message to the active controller (WS, USB, or BLE)
    async fn send_to_active(&self, msg: &str) -> bool {
        // Check WebSocket first
        let active = self.active_ws.lock().await;
        if let Some((_, ref tx)) = *active {
            return tx.send(Message::Text(msg.into())).is_ok();
        }
        drop(active);

        // Check USB
        let active_usb = self.active_usb.lock().await;
        if let Some(ref tx) = *active_usb {
            let frame = crate::codec::TlvFrame {
                frame_type: crate::codec::FRAME_CONTROL,
                payload: msg.as_bytes().to_vec(),
            };
            return tx.send(frame.encode()).is_ok();
        }
        drop(active_usb);

        // Check BLE
        let active_ble = self.active_ble.lock().await;
        if let Some(ref tx) = *active_ble {
            let frame = crate::codec::TlvFrame {
                frame_type: crate::codec::FRAME_CONTROL,
                payload: msg.as_bytes().to_vec(),
            };
            return tx.send(frame.encode()).is_ok();
        }
        false
    }

    /// Read current IME status and push it to the active controller.
    pub async fn push_ime_status(&self) {
        let status = self.platform.get_ime_status();
        // Update cached status so the monitor doesn't re-push the same value
        *self.last_ime_status.lock().await = status.clone();
        let msg = serde_json::to_string(&ServerMsg::ImeInit { status }).unwrap();
        self.send_to_active(&msg).await;
    }

    /// Background task: poll IME status every 200ms, push to controller on change.
    /// This catches IME changes from ANY source: window focus, physical keyboard, etc.
    pub async fn run_ime_monitor(self: Arc<Self>) {
        loop {
            tokio::time::sleep(tokio::time::Duration::from_millis(200)).await;
            // Only poll when there's an active controller
            let has_active = self.active_ws.lock().await.is_some()
                || self.active_usb.lock().await.is_some()
                || self.active_ble.lock().await.is_some();
            if !has_active {
                continue;
            }

            let current = self.platform.get_ime_status();
            let mut last = self.last_ime_status.lock().await;
            if current != *last {
                info!("IME state changed: {} → {}", *last, current);
                *last = current.clone();
                let msg = serde_json::to_string(&ServerMsg::ImeInit { status: current }).unwrap();
                drop(last); // release lock before async send
                self.send_to_active(&msg).await;
            }
        }
    }

    /// Emit a Tauri event to the GUI frontend
    pub fn emit_gui_event(&self, event: &str, payload: serde_json::Value) {
        if let Some(ref handle) = self.app_handle {
            let _ = handle.emit(event, payload);
        }
    }
}

/// Detect if running in a proot/chroot environment
pub fn is_proot() -> bool {
    // Check common proot indicators
    std::env::var("TMOE_PROOT").is_ok()
        || std::env::var("PROOT").is_ok()
        || std::path::Path::new("/run/.containerenv").exists()
        || std::path::Path::new("/.proot").exists()
}

/// Virtual / VPN interface prefixes — the phone cannot reach addresses on
/// these interfaces. Includes both Linux and Windows VPN adapter names.
const VIRTUAL_PREFIXES: &[&str] = &[
    "lo", "tun", "tap", "wg", "docker", "veth", "br-", "virbr", "vgate", "rmnet", "dummy", "bond",
    "team", "vboxnet", "vmnet", "ztr", "ham", "ppp", "sstp", "vpn",
];

/// Check if an IPv4 address string is in RFC 1918 private ranges:
/// 10.0.0.0/8, 172.16.0.0/12, 192.168.0.0/16.
/// Only these ranges are guaranteed to be directly reachable on a LAN.
/// Proxy Fake-IP ranges (e.g. 198.18.0.0/15 from Clash) are NOT private.
fn is_rfc1918_private(ip: &str) -> bool {
    if ip.starts_with("10.") {
        return true;
    }
    if ip.starts_with("192.168.") {
        return true;
    }
    if ip.starts_with("172.") {
        // 172.16.0.0 – 172.31.255.255
        if let Some(second) = ip.split('.').nth(1) {
            if let Ok(n) = second.parse::<u8>() {
                return (16..=31).contains(&n);
            }
        }
    }
    false
}

/// Get LAN IP address (prefer WiFi/Ethernet over virtual adapters).
///
/// Detection order:
/// 1. UDP connect trick — queries the kernel routing table to find the IP that
///    would be used for outbound traffic. This naturally handles proxy adapters,
///    TUN-mode proxies, and VPN configurations correctly.
///    If the result is on a virtual/VPN interface, skip to method 2.
/// 2. Interface enumeration via `local_ip_address` (2-second timeout to guard
///    against `getifaddrs()` stalling on ARM64 / Android / containers).
///    Collects ALL candidates and ranks them: preferred interfaces (wlan/eth)
///    with private IP > any non-virtual with private IP > preferred > any > first.
/// 3. `ip -o -4 addr show` fallback — same ranking as method 2, for environments
///    where getifaddrs() hangs but `ip` works (e.g., Android/busybox).
/// 4. UDP connect (unfiltered) — accept any non-loopback result as last resort.
/// 5. "127.0.0.1" as absolute last resort.
pub fn get_local_ip() -> String {
    // 1) Use UDP connect as a "hint" — it's fast and reflects kernel routing,
    //    but we MUST verify the result against real interfaces to avoid proxy/
    //    VPN adapter IPs (e.g. 198.18.0.x from Clash Fake-IP).
    let udp_ip = udp_local_ip_fast();

    // 2) Interface scan with timeout — finds real LAN addresses.
    //    If the UDP IP matches a real (non-virtual) interface, trust it.
    //    Otherwise, rank candidates by interface type and RFC 1918 private IP.
    let (tx, rx) = std::sync::mpsc::channel();
    let _ = std::thread::Builder::new()
        .name("local-ip-scan".into())
        .spawn(move || {
            let result = (|| -> Option<(String, bool)> {
                let addrs = local_ip_address::list_afinet_netifas().ok()?;
                let udp_ref = udp_ip.as_deref();
                let mut preferred_private = None; // wlan/eth + RFC 1918
                let mut any_private = None; // non-virtual + RFC 1918
                let mut preferred_any = None; // wlan/eth + any IP
                let mut any_non_virtual = None; // non-virtual + any IP
                for (name, ip) in &addrs {
                    if let std::net::IpAddr::V4(v4) = ip {
                        let s = v4.to_string();
                        if s.starts_with("127.") || s.starts_with("169.254.") {
                            continue;
                        }
                        let lower = name.to_lowercase();
                        let is_preferred = lower.starts_with("wlan")
                            || lower.starts_with("eth")
                            || lower.starts_with("wi-fi");
                        let is_virtual = VIRTUAL_PREFIXES.iter().any(|p| lower.starts_with(p));
                        let is_private = is_rfc1918_private(&s);

                        // If UDP IP matches a real (non-virtual) interface AND
                        // it's RFC 1918 private, it's verified — the kernel uses
                        // this interface for routing and the phone can reach it.
                        if Some(s.as_str()) == udp_ref && !is_virtual && is_private {
                            return Some((s, true));
                        }

                        if is_preferred && is_private && preferred_private.is_none() {
                            preferred_private = Some(s.clone());
                        }
                        if !is_virtual && is_private && any_private.is_none() {
                            any_private = Some(s.clone());
                        }
                        if is_preferred && preferred_any.is_none() {
                            preferred_any = Some(s.clone());
                        }
                        if !is_virtual && any_non_virtual.is_none() {
                            any_non_virtual = Some(s.clone());
                        }
                    }
                }
                // Only return a candidate if it has a private IP (safe for LAN).
                // Non-private IPs (e.g. 198.18.0.x from proxy Fake-IP) are NOT
                // reachable from the phone.
                preferred_private.or(any_private).map(|ip| (ip, false))
            })();
            let _ = tx.send(result);
        });

    if let Ok(Some((ip, verified))) = rx.recv_timeout(std::time::Duration::from_secs(2)) {
        if verified {
            tracing::info!("get_local_ip via UDP + interface verify: {}", ip);
            return ip;
        }
        tracing::info!("get_local_ip via interface scan: {}", ip);
        return ip;
    }
    tracing::warn!("get_local_ip: interface scan timed out (2s), trying ip-addr fallback");

    // 3) `ip -o -4 addr show` — enumerate all interfaces and filter out
    //    virtual / VPN ones. On Android devices (common ARM64 targets),
    //    getifaddrs() often hangs but `ip` works fine via busybox.
    if let Some(ip) = ip_addr_local_ip() {
        tracing::info!("get_local_ip via ip-addr: {}", ip);
        return ip;
    }

    // 4) Absolute last resort
    "127.0.0.1".to_string()
}

/// Run `ip -o -4 addr show` and pick the best LAN address, filtering out
/// virtual / VPN / cellular interfaces that the phone cannot reach.
/// Only returns RFC 1918 private IPs — proxy Fake-IP ranges (198.18.0.0/15)
/// are excluded because they're not directly reachable from the phone.
fn ip_addr_local_ip() -> Option<String> {
    let output = std::process::Command::new("ip")
        .args(["-o", "-4", "addr", "show"])
        .output()
        .ok()?;
    if !output.status.success() {
        return None;
    }
    let stdout = String::from_utf8_lossy(&output.stdout);

    // Collect non-loopback IPv4 addresses with their interface name.
    let mut candidates: Vec<(&str, String)> = Vec::new();
    for line in stdout.lines() {
        let cols: Vec<&str> = line.split_whitespace().collect();
        // Format: "2  wlan2    inet 10.14.164.149/24 ..."
        let iface = cols.get(1)?;
        let ip = cols.get(3)?.split('/').next()?;
        if ip.starts_with("127.") {
            continue;
        }
        candidates.push((iface, ip.to_string()));
    }

    // Priority ranking — only RFC 1918 private IPs are considered safe.
    let mut preferred_private = None; // wlan/eth + private
    let mut any_private = None; // non-virtual + private
    for (iface, ip) in &candidates {
        let is_preferred = iface.starts_with("wlan")
            || iface.starts_with("eth")
            || iface.starts_with("enp")
            || iface.starts_with("enx")
            || iface.starts_with("wlp");
        let is_virtual = VIRTUAL_PREFIXES.iter().any(|p| iface.starts_with(p));
        let is_private = is_rfc1918_private(ip);

        if is_preferred && is_private && preferred_private.is_none() {
            preferred_private = Some(ip.clone());
        }
        if !is_virtual && is_private && any_private.is_none() {
            any_private = Some(ip.clone());
        }
    }

    preferred_private.or(any_private)
}

/// Fast local IP detection via UDP socket connect (no traffic sent).
/// Queries the kernel routing table — reflects the actual network configuration
/// including proxy adapters and VPN tunnels.
fn udp_local_ip_fast() -> Option<String> {
    use std::net::UdpSocket;
    let sock = UdpSocket::bind("0.0.0.0:0").ok()?;
    sock.connect("8.8.8.8:80").ok()?;
    sock.local_addr().ok().map(|a| a.ip().to_string())
}

/// Generate QR code as SVG
pub fn generate_qr_svg(url: &str) -> String {
    use qrcode::render::svg;
    use qrcode::QrCode;

    let code = QrCode::new(url.as_bytes()).unwrap();
    code.render::<svg::Color>().min_dimensions(200, 200).build()
}

fn hex_token(token: &[u8; 16]) -> String {
    const HEX: &[u8; 16] = b"0123456789abcdef";
    let mut encoded = String::with_capacity(32);
    for byte in token {
        encoded.push(HEX[(byte >> 4) as usize] as char);
        encoded.push(HEX[(byte & 0x0f) as usize] as char);
    }
    encoded
}

fn decode_udp_fast_frames(
    frames: &[u8],
) -> Option<(
    Option<GamepadStateBinary>,
    Option<MotionSampleV1>,
    Option<TouchSampleV1>,
)> {
    let mut offset = 0;
    let mut gamepad = None;
    let mut motion = None;
    let mut touch = None;
    while offset < frames.len() {
        let (frame_type, length, consumed) = TlvFrame::header(&frames[offset..])?;
        let payload = &frames[offset + 3..offset + 3 + length];
        match frame_type {
            FRAME_GAMEPAD => gamepad = Some(GamepadStateBinary::decode(payload)?),
            FRAME_MOTION => motion = Some(MotionSampleV1::decode(payload)?),
            FRAME_TOUCH => touch = Some(TouchSampleV1::decode(payload)?),
            _ => return None,
        }
        offset += consumed;
    }
    (gamepad.is_some() || motion.is_some() || touch.is_some()).then_some((gamepad, motion, touch))
}

async fn run_udp_fast_path(
    socket: tokio::net::UdpSocket,
    state: Arc<ServerState>,
    mut stop_rx: broadcast::Receiver<()>,
) {
    let mut buffer = [0u8; 1500];
    loop {
        tokio::select! {
            _ = stop_rx.recv() => break,
            received = socket.recv_from(&mut buffer) => {
                let Ok((length, source)) = received else {
                    continue;
                };
                let Some(packet) = UdpFastPacketV1::decode(&buffer[..length]) else {
                    continue;
                };
                let Some((gamepad, motion, touch)) = decode_udp_fast_frames(packet.frames) else {
                    continue;
                };
                let actual_flags = (if gamepad.is_some() { 0x01 } else { 0 })
                    | (if motion.is_some() { 0x02 } else { 0 })
                    | (if touch.is_some() { 0x04 } else { 0 });
                if packet.flags != actual_flags {
                    continue;
                }

                let owner = {
                    let mut session = state
                        .udp_fast_session
                        .lock()
                        .unwrap_or_else(|e| e.into_inner());
                    let Some(session) = session.as_mut() else {
                        continue;
                    };
                    if session.owner.ip() != source.ip()
                        || session.token != packet.token
                        || !session.sequence.accept(packet.sequence)
                    {
                        continue;
                    }
                    session.owner.to_string()
                };
                state.handle_fast_snapshots(gamepad, motion, touch, &owner);
            }
        }
    }
}

/// Start the WebSocket server.
pub async fn start_server(
    port: u16,
    state: Arc<ServerState>,
    mut stop_rx: broadcast::Receiver<()>,
) -> Result<()> {
    let app = Router::new()
        .route("/ws", get(ws_handler))
        .with_state(state.clone());

    let addr = SocketAddr::from(([0, 0, 0, 0], port));
    let listener = TcpListener::bind(addr).await?;
    info!("Server listening on {}", addr);

    let udp_stop_rx = stop_rx.resubscribe();
    let udp_task = match tokio::net::UdpSocket::bind(addr).await {
        Ok(socket) => {
            *state
                .udp_fast_port
                .lock()
                .unwrap_or_else(|e| e.into_inner()) = Some(port);
            info!("UDP fast path listening on {}", addr);
            Some(tokio::spawn(run_udp_fast_path(
                socket,
                state.clone(),
                udp_stop_rx,
            )))
        }
        Err(error) => {
            warn!("UDP fast path unavailable, using WebSocket fallback: {error}");
            None
        }
    };

    // Start background IME state monitor (polls every 200ms, pushes on change)
    tokio::spawn(state.clone().run_ime_monitor());

    let serve_result = axum::serve(
        listener,
        app.into_make_service_with_connect_info::<SocketAddr>(),
    )
    .with_graceful_shutdown(async move {
        let _ = stop_rx.recv().await;
        info!("Server shutting down");
    })
    .await;

    if let Some(task) = udp_task {
        if serve_result.is_ok() {
            let _ = task.await;
        } else {
            task.abort();
        }
    }
    serve_result?;

    Ok(())
}

/// WebSocket upgrade handler
async fn ws_handler(
    ws: WebSocketUpgrade,
    ConnectInfo(addr): ConnectInfo<SocketAddr>,
    headers: HeaderMap,
    AxumState(state): AxumState<Arc<ServerState>>,
) -> impl IntoResponse {
    let device_name = parse_device_name(&headers);
    ws.on_upgrade(move |socket| handle_ws(socket, state, addr, device_name))
}

/// Extract a friendly device name from User-Agent
fn parse_device_name(headers: &HeaderMap) -> String {
    let ua = headers
        .get("user-agent")
        .and_then(|v| v.to_str().ok())
        .unwrap_or("Unknown Device");

    if ua.contains("iPhone") {
        "iPhone".to_string()
    } else if ua.contains("iPad") {
        "iPad".to_string()
    } else if ua.contains("Android") {
        "Android".to_string()
    } else if ua.contains("Windows") {
        "Windows".to_string()
    } else if ua.contains("Macintosh") || ua.contains("Mac OS") {
        "Mac".to_string()
    } else if ua.contains("Linux") {
        "Linux".to_string()
    } else {
        "设备".to_string()
    }
}

/// Handle a single WebSocket connection
async fn handle_ws(
    socket: WebSocket,
    state: Arc<ServerState>,
    addr: SocketAddr,
    device_name: String,
) {
    let addr_str = format!("{}", addr);
    info!("Client connected: {} ({})", addr_str, device_name);

    // Track this device as "connecting" (before auth)
    *state.connecting_addr.lock().await = Some(addr);

    // Split socket into sink (for sending) and stream (for receiving)
    let (mut ws_sink, mut ws_stream) = socket.split();

    // Create an unbounded channel for sending messages to this WebSocket
    let (tx, mut rx) = mpsc::unbounded_channel::<Message>();

    // Task: forward channel messages → WebSocket
    let forward_task = tokio::spawn(async move {
        while let Some(msg) = rx.recv().await {
            if ws_sink.send(msg).await.is_err() {
                break;
            }
        }
    });

    // Step 1: Require PIN authentication
    let auth_msg = serde_json::to_string(&ServerMsg::AuthRequired).unwrap();
    let _ = tx.send(Message::Text(auth_msg.into()));

    // Notify GUI: a device is connecting (QR → PIN transition)
    state.emit_gui_event(
        "device-connecting",
        serde_json::json!({
            "device_name": device_name,
        }),
    );

    let authenticated = loop {
        match ws_stream.next().await {
            Some(Ok(Message::Text(text))) => {
                let text_str: &str = text.as_ref();
                if let Ok(ClientMsg::Auth { pin }) = serde_json::from_str(text_str) {
                    let current_pin = state.pin.lock().await.clone();
                    if pin == current_pin {
                        info!("{} authenticated", addr_str);
                        *state.pin.lock().await = generate_pin();
                        break true;
                    } else {
                        warn!("{} auth failed (wrong PIN)", addr_str);
                        let fail = serde_json::to_string(&ServerMsg::AuthFail).unwrap();
                        let _ = tx.send(Message::Text(fail.into()));
                    }
                }
            }
            Some(Ok(Message::Ping(payload))) => {
                // dart:io sends a Ping every two seconds while the phone is
                // waiting for the PIN.  Keep the authentication socket alive
                // instead of treating this protocol frame as a disconnect.
                let _ = tx.send(Message::Pong(payload));
            }
            Some(Ok(Message::Pong(_))) => {}
            // Connection closed, error, or non-text message → device left
            _ => break false,
        }
    };

    if !authenticated {
        // Clear connecting_addr since this device is leaving
        {
            let mut connecting = state.connecting_addr.lock().await;
            if *connecting == Some(addr) {
                *connecting = None;
                // Notify GUI: connecting device left without auth
                state.emit_gui_event("device-connecting-cancelled", serde_json::json!({}));
            }
        }
        let _ = tx.send(Message::Close(Some(axum::extract::ws::CloseFrame {
            code: 4003,
            reason: "auth failed".into(),
        })));
        forward_task.abort();
        return;
    }

    // Check if there's already an active controller
    let has_active = state.active_ws.lock().await.is_some();

    if !has_active {
        // No active controller → take control immediately
        *state.active_ws.lock().await = Some((addr, tx.clone()));
        spawn_ws_downlink_heartbeat(tx.clone());
        state.activate_udp_fast_session(addr);
        *state.connected_device.lock().await = Some(device_name.clone());
        *state.connecting_addr.lock().await = None; // no longer "connecting"
        let proot = if is_proot() { Some(true) } else { None };
        let msg = serde_json::to_string(&ServerMsg::CtrlOk { proot }).unwrap();
        let _ = tx.send(Message::Text(msg.into()));
        state.send_event(format!("✅ {} ({}) 已连接", device_name, addr_str));
        info!("{} is now controller", addr_str);
        // Push initial IME status to the new controller
        state.push_ime_status().await;
        // Notify GUI: device authenticated (PIN → STOP transition)
        state.emit_gui_event(
            "device-authenticated",
            serde_json::json!({
                "device_name": device_name,
            }),
        );
    } else {
        // Active controller exists → need approval
        let has_pending = state.pending_ws.lock().await.is_some();
        if has_pending {
            let msg = serde_json::to_string(&ServerMsg::Wait {
                reason: Some("busy".into()),
            })
            .unwrap();
            let _ = tx.send(Message::Text(msg.into()));
            let _ = tx.send(Message::Close(Some(axum::extract::ws::CloseFrame {
                code: 4002,
                reason: "busy".into(),
            })));
            forward_task.abort();
            return;
        }

        *state.pending_ws.lock().await = Some(addr);

        let (approval_tx, approval_rx) = oneshot::channel::<String>();
        *state.approval_tx.lock().await = Some(approval_tx);

        // Send approval request DIRECTLY to the active controller's WebSocket
        let req_msg = serde_json::to_string(&ServerMsg::ApprovalReq {
            ip: addr_str.clone(),
        })
        .unwrap();
        state.send_to_active(&req_msg).await;

        // Notify new client they're waiting
        let msg = serde_json::to_string(&ServerMsg::Wait { reason: None }).unwrap();
        let _ = tx.send(Message::Text(msg.into()));
        state.send_event(format!("⏳ {} 等待审批", addr_str));

        // Wait for approval with timeout
        let result = tokio::time::timeout(tokio::time::Duration::from_secs(30), approval_rx).await;

        match result {
            Ok(Ok(response)) if response == "accept" => {
                // Kick old controller
                let kick = serde_json::json!({"a": "wait", "reason": "kicked"}).to_string();
                state.send_to_active(&kick).await;
                // Close old controller's WebSocket
                if let Some((_, old_tx)) = state.active_ws.lock().await.take() {
                    let _ = old_tx.send(Message::Close(Some(axum::extract::ws::CloseFrame {
                        code: 4001,
                        reason: "new controller".into(),
                    })));
                }
                state.release_gamepad_for_owner_switch(&addr_str);

                // Promote pending to active
                *state.active_ws.lock().await = Some((addr, tx.clone()));
                spawn_ws_downlink_heartbeat(tx.clone());
                state.activate_udp_fast_session(addr);
                *state.connected_device.lock().await = Some(device_name.clone());
                *state.pending_ws.lock().await = None;
                *state.approval_tx.lock().await = None;
                *state.connecting_addr.lock().await = None;

                let proot = if is_proot() { Some(true) } else { None };
                let msg = serde_json::to_string(&ServerMsg::CtrlOk { proot }).unwrap();
                let _ = tx.send(Message::Text(msg.into()));
                state.send_event(format!("✅ {} ({}) 已接管控制", device_name, addr_str));
                info!("{} approved, now controller", addr_str);
                // Push initial IME status to the new controller
                state.push_ime_status().await;
                // Notify GUI: device authenticated (PIN → STOP transition)
                state.emit_gui_event(
                    "device-authenticated",
                    serde_json::json!({
                        "device_name": device_name,
                    }),
                );
            }
            _ => {
                let reason = match result {
                    Ok(Ok(r)) if r == "reject" => "rejected".to_string(),
                    Ok(Ok(r)) => r,
                    _ => "timeout".to_string(),
                };
                // Send rejection message while socket is still open
                let msg = serde_json::to_string(&ServerMsg::Wait {
                    reason: Some(reason.clone()),
                })
                .unwrap();
                let _ = tx.send(Message::Text(msg.into()));
                // Give the client time to process the message before closing.
                tokio::time::sleep(tokio::time::Duration::from_millis(500)).await;
                let _ = tx.send(Message::Close(Some(axum::extract::ws::CloseFrame {
                    code: 4002,
                    reason: reason.clone().into(),
                })));

                *state.pending_ws.lock().await = None;
                *state.approval_tx.lock().await = None;
                state.send_event(format!(
                    "🚫 {} {}",
                    addr_str,
                    if reason == "timeout" {
                        "等待超时"
                    } else {
                        "被拒绝"
                    }
                ));
                forward_task.abort();
                return;
            }
        }
    }

    // Message loop for the active controller
    while let Some(Ok(msg)) = ws_stream.next().await {
        match msg {
            Message::Text(text) => {
                let text_str: &str = text.as_ref();
                match serde_json::from_str::<ClientMsg>(text_str) {
                    Ok(client_msg) => {
                        handle_client_msg(client_msg, &state, &addr_str).await;
                    }
                    Err(e) => {
                        warn!("Invalid message from {}: {}", addr_str, e);
                    }
                }
            }
            Message::Binary(data) => {
                // 上行心跳携带时钟同步字段（手机→桌面），三传输通用解析。
                // payload: [8B p_send][8B d_echo][8B p_hold_us]
                if data.len() >= 27 && data[0] == FRAME_HEARTBEAT {
                    let p_send = u64::from_be_bytes(data[3..11].try_into().unwrap_or([0u8; 8]));
                    let d_echo = u64::from_be_bytes(data[11..19].try_into().unwrap_or([0u8; 8]));
                    let p_hold = u64::from_be_bytes(data[19..27].try_into().unwrap_or([0u8; 8]));
                    state
                        .gamepad_metrics
                        .lock()
                        .unwrap_or_else(|poisoned| poisoned.into_inner())
                        .record_heartbeat(p_send, d_echo, p_hold);
                }
                if let Some(client_msg) = ClientMessage::from_binary(&data) {
                    handle_binary_msg(client_msg, &state, &addr_str).await;
                } else {
                    warn!("Invalid binary frame from {}", addr_str);
                }
            }
            Message::Ping(payload) => {
                let _ = tx.send(Message::Pong(payload));
            }
            Message::Pong(_) => {}
            Message::Close(_) => break,
        }
    }

    // Cleanup on disconnect（统一复位入口；WS 特有状态仍就地处理）
    let was_active = {
        let active = state.active_ws.lock().await;
        active.as_ref().map(|(a, _)| *a) == Some(addr)
    };
    if was_active {
        state.clear_udp_fast_session(addr);
        state
            .reset_session(ResetReason::SessionEnd, Some(&device_name), false)
            .await;
    }

    // Check if this was a connecting device (scanned QR but didn't authenticate)
    let was_connecting = {
        let mut connecting = state.connecting_addr.lock().await;
        let was = *connecting == Some(addr);
        if was {
            *connecting = None;
        }
        was
    };

    let mut pending = state.pending_ws.lock().await;
    if *pending == Some(addr) {
        *pending = None;
        let mut tx_lock = state.approval_tx.lock().await;
        if let Some(approval_sender) = tx_lock.take() {
            let _ = approval_sender.send("timeout".to_string());
        }
    }

    state.send_event(format!("❌ {} 已断开", addr_str));
    info!("Client disconnected: {}", addr_str);

    if was_active {
        // 统一复位入口已清槽位、销毁手柄并发 device-disconnected
    } else if was_connecting {
        // Device scanned QR but left without entering PIN → QR → START
        state.emit_gui_event("device-connecting-cancelled", serde_json::json!({}));
    }

    forward_task.abort();
}

/// Handle a parsed client message
async fn handle_client_msg(msg: ClientMsg, state: &Arc<ServerState>, addr: &str) {
    // 源采样速率上报：只更新指标，不占用输入锁（高频控制帧路径）。
    if let ClientMsg::SrcRate { hz } = &msg {
        state
            .gamepad_metrics
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .record_source_rate(*hz);
        return;
    }

    let input = state.input.lock().await;

    let result = match msg {
        ClientMsg::Move { x, y } => input.mouse_move(x, y).await,
        ClientMsg::Click { b } => input.mouse_click(b).await,
        ClientMsg::DoubleClick => input.mouse_double_click().await,
        ClientMsg::MouseDown { b } => input.mouse_down(b).await,
        ClientMsg::MouseUp { b } => input.mouse_up(b).await,
        ClientMsg::Scroll { x, y } => input.mouse_scroll(x, y).await,
        ClientMsg::PinchZoom { m } => input.mouse_zoom(m).await,
        ClientMsg::TypeText { t } => {
            info!("typing {} chars from {}: {:?}", t.len(), addr, t);
            input.type_text(&t).await
        }
        ClientMsg::Key { k } => input.send_key(&k).await,
        ClientMsg::KeyPress { k } => input.press_key(&k).await,
        ClientMsg::Backspace { n } => {
            for _ in 0..n {
                if let Err(e) = input.send_key("Backspace").await {
                    warn!("Backspace error: {}", e);
                    break;
                }
            }
            return;
        }
        ClientMsg::ToggleIME { mode } => {
            // Legacy handler: directly set IME state via platform
            let want_zh = mode == "zh";
            info!("ToggleIME (legacy): mode={}", mode);
            // Toggle to match desired state by reading current and toggling if needed
            let current = state.platform.get_ime_status();
            let need_toggle = (want_zh && current != "ZH") || (!want_zh && current != "EN");
            if need_toggle {
                state.platform.toggle_ime(state.ime_toggle_key.as_deref());
                // Wait for the OS/IME to process the simulated key event
                tokio::time::sleep(tokio::time::Duration::from_millis(150)).await;
            }
            // Push updated status
            state.push_ime_status().await;
            return;
        }
        ClientMsg::PressImeToggle => {
            // Physical IME toggle: simulate platform key press
            info!("PressImeToggle from {}", addr);
            drop(input);
            state.platform.toggle_ime(state.ime_toggle_key.as_deref());
            // Wait for the OS/IME to process the simulated key event
            // 50ms is too fast for some IMEs — they haven't updated their state yet
            tokio::time::sleep(tokio::time::Duration::from_millis(150)).await;
            // Push updated status
            state.push_ime_status().await;
            return;
        }
        ClientMsg::RefreshIme => {
            // Client requests current IME status (passive calibration)
            info!("RefreshIme from {}", addr);
            drop(input);
            state.push_ime_status().await;
            return;
        }
        ClientMsg::ApprovalResp { r } => {
            drop(input);
            let mut tx_lock = state.approval_tx.lock().await;
            if let Some(tx) = tx_lock.take() {
                let _ = tx.send(r.clone());
                info!("Approval response: {}", r);
            }
            return;
        }
        ClientMsg::Auth { .. } => {
            // Auth handled in connection setup, ignore here
            return;
        }
        ClientMsg::VigemCheck => {
            let installed = GamepadManager::is_installed();
            info!("ViGEm check from {}: installed={}", addr, installed);
            let msg = serde_json::to_string(&ServerMsg::VigemStatus { installed }).unwrap();
            drop(input);
            state.send_to_active(&msg).await;
            return;
        }
        ClientMsg::GamepadConnect { t } => {
            info!("Gamepad connect from {}: type={}", addr, t);
            drop(input);
            if t != "xbox" && t != "ps" {
                warn!("Unknown gamepad type: {}", t);
                return;
            }
            let Some(rumble_sink) = state.rumble_sink_for(addr).await else {
                warn!("No active feedback route for gamepad session from {}", addr);
                return;
            };
            state.start_diagnostics_session();
            let mut gamepad = state.gamepad_lock();
            gamepad.owner = None;
            let result = match t.as_str() {
                "xbox" => gamepad.manager.create_xbox(rumble_sink),
                "ps" => gamepad.manager.create_ds4(rumble_sink),
                _ => unreachable!(),
            };
            match result {
                Ok(()) => gamepad.owner = Some(addr.to_owned()),
                Err(e) => warn!("Failed to create gamepad: {}", e),
            }
            return;
        }
        ClientMsg::GamepadState {
            lx,
            ly,
            rx,
            ry,
            lt,
            rt,
            b,
        } => {
            drop(input);
            let mut gamepad = state.gamepad_lock();
            if gamepad.owner.as_deref() != Some(addr) {
                return;
            }
            if let Err(e) = gamepad.manager.update(lx, ly, rx, ry, lt, rt, b) {
                // Only log occasionally to avoid spam
                if rand::random::<u8>() < 5 {
                    warn!("Gamepad update error: {}", e);
                }
            }
            return;
        }
        ClientMsg::GamepadDisconnect => {
            info!("Gamepad disconnect from {}", addr);
            drop(input);
            state.destroy_gamepad_for(addr);
            return;
        }
        ClientMsg::SessionDisconnect => {
            info!("Session disconnect requested by {}", addr);
            drop(input);
            state.destroy_gamepad_for(addr);
            return;
        }
        ClientMsg::BleHello { .. } => {
            // BLE consumes and validates this before messages reach the shared
            // dispatcher. Other transports must not turn it into a session.
            return;
        }
        ClientMsg::SrcRate { .. } => {
            // 已在函数入口处理（更新指标后提前返回），此处仅为穷尽匹配。
            return;
        }
        ClientMsg::Capabilities {
            ble_mtu, ble_phy, ..
        } => {
            drop(input);
            if addr == SESSION_BLE {
                state.set_ble_diagnostics(ble_mtu, ble_phy);
            }
            let udp_config = state.udp_fast_config(addr);
            let msg = serde_json::to_string(&ServerMsg::Capabilities {
                v: 1,
                motion_v: 1,
                ds4_motion: cfg!(target_os = "windows"),
                gyro_stick: true,
                udp: udp_config.is_some(),
                ble_fast: addr == SESSION_BLE,
                touch_v: 1,
                ds4_touch: GamepadManager::ds4_touch_available(),
                ble_touch: addr == SESSION_BLE && GamepadManager::ds4_touch_available(),
                udp_port: udp_config.as_ref().map(|(port, _)| *port),
                udp_token: udp_config.map(|(_, token)| token),
            })
            .unwrap();
            state.send_to_active(&msg).await;
            return;
        }
    };

    if let Err(e) = result {
        warn!("Input error from {}: {}", addr, e);
    }
}

/// Handle a binary TLV message (gamepad state, input move/scroll, heartbeat)
/// 局域网（WS）下行心跳：携带桌面 wall-clock 时间戳，供手机端时钟同步
/// （延迟测量的绝对偏移估计）。接收端掉落时自动退出。
fn spawn_ws_downlink_heartbeat(tx: mpsc::UnboundedSender<Message>) -> tokio::task::JoinHandle<()> {
    tokio::spawn(async move {
        let mut interval = tokio::time::interval(std::time::Duration::from_millis(500));
        interval.set_missed_tick_behavior(tokio::time::MissedTickBehavior::Skip);
        interval.tick().await;
        loop {
            interval.tick().await;
            let frame = TlvFrame {
                frame_type: FRAME_HEARTBEAT,
                payload: crate::perf::wall_micros().to_be_bytes().to_vec(),
            }
            .encode();
            if tx.send(Message::Binary(frame.into())).is_err() {
                break;
            }
        }
    })
}

async fn handle_binary_msg(msg: ClientMessage, state: &Arc<ServerState>, addr: &str) {
    match msg {
        ClientMessage::BinaryGamepad(gp) => {
            let mut gamepad = state.gamepad_lock();
            if gamepad.owner.as_deref() != Some(addr) {
                return;
            }
            let transport = match addr {
                SESSION_BLE => "ble",
                SESSION_USB => "usb",
                _ => "wifi",
            };
            state
                .gamepad_metrics
                .lock()
                .unwrap_or_else(|poisoned| poisoned.into_inner())
                .record_frame(&gp, transport);
            if let Err(e) = gamepad.manager.update_binary(&gp) {
                // Only log occasionally to avoid spam
                if rand::random::<u8>() < 5 {
                    warn!("Gamepad binary update error from {}: {}", addr, e);
                }
            }
        }
        ClientMessage::BinaryMotion(motion) => {
            state.handle_motion_binary(&motion, addr);
        }
        ClientMessage::BinaryTouch(touch) => {
            state.handle_touch_binary(&touch, addr);
        }
        ClientMessage::BinaryMove { x, y } => {
            let input = state.input.lock().await;
            if let Err(e) = input.mouse_move(x as f64, y as f64).await {
                if rand::random::<u8>() < 5 {
                    warn!("Binary move error from {}: {}", addr, e);
                }
            }
        }
        ClientMessage::BinaryScroll { x, y } => {
            let input = state.input.lock().await;
            if let Err(e) = input.mouse_scroll(x as f64, y as f64).await {
                if rand::random::<u8>() < 5 {
                    warn!("Binary scroll error from {}: {}", addr, e);
                }
            }
        }
        ClientMessage::Heartbeat => {
            // Heartbeat received, no action needed
        }
        ClientMessage::Json(_) => {
            // Should not reach here — JSON messages go through handle_client_msg
            warn!("Unexpected Json in handle_binary_msg from {}", addr);
        }
    }
}

/// 统一消息分发入口（供 USB/BLE 等非 WebSocket 通道调用）
pub async fn handle_client_message_static(
    msg: ClientMessage,
    state: &Arc<ServerState>,
    addr: &str,
) {
    match msg {
        ClientMessage::Json(json_msg) => {
            handle_client_msg(json_msg, state, addr).await;
        }
        other => {
            handle_binary_msg(other, state, addr).await;
        }
    }
}
