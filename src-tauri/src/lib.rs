use serde::{Deserialize, Serialize};
use std::path::PathBuf;
use std::sync::Arc;
use tauri::{Emitter, Manager, State};
use tokio::sync::{broadcast, Mutex};

mod ble;
mod codec;
mod config;
mod gamepad;
pub mod input;
mod perf;
mod platform;
mod protocol;
pub mod server;
pub mod usb;
#[cfg(target_os = "windows")]
mod usb_winusb;
#[cfg(target_os = "windows")]
mod vigem_native;

use config::AppConfig;
use server::ServerState;

/// Connection mode
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub enum ConnectionMode {
    Wifi,
    Usb,
    Ble,
}

/// Tauri-managed app state
pub struct AppState {
    server_state: Option<Arc<ServerState>>,
    stop_tx: Option<broadcast::Sender<()>>,
    server_handle: Option<tokio::task::JoinHandle<()>>,
    usb_handle: Option<tokio::task::JoinHandle<()>>,
    ble_handle: Option<tokio::task::JoinHandle<()>>,
    port: u16,
    running: bool,
    config_path: PathBuf,
    config: AppConfig,
    connection_mode: ConnectionMode,
    allow_exit: bool,
    usb_ready_cache: Option<String>,
    usb_ready_misses: u8,
    /// USB 监听器停止标志：与 broadcast 互补。broadcast 消息会被
    /// `handle_aoa_device` 内部 select 消费，外层循环会漏检并在同一枚举上
    /// 重建会话（STOP 竞态，问题 4）；标志位可被所有层级可靠读取。
    usb_stop_flag: Option<Arc<std::sync::atomic::AtomicBool>>,
}

#[derive(Serialize)]
pub struct ServerStatus {
    pub running: bool,
    pub ip: String,
    pub port: u16,
    pub url: String,
    pub qr_svg: String,
    pub events: Vec<String>,
    pub device_name: Option<String>,
    pub ready_device_name: Option<String>,
    pub pin: Option<String>,
    pub connection_mode: String,
    pub connection_state: String,
}

// ─── Tauri Commands ────────────────────────────────────────

#[tauri::command]
async fn get_status(state: State<'_, Mutex<AppState>>) -> Result<ServerStatus, String> {
    let (running, port, connection_mode, server_state) = {
        let app = state.lock().await;
        (
            app.running,
            app.port,
            app.connection_mode.clone(),
            app.server_state.clone(),
        )
    };
    let ip = server::get_local_ip();
    let url = format!("http://{}:{}", ip, port);
    let qr_svg = server::generate_qr_svg(&url);

    let device_name = if let Some(ref ss) = server_state {
        ss.connected_device.lock().await.clone()
    } else {
        None
    };

    let idle_usb_device = if matches!(&connection_mode, ConnectionMode::Usb) && !running {
        let probed = tokio::task::spawn_blocking(usb::probe_ready_device)
            .await
            .unwrap_or(None);
        let mut app = state.lock().await;
        match probed {
            Some(device) => {
                app.usb_ready_cache = Some(device.clone());
                app.usb_ready_misses = 0;
                Some(device)
            }
            None => {
                app.usb_ready_misses = app.usb_ready_misses.saturating_add(1);
                if app.usb_ready_misses >= 3 {
                    app.usb_ready_cache = None;
                }
                app.usb_ready_cache.clone()
            }
        }
    } else {
        None
    };

    let ready_device_name = if device_name.is_none() {
        if idle_usb_device.is_some() {
            idle_usb_device.clone()
        } else if let Some(ref ss) = server_state {
            let usb_name = ss.usb_device_name.lock().await.clone();
            if usb_name.is_some() {
                usb_name
            } else {
                ss.ble_device_name.lock().await.clone()
            }
        } else {
            None
        }
    } else {
        None
    };

    let pin = if let Some(ref ss) = server_state {
        Some(ss.pin.lock().await.clone())
    } else {
        None
    };

    let connection_mode_str = match &connection_mode {
        ConnectionMode::Wifi => "wifi".to_string(),
        ConnectionMode::Usb => "usb".to_string(),
        ConnectionMode::Ble => "ble".to_string(),
    };
    let connection_state = if device_name.is_some() {
        "connected"
    } else if running {
        "connecting"
    } else if matches!(&connection_mode, ConnectionMode::Usb) && idle_usb_device.is_some() {
        "ready"
    } else {
        "disconnected"
    }
    .to_string();

    Ok(ServerStatus {
        running,
        ip,
        port,
        url,
        qr_svg,
        events: Vec::new(),
        device_name,
        ready_device_name,
        pin,
        connection_mode: connection_mode_str,
        connection_state,
    })
}

#[tauri::command]
async fn get_input_diagnostics(
    state: State<'_, Mutex<AppState>>,
) -> Result<perf::DiagnosticsSnapshot, String> {
    let server_state = state.lock().await.server_state.clone();
    if let Some(server_state) = server_state {
        return Ok(server_state.diagnostics_snapshot());
    }
    let mut diagnostics = perf::MotionDiagnostics::new();
    Ok(diagnostics.snapshot(0))
}

/// 手柄端到端指标：真实回报率 + 输入延迟（三传输通用）。
#[tauri::command]
async fn get_gamepad_metrics(
    state: State<'_, Mutex<AppState>>,
) -> Result<perf::GamepadMetricsSnapshot, String> {
    let server_state = state.lock().await.server_state.clone();
    if let Some(server_state) = server_state {
        return Ok(server_state.gamepad_metrics_snapshot());
    }
    Ok(perf::GamepadMetrics::new().snapshot())
}

#[tauri::command]
async fn reset_gamepad_metrics(state: State<'_, Mutex<AppState>>) -> Result<(), String> {
    let server_state = state.lock().await.server_state.clone();
    if let Some(server_state) = server_state {
        server_state.reset_gamepad_metrics();
    }
    Ok(())
}

#[tauri::command]
async fn get_connection_mode(state: State<'_, Mutex<AppState>>) -> Result<String, String> {
    let app = state.lock().await;
    Ok(match app.connection_mode {
        ConnectionMode::Wifi => "wifi".to_string(),
        ConnectionMode::Usb => "usb".to_string(),
        ConnectionMode::Ble => "ble".to_string(),
    })
}

#[tauri::command]
async fn set_connection_mode(
    state: State<'_, Mutex<AppState>>,
    mode: String,
) -> Result<(), String> {
    let mut app = state.lock().await;
    if app.running {
        return Err("Cannot change connection mode while server is running".into());
    }
    app.connection_mode = match mode.as_str() {
        "wifi" => ConnectionMode::Wifi,
        "usb" => ConnectionMode::Usb,
        "ble" => ConnectionMode::Ble,
        _ => return Err("Invalid connection mode".into()),
    };
    app.usb_ready_cache = None;
    app.usb_ready_misses = 0;
    Ok(())
}

#[tauri::command]
async fn start_server_cmd(
    port: u16,
    state: State<'_, Mutex<AppState>>,
    app_handle: tauri::AppHandle,
) -> Result<ServerStatus, String> {
    let mut app = state.lock().await;
    if app.running {
        return Err("Server already running".into());
    }

    let input_sim = match input::InputSimulator::new().await {
        Ok(sim) => {
            usb::usb_diagnostic("input_sim_ready_at_start");
            sim
        }
        Err(e) => {
            usb::usb_diagnostic(&format!("input_sim_lazy (init failed at start: {e})"));
            input::InputSimulator::new_lazy()
        }
    };

    let server_state = Arc::new(ServerState::new(
        input_sim,
        app.config.ime_toggle_key.clone(),
        Some(app_handle.clone()),
    ));
    let (stop_tx, stop_rx) = broadcast::channel(1);

    let state_clone = server_state.clone();
    let port_clone = port;
    let connection_mode = app.connection_mode.clone();

    // Start server in background (for Wifi mode)
    let server_handle = if matches!(connection_mode, ConnectionMode::Wifi) {
        Some(tokio::spawn(async move {
            if let Err(e) = server::start_server(port_clone, state_clone, stop_rx).await {
                tracing::error!("Server error: {}", e);
            }
        }))
    } else {
        None
    };

    // Start USB AOA listener in background (for USB mode)
    let usb_stop_flag = Arc::new(std::sync::atomic::AtomicBool::new(false));
    let usb_handle = if matches!(connection_mode, ConnectionMode::Usb) {
        let usb_state = server_state.clone();
        let usb_stop_rx = stop_tx.subscribe();
        let usb_flag = usb_stop_flag.clone();
        Some(tokio::spawn(async move {
            usb::start_usb_listener(usb_state, usb_stop_rx, usb_flag).await;
        }))
    } else {
        None
    };

    // Start BLE GATT Server in background (for BLE mode)
    let ble_handle = if matches!(connection_mode, ConnectionMode::Ble) {
        let ble_state = server_state.clone();
        let ble_stop_rx = stop_tx.subscribe();
        Some(tokio::spawn(async move {
            ble::start_ble_server(ble_state, ble_stop_rx).await;
        }))
    } else {
        None
    };

    let ip = server::get_local_ip();
    let url = format!("http://{}:{}", ip, port);
    let qr_svg = server::generate_qr_svg(&url);
    let pin = server_state.pin.lock().await.clone();

    app.server_state = Some(server_state);
    app.stop_tx = Some(stop_tx);
    app.server_handle = server_handle;
    app.usb_handle = usb_handle;
    app.ble_handle = ble_handle;
    app.usb_stop_flag = Some(usb_stop_flag);
    app.port = port;
    app.running = true;

    let connection_mode_str = match connection_mode {
        ConnectionMode::Wifi => "wifi".to_string(),
        ConnectionMode::Usb => "usb".to_string(),
        ConnectionMode::Ble => "ble".to_string(),
    };

    Ok(ServerStatus {
        running: true,
        ip,
        port,
        url,
        qr_svg,
        events: Vec::new(),
        device_name: None,
        ready_device_name: None,
        pin: Some(pin),
        connection_mode: connection_mode_str,
        connection_state: "connecting".to_string(),
    })
}

#[tauri::command]
async fn stop_server_cmd(state: State<'_, Mutex<AppState>>) -> Result<(), String> {
    let mut app = state.lock().await;
    if !app.running {
        return Ok(());
    }

    // 先置 USB 停止标志：让监听器在所有层级（外层循环、会话 select、清理后）
    // 都能可靠地看到停止信号，避免 STOP 竞态导致的重建会话（问题 4）。
    if let Some(ref flag) = app.usb_stop_flag {
        flag.store(true, std::sync::atomic::Ordering::SeqCst);
    }

    // Close active WebSocket connection first
    if let Some(ref ss) = app.server_state {
        if let Some((_, tx)) = ss.active_ws.lock().await.take() {
            let _ = tx.send(axum::extract::ws::Message::Close(Some(
                axum::extract::ws::CloseFrame {
                    code: 1000,
                    reason: "server stopped".into(),
                },
            )));
        }
        let stopped_msg = serde_json::json!({"a": "wait", "reason": "server_stopped"}).to_string();
        let stopped_frame = codec::TlvFrame {
            frame_type: codec::FRAME_CONTROL,
            payload: stopped_msg.into_bytes(),
        }
        .encode();
        if let Some(tx) = ss.active_usb.lock().await.as_ref() {
            let _ = tx.send(stopped_frame.clone());
        }
        if let Some(tx) = ss.active_ble.lock().await.as_ref() {
            let _ = tx.send(stopped_frame);
        }
        tokio::time::sleep(tokio::time::Duration::from_millis(150)).await;
        ss.reset_session(server::ResetReason::ServerStop, None, false)
            .await;
    }

    if let Some(tx) = app.stop_tx.take() {
        let _ = tx.send(());
    }

    let server_handle = app.server_handle.take();
    let usb_handle = app.usb_handle.take();
    let ble_handle = app.ble_handle.take();
    let server_state = app.server_state.take();
    app.usb_stop_flag = None;
    app.running = false;
    drop(app);

    if let Some(handle) = server_handle {
        let _ = tokio::time::timeout(tokio::time::Duration::from_secs(3), handle).await;
    }
    if let Some(handle) = usb_handle {
        let _ = tokio::time::timeout(tokio::time::Duration::from_secs(3), handle).await;
    }
    if let Some(handle) = ble_handle {
        let _ = tokio::time::timeout(tokio::time::Duration::from_secs(3), handle).await;
    }
    if let Some(server_state) = server_state {
        server_state.input.lock().await.close().await;
    }

    Ok(())
}

// ─── IME Config Commands ──────────────────────────────────

#[derive(Serialize)]
struct ImeConfigResponse {
    ime_toggle_key: Option<String>,
}

#[tauri::command]
async fn get_ime_config(state: State<'_, Mutex<AppState>>) -> Result<ImeConfigResponse, String> {
    let app = state.lock().await;
    Ok(ImeConfigResponse {
        ime_toggle_key: app.config.ime_toggle_key.clone(),
    })
}

#[tauri::command]
async fn save_ime_config(
    ime_toggle_key: Option<String>,
    state: State<'_, Mutex<AppState>>,
) -> Result<(), String> {
    let mut app = state.lock().await;
    app.config.ime_toggle_key = ime_toggle_key.clone();
    config::save_config(&app.config_path, &app.config)?;
    // If server is running, the new config takes effect on next server start
    if app.server_state.is_some() {
        tracing::info!(
            "IME toggle key saved: {:?} (takes effect on next server start)",
            ime_toggle_key
        );
    }
    Ok(())
}

// ─── New Commands ─────────────────────────────────────────

/// Check if a port is available for binding
#[tauri::command]
async fn check_port(port: u16) -> Result<bool, String> {
    match tokio::net::TcpListener::bind(format!("0.0.0.0:{}", port)).await {
        Ok(_) => Ok(true),   // port available
        Err(_) => Ok(false), // port in use
    }
}

/// Get the application version string
#[tauri::command]
fn app_version() -> String {
    env!("CARGO_PKG_VERSION").to_string()
}

/// Check if ViGEmBus driver is installed
#[derive(Serialize)]
struct DriverStatus {
    installed: bool,
    version: Option<String>,
}

#[derive(Serialize)]
struct DriverStatuses {
    vigem: DriverStatus,
    usb: DriverStatus,
}

#[tauri::command]
fn get_driver_status() -> DriverStatuses {
    DriverStatuses {
        vigem: DriverStatus {
            installed: gamepad::GamepadManager::is_installed(),
            version: gamepad::GamepadManager::driver_version(),
        },
        usb: DriverStatus {
            installed: usb::check_usb_driver(),
            version: usb::driver_version(),
        },
    }
}

#[tauri::command]
async fn install_vigem_driver() -> Result<String, String> {
    #[cfg(target_os = "windows")]
    {
        let result = tokio::task::spawn_blocking(|| {
            use std::os::windows::process::CommandExt;
            use std::process::Command;

            const CREATE_NO_WINDOW: u32 = 0x08000000;
            let status = Command::new("winget")
                .args([
                    "install",
                    "--id",
                    "ViGEm.ViGEmBus",
                    "--exact",
                    "--silent",
                    "--accept-source-agreements",
                    "--accept-package-agreements",
                ])
                .creation_flags(CREATE_NO_WINDOW)
                .status()
                .map_err(|e| format!("无法启动 winget: {e}"))?;
            if status.success() {
                Ok("ViGEmBus 安装程序已完成，请稍候刷新驱动状态。".to_string())
            } else {
                Err(format!("ViGEmBus 安装失败，退出码: {}", status))
            }
        })
        .await
        .map_err(|e| format!("驱动安装任务失败: {e}"))??;
        return Ok(result);
    }
    #[cfg(not(target_os = "windows"))]
    {
        Err("ViGEmBus 仅支持 Windows".to_string())
    }
}

/// Check if USB driver (libusb) is available and can open AOA devices
/// USB 诊断：枚举所有 USB 设备，返回诊断信息
/// 尝试为检测到的 Android/AOA 设备安装 WinUSB 驱动（Windows only）
/// USB 调试：创建详细的 USB 通信日志
/// 检查 WinUSB 驱动状态
/// 重置指定的 USB 设备
/// Get whether autostart on boot is enabled
#[tauri::command]
fn get_autostart(app: tauri::AppHandle) -> bool {
    use tauri_plugin_autostart::AutoLaunchManager;
    if let Some(manager) = app.try_state::<AutoLaunchManager>() {
        manager.is_enabled().unwrap_or(false)
    } else {
        false
    }
}

/// Toggle autostart on boot
#[tauri::command]
fn set_autostart(app: tauri::AppHandle, enable: bool) -> Result<(), String> {
    use tauri_plugin_autostart::AutoLaunchManager;
    let manager = app
        .try_state::<AutoLaunchManager>()
        .ok_or("Autostart plugin not initialized")?;
    if enable {
        manager
            .enable()
            .map_err(|e| format!("Failed to enable autostart: {}", e))?;
    } else {
        manager
            .disable()
            .map_err(|e| format!("Failed to disable autostart: {}", e))?;
    }
    Ok(())
}

/// Get minimize-to-tray setting
#[tauri::command]
fn get_minimize_to_tray(state: State<'_, Mutex<AppState>>) -> bool {
    state.blocking_lock().config.minimize_to_tray
}

/// Set minimize-to-tray setting
#[tauri::command]
fn set_minimize_to_tray(state: State<'_, Mutex<AppState>>, enable: bool) -> Result<(), String> {
    let mut s = state.blocking_lock();
    s.config.minimize_to_tray = enable;
    config::save_config(&s.config_path, &s.config)
}

#[tauri::command]
async fn confirm_exit(
    state: State<'_, Mutex<AppState>>,
    app_handle: tauri::AppHandle,
) -> Result<(), String> {
    state.lock().await.allow_exit = true;
    app_handle.exit(0);
    Ok(())
}

/// Return whether a controller session is currently active.
/// `AppState::running` only means that a listener is running and is not
/// sufficient for deciding whether closing the app will interrupt a device.
async fn has_active_connection(app_handle: &tauri::AppHandle) -> bool {
    let state = app_handle.state::<Mutex<AppState>>();
    let server_state = {
        let app = state.lock().await;
        app.server_state.clone()
    };
    let Some(server_state) = server_state else {
        return false;
    };

    server_state.connected_device.lock().await.is_some()
        || server_state.usb_device_name.lock().await.is_some()
        || server_state.ble_device_name.lock().await.is_some()
        || server_state.active_ws.lock().await.is_some()
        || server_state.active_usb.lock().await.is_some()
        || server_state.active_ble.lock().await.is_some()
}

// ─── Tauri App Setup ──────────────────────────────────────

pub fn run() {
    tracing_subscriber::fmt::init();
    perf::enable_low_latency_process();

    tauri::Builder::default()
        .plugin(tauri_plugin_shell::init())
        .plugin(tauri_plugin_autostart::init(
            tauri_plugin_autostart::MacosLauncher::LaunchAgent,
            None,
        ))
        .plugin(tauri_plugin_single_instance::init(|app, _args, _cwd| {
            let _ = app.get_webview_window("main").unwrap().set_focus();
            let _ = app.get_webview_window("main").unwrap().show();
        }))
        .setup(|app| {
            let config_path = app
                .path()
                .app_config_dir()
                .unwrap_or_else(|_| PathBuf::from("."));
            let loaded_config = config::load_config(&config_path);
            app.manage(Mutex::new(AppState {
                server_state: None,
                stop_tx: None,
                server_handle: None,
                usb_handle: None,
                ble_handle: None,
                port: 8765,
                running: false,
                config_path,
                config: loaded_config,
                connection_mode: ConnectionMode::Wifi,
                allow_exit: false,
                usb_ready_cache: None,
                usb_ready_misses: 0,
                usb_stop_flag: None,
            }));

            // ── System Tray ──────────────────────────────
            use tauri::menu::{MenuBuilder, MenuItemBuilder};
            use tauri::tray::{MouseButton, MouseButtonState, TrayIconBuilder, TrayIconEvent};

            let show_item = MenuItemBuilder::with_id("show", "显示窗口").build(app)?;
            let quit_item = MenuItemBuilder::with_id("quit", "退出").build(app)?;
            let menu = MenuBuilder::new(app)
                .items(&[&show_item, &quit_item])
                .build()?;

            let _tray = TrayIconBuilder::new()
                .icon(app.default_window_icon().unwrap().clone())
                .menu(&menu)
                .tooltip("NexusPad")
                .on_menu_event(|app, event| match event.id().as_ref() {
                    "show" => {
                        if let Some(win) = app.get_webview_window("main") {
                            let _ = win.show();
                            let _ = win.set_focus();
                        }
                    }
                    "quit" => {
                        let app = app.clone();
                        tauri::async_runtime::spawn(async move {
                            if has_active_connection(&app).await {
                                if let Some(win) = app.get_webview_window("main") {
                                    let _ = win.show();
                                    let _ = win.set_focus();
                                }
                                let _ = app.emit("confirm-exit", ());
                            } else {
                                app.exit(0);
                            }
                        });
                    }
                    _ => {}
                })
                .on_tray_icon_event(|tray, event| {
                    if let TrayIconEvent::Click {
                        button: MouseButton::Left,
                        button_state: MouseButtonState::Up,
                        ..
                    } = event
                    {
                        let app = tray.app_handle();
                        if let Some(win) = app.get_webview_window("main") {
                            let _ = win.show();
                            let _ = win.set_focus();
                        }
                    }
                })
                .build(app)?;

            // ── Close-to-tray: intercept window close ────
            let window = app.get_webview_window("main").unwrap();
            let window_clone = window.clone();
            let app_handle = app.handle().clone();
            window.on_window_event(move |event| {
                if let tauri::WindowEvent::CloseRequested { api, .. } = event {
                    let allow_exit = app_handle
                        .try_state::<tokio::sync::Mutex<AppState>>()
                        .map(|state| state.blocking_lock().allow_exit)
                        .unwrap_or(false);
                    if allow_exit {
                        return;
                    }
                    // Check minimize_to_tray setting. Actual connection state is
                    // checked asynchronously because the session locks are async.
                    let minimize = if let Some(state) =
                        app_handle.try_state::<tokio::sync::Mutex<AppState>>()
                    {
                        let app = state.blocking_lock();
                        app.config.minimize_to_tray
                    } else {
                        true
                    };
                    if minimize {
                        api.prevent_close();
                        let _ = window_clone.hide();
                    } else {
                        api.prevent_close();
                        let app = app_handle.clone();
                        tauri::async_runtime::spawn(async move {
                            if has_active_connection(&app).await {
                                let _ = app.emit("confirm-exit", ());
                            } else {
                                app.exit(0);
                            }
                        });
                    }
                }
            });

            Ok(())
        })
        .invoke_handler(tauri::generate_handler![
            get_status,
            get_input_diagnostics,
            get_gamepad_metrics,
            reset_gamepad_metrics,
            get_connection_mode,
            set_connection_mode,
            start_server_cmd,
            stop_server_cmd,
            get_ime_config,
            save_ime_config,
            check_port,
            app_version,
            get_driver_status,
            install_vigem_driver,
            get_autostart,
            set_autostart,
            get_minimize_to_tray,
            set_minimize_to_tray,
            confirm_exit,
        ])
        .build(tauri::generate_context!())
        .expect("error while building tauri application")
        .run(|app_handle, event| {
            if let tauri::RunEvent::ExitRequested { .. } = event {
                // 优雅退出收尾：此前 app.exit(0) 不清理会话，手机只能靠
                // 下行心跳静默超时（~3s）复位。这里尽力发送 server_stopped
                // 并清空状态，让对端立即确定复位（需求 2/问题 2）。
                graceful_shutdown_on_exit(app_handle);
            }
        });
}

/// 退出前的最佳努力清理：置 USB 停止标志、发送 server_stopped 终端帧、
/// 清空会话槽位与虚拟手柄。全部使用同步（blocking）路径，不阻塞退出。
fn graceful_shutdown_on_exit(app: &tauri::AppHandle) {
    let state = app.state::<Mutex<AppState>>();
    let Ok(guard) = state.try_lock() else {
        return;
    };
    let Some(ss) = guard.server_state.clone() else {
        return;
    };

    if let Some(ref flag) = guard.usb_stop_flag {
        flag.store(true, std::sync::atomic::Ordering::SeqCst);
    }

    let stopped_msg = serde_json::json!({"a": "wait", "reason": "server_stopped"}).to_string();
    let stopped_frame = codec::TlvFrame {
        frame_type: codec::FRAME_CONTROL,
        payload: stopped_msg.into_bytes(),
    }
    .encode();
    if let Some(tx) = ss.active_usb.blocking_lock().as_ref() {
        let _ = tx.send(stopped_frame.clone());
    }
    if let Some(tx) = ss.active_ble.blocking_lock().as_ref() {
        let _ = tx.send(stopped_frame);
    }
    if let Some((_, tx)) = ss.active_ws.blocking_lock().take() {
        let _ = tx.send(axum::extract::ws::Message::Close(Some(
            axum::extract::ws::CloseFrame {
                code: 1000,
                reason: "server stopped".into(),
            },
        )));
    }

    *ss.connected_device.blocking_lock() = None;
    *ss.usb_device_name.blocking_lock() = None;
    *ss.ble_device_name.blocking_lock() = None;
    ss.destroy_gamepad();
}

/// CLI mode: start server without Tauri GUI
pub fn run_cli() {
    tracing_subscriber::fmt::init();
    let args: Vec<String> = std::env::args().collect();
    let port: u16 = args
        .windows(2)
        .find(|w| w[0] == "--port")
        .and_then(|w| w[1].parse().ok())
        .unwrap_or(8765);
    let ime_key_arg: Option<String> = args
        .windows(2)
        .find(|w| w[0] == "--ime-key")
        .map(|w| w[1].clone());

    // Load config from exe directory, override with --ime-key if provided
    let exe_dir = std::env::current_exe()
        .ok()
        .and_then(|p| p.parent().map(|p| p.to_path_buf()))
        .unwrap_or_default();
    let mut app_config = config::load_config(&exe_dir);
    if let Some(key) = ime_key_arg {
        app_config.ime_toggle_key = Some(key);
    }

    let rt = tokio::runtime::Runtime::new().expect("Failed to create tokio runtime");
    rt.block_on(async {
        let input_sim = match input::InputSimulator::new().await {
            Ok(sim) => {
                eprintln!("[ok] InputSimulator ready");
                sim
            }
            Err(e) => {
                eprintln!("[warn] InputSimulator failed: {}", e);
                input::InputSimulator::new_lazy()
            }
        };

        let ime_toggle_key = app_config.ime_toggle_key.clone();
        let server_state = Arc::new(server::ServerState::new(input_sim, ime_toggle_key, None));
        let pin = server_state.pin.lock().await.clone();
        let local_ip = server::get_local_ip();
        let url = format!("http://{}:{}", local_ip, port);

        eprintln!("[info] Local IP: {}", local_ip);
        eprintln!("[info] Port: {}", port);
        eprintln!("[info] PIN: {}", pin);
        eprintln!("[info] URL: {}", url);
        if let Some(ref key) = app_config.ime_toggle_key {
            eprintln!("[info] IME toggle key: {}", key);
        }

        let (stop_tx, stop_rx) = tokio::sync::broadcast::channel(1);
        let state_clone = server_state.clone();

        let server_handle = tokio::spawn(async move {
            match server::start_server(port, state_clone, stop_rx).await {
                Ok(()) => eprintln!("[info] Server exited normally"),
                Err(e) => eprintln!("[error] Server error: {}", e),
            }
        });

        // Start USB AOA listener
        let usb_state = server_state.clone();
        let usb_stop_rx = stop_tx.subscribe();
        let usb_stop_flag = Arc::new(std::sync::atomic::AtomicBool::new(false));
        tokio::spawn(async move {
            usb::start_usb_listener(usb_state, usb_stop_rx, usb_stop_flag).await;
        });

        // Give server a moment to start
        tokio::time::sleep(tokio::time::Duration::from_millis(500)).await;

        eprintln!("[ok] Server running on port {}", port);
        eprintln!("Open {} in phone browser", url);
        eprintln!("PIN: {}", pin);
        eprintln!("Press Ctrl+C to stop");

        // Wait for Ctrl+C
        let _ = tokio::signal::ctrl_c().await;

        eprintln!("Stopping...");
        let _ = stop_tx.send(());
        let _ = tokio::time::timeout(tokio::time::Duration::from_secs(2), server_handle).await;
        eprintln!("Stopped.");
    });
}
