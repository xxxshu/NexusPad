/// BLE (Bluetooth Low Energy) GATT Server 传输通道
///
/// 架构: PC 作为 BLE Peripheral 广播 NexusPad 服务，手机作为 Central 连接。
/// GATT Service: 4e5c0001-f2cb-4931-a20c-7b1981273948
///   TX (Notify):  4e5c0002-f2cb-4931-a20c-7b1981273948 (Server→Client)
///   RX (WriteNoRsp): 4e5c0003-f2cb-4931-a20c-7b1981273948 (Client→Server)
///
/// Windows 实现使用 WinRT GattServiceProvider API。
/// TODO: WinRT API 需在真实设备上测试验证后填充具体调用。
use std::sync::Arc;

use tokio::sync::{broadcast, mpsc};
use tracing::{info, warn};

use crate::server::ServerState;

// ─── BLE UUID 常量 ─────────────────────────────────────────

pub const SERVICE_UUID: &str = "4e5c0001-f2cb-4931-a20c-7b1981273948";
pub const CHAR_TX_UUID: &str = "4e5c0002-f2cb-4931-a20c-7b1981273948";
pub const CHAR_RX_UUID: &str = "4e5c0003-f2cb-4931-a20c-7b1981273948";

#[cfg(target_os = "windows")]
fn ble_diagnostic(message: &str) {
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
    let path = directory.join("ble.log");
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

// ─── BLE GATT Server 主入口 ────────────────────────────────

/// 启动 BLE GATT Server (所有平台统一入口)
pub async fn start_ble_server(state: Arc<ServerState>, mut stop_rx: broadcast::Receiver<()>) {
    info!("BLE GATT Server: starting...");

    #[cfg(target_os = "windows")]
    {
        match run_windows_ble_server(&state, &mut stop_rx).await {
            Ok(()) => info!("BLE server exited normally"),
            Err(e) => warn!("BLE server error: {}", e),
        }
    }

    #[cfg(not(target_os = "windows"))]
    {
        info!("BLE GATT Server: not available on this platform");
        let _ = stop_rx.recv().await;
    }

    // Cleanup（统一复位入口；非 Windows 平台/服务停止，recovering=false）
    state
        .reset_session(crate::server::ResetReason::ServerStop, None, false)
        .await;
    state.send_event("❌ BLE 服务已停止".to_string());
}

// ─── Windows 实现 ──────────────────────────────────────────

#[cfg(target_os = "windows")]
async fn run_windows_ble_server(
    state: &Arc<ServerState>,
    stop_rx: &mut broadcast::Receiver<()>,
) -> anyhow::Result<()> {
    use windows::core::GUID;
    use windows::Devices::Bluetooth::GenericAttributeProfile::*;
    use windows::Foundation::TypedEventHandler;
    use windows::Storage::Streams::{DataReader, DataWriter};

    use crate::codec::{
        self, BleFragmentV1Decoder, BleMotionRecordV1Decoder, BleTouchRecordV1Decoder,
        GamepadStateBinary, TlvFrame, FRAME_BLE_FRAGMENT, FRAME_BLE_MOTION, FRAME_BLE_TOUCH,
        FRAME_CONTROL, FRAME_GAMEPAD, FRAME_HEARTBEAT, FRAME_INPUT,
    };
    use crate::protocol::{ClientMessage, ClientMsg};

    // Helper: parse UUID string to GUID
    fn parse_guid(s: &str) -> GUID {
        let clean: String = s.chars().filter(|c| *c != '-').collect();
        if clean.len() != 32 {
            return GUID::zeroed();
        }
        let p = |start, len| u64::from_str_radix(&clean[start..start + len], 16).unwrap_or(0);
        GUID::from_values(
            p(0, 8) as u32,
            p(8, 4) as u16,
            p(12, 4) as u16,
            [
                p(16, 2) as u8,
                p(18, 2) as u8,
                p(20, 2) as u8,
                p(22, 2) as u8,
                p(24, 2) as u8,
                p(26, 2) as u8,
                p(28, 2) as u8,
                p(30, 2) as u8,
            ],
        )
    }

    info!("BLE GATT Server: creating service provider...");
    ble_diagnostic("server.start");

    // 1. 创建 GATT Service Provider
    let service_guid = parse_guid(SERVICE_UUID);
    let provider_result = GattServiceProvider::CreateAsync(service_guid)?.get()?;
    let provider = provider_result.ServiceProvider()?;
    info!("BLE: service provider created");

    // 2. 创建 TX Characteristic (Notify) — 不要求加密，避免触发配对
    let tx_guid = parse_guid(CHAR_TX_UUID);
    let tx_params = GattLocalCharacteristicParameters::new()?;
    tx_params.SetCharacteristicProperties(GattCharacteristicProperties::Notify)?;
    tx_params.SetReadProtectionLevel(GattProtectionLevel::Plain)?;
    let tx_result = provider
        .Service()?
        .CreateCharacteristicAsync(tx_guid, &tx_params)?
        .get()?;
    let tx_char = tx_result.Characteristic()?;
    info!("BLE: TX characteristic created (Notify, Plain)");

    use std::sync::atomic::{AtomicBool, Ordering};
    let connected_flag = Arc::new(AtomicBool::new(false));
    let confirmed_nonce = Arc::new(std::sync::Mutex::new(None::<String>));
    let active_client = Arc::new(std::sync::Mutex::new(None::<GattSubscribedClient>));
    let (notify_tx, mut notify_rx) = mpsc::unbounded_channel::<Vec<u8>>();
    let tx_char_writer = tx_char.clone();
    let state_notify = state.clone();
    let confirmed_nonce_notify = confirmed_nonce.clone();
    let active_client_notify = active_client.clone();
    let connected_flag_notify = connected_flag.clone();
    let notify_task = tokio::spawn(async move {
        let mut sequence = 0u8;
        'notify_loop: while let Some(data) = notify_rx.recv().await {
            let is_heartbeat = data.first() == Some(&FRAME_HEARTBEAT);
            if !is_heartbeat {
                ble_diagnostic(&format!("notify.dequeue bytes={}", data.len()));
            }
            let records = if data.len() <= 20 {
                vec![data]
            } else {
                let records = codec::encode_ble_fragments(&data, 20, sequence).unwrap_or_default();
                sequence = sequence.wrapping_add(1);
                records
            };
            for record in records {
                let result = (|| -> anyhow::Result<()> {
                    let client = active_client_notify
                        .lock()
                        .unwrap_or_else(|poisoned| poisoned.into_inner())
                        .clone()
                        .ok_or_else(|| anyhow::anyhow!("no retained BLE subscriber"))?;
                    let writer = DataWriter::new()?;
                    writer.WriteBytes(&record)?;
                    let buffer = writer.DetachBuffer()?;
                    let notification = tx_char_writer
                        .NotifyValueForSubscribedClientAsync(&buffer, &client)?
                        .get()?;
                    let status = notification.Status()?;
                    if status != GattCommunicationStatus::Success {
                        anyhow::bail!("notification status: {status:?}");
                    }
                    Ok(())
                })();
                if let Err(error) = result {
                    warn!("BLE notify failed: {}", error);
                    ble_diagnostic(&format!("notify.error {error}"));
                    connected_flag_notify.store(false, Ordering::SeqCst);
                    active_client_notify
                        .lock()
                        .unwrap_or_else(|poisoned| poisoned.into_inner())
                        .take();
                    let was_confirmed = confirmed_nonce_notify
                        .lock()
                        .unwrap_or_else(|poisoned| poisoned.into_inner())
                        .take()
                        .is_some();
                    // 统一复位入口（BLE 服务保持运行，recovering=true）
                    state_notify
                        .reset_session(
                            crate::server::ResetReason::SessionEnd,
                            Some("蓝牙设备"),
                            true,
                        )
                        .await;
                    if was_confirmed {
                        state_notify.send_event("❌ BLE 通知发送失败，会话已释放".to_string());
                    }
                    continue 'notify_loop;
                }
                if !is_heartbeat {
                    ble_diagnostic(&format!("notify.sent bytes={}", record.len()));
                }
            }
        }
    });
    let heartbeat_tx = notify_tx.clone();
    let connected_flag_heartbeat = connected_flag.clone();
    let heartbeat_task = tokio::spawn(async move {
        let mut interval = tokio::time::interval(std::time::Duration::from_millis(500));
        interval.set_missed_tick_behavior(tokio::time::MissedTickBehavior::Skip);
        interval.tick().await;
        loop {
            interval.tick().await;
            if connected_flag_heartbeat.load(Ordering::SeqCst) {
                // 下行心跳携带桌面 wall-clock 时间戳（8B），供手机端时钟同步。
                let heartbeat = TlvFrame {
                    frame_type: FRAME_HEARTBEAT,
                    payload: crate::perf::wall_micros().to_be_bytes().to_vec(),
                }
                .encode();
                if heartbeat_tx.send(heartbeat).is_err() {
                    break;
                }
            }
        }
    });

    // 3. 创建 RX Characteristic (WriteWithoutResponse) — 不要求加密
    let rx_guid = parse_guid(CHAR_RX_UUID);
    let rx_params = GattLocalCharacteristicParameters::new()?;
    rx_params.SetCharacteristicProperties(GattCharacteristicProperties::WriteWithoutResponse)?;
    rx_params.SetWriteProtectionLevel(GattProtectionLevel::Plain)?;
    let rx_result = provider
        .Service()?
        .CreateCharacteristicAsync(rx_guid, &rx_params)?
        .get()?;
    let rx_char = rx_result.Characteristic()?;
    info!("BLE: RX characteristic created (WriteWithoutResponse, Plain)");

    // 4. 监听 RX 写入事件
    let state_write = state.clone();
    let ble_motion_decoder = Arc::new(std::sync::Mutex::new(BleMotionRecordV1Decoder::default()));
    let ble_touch_decoder = Arc::new(std::sync::Mutex::new(BleTouchRecordV1Decoder::default()));
    let ble_fragment_decoder = Arc::new(std::sync::Mutex::new(BleFragmentV1Decoder::default()));
    let motion_decoder_write = ble_motion_decoder.clone();
    let touch_decoder_write = ble_touch_decoder.clone();
    let fragment_decoder_write = ble_fragment_decoder.clone();
    let confirmed_nonce_write = confirmed_nonce.clone();
    let subscribed_write = connected_flag.clone();
    let tx_char_write = tx_char.clone();
    let active_client_write = active_client.clone();
    let notify_tx_write = notify_tx.clone();
    let rt_write = tokio::runtime::Handle::current();
    let metrics_ble = state.gamepad_metrics.clone();
    rx_char.WriteRequested(&TypedEventHandler::<
        GattLocalCharacteristic,
        GattWriteRequestedEventArgs,
    >::new(move |_char, args| {
        if let Some(args) = args.as_ref() {
            let request = args.GetRequestAsync()?.get()?;
            let option = request.Option()?;
            let value = request.Value()?;
            let reader = DataReader::FromBuffer(&value)?;
            let len = reader.UnconsumedBufferLength()? as usize;
            let mut buf = vec![0u8; len];
            reader.ReadBytes(&mut buf)?;
            if option == GattWriteOption::WriteWithResponse {
                request.Respond()?;
            }

            let control_write = buf.first() == Some(&FRAME_CONTROL);
            if control_write {
                let clients = tx_char_write.SubscribedClients()?;
                if clients.Size()? > 0 {
                    *active_client_write
                        .lock()
                        .unwrap_or_else(|error| error.into_inner()) = Some(clients.GetAt(0)?);
                    subscribed_write.store(true, Ordering::SeqCst);
                }
                ble_diagnostic(&format!(
                    "rx.control bytes={} option={:?} subscribed={}",
                    buf.len(),
                    option,
                    subscribed_write.load(Ordering::SeqCst)
                ));
            }

            if !subscribed_write.load(Ordering::SeqCst) {
                warn!("BLE: dropped write before TX subscription became visible");
                if control_write {
                    ble_diagnostic("rx.control.drop not-subscribed");
                }
                return Ok(());
            }

            // 解码 TLV 帧并分发到消息处理器
            let complete = if buf.first() == Some(&FRAME_BLE_FRAGMENT) {
                fragment_decoder_write
                    .lock()
                    .unwrap_or_else(|error| error.into_inner())
                    .push(&buf)
                    .flatten()
            } else {
                Some(buf)
            };
            let msg = complete.and_then(|buf| {
                // 上行心跳时钟同步字段（手机→桌面），覆盖碎片重组路径。
                if buf.first() == Some(&FRAME_HEARTBEAT) && buf.len() >= 27 {
                    let p_send = u64::from_be_bytes(buf[3..11].try_into().unwrap_or([0u8; 8]));
                    let d_echo = u64::from_be_bytes(buf[11..19].try_into().unwrap_or([0u8; 8]));
                    let p_hold = u64::from_be_bytes(buf[19..27].try_into().unwrap_or([0u8; 8]));
                    metrics_ble
                        .lock()
                        .unwrap_or_else(|poisoned| poisoned.into_inner())
                        .record_heartbeat(p_send, d_echo, p_hold);
                }
                if buf.first() == Some(&FRAME_BLE_MOTION) {
                    return motion_decoder_write
                        .lock()
                        .unwrap_or_else(|error| error.into_inner())
                        .decode(&buf)
                        .map(ClientMessage::BinaryMotion);
                }
                if buf.first() == Some(&FRAME_BLE_TOUCH) {
                    return touch_decoder_write
                        .lock()
                        .unwrap_or_else(|error| error.into_inner())
                        .decode(&buf)
                        .map(ClientMessage::BinaryTouch);
                }
                let Some((frame, consumed)) = TlvFrame::decode(&buf) else {
                    return None;
                };
                if consumed != buf.len() {
                    None
                } else {
                    match frame.frame_type {
                        FRAME_GAMEPAD => GamepadStateBinary::decode(&frame.payload)
                            .map(ClientMessage::BinaryGamepad),
                        FRAME_INPUT => codec::decode_input_move(&frame.payload)
                            .map(|(x, y)| ClientMessage::BinaryMove { x, y })
                            .or_else(|| {
                                codec::decode_input_scroll(&frame.payload)
                                    .map(|(x, y)| ClientMessage::BinaryScroll { x, y })
                            }),
                        FRAME_HEARTBEAT => Some(ClientMessage::Heartbeat),
                        FRAME_CONTROL => String::from_utf8(frame.payload)
                            .ok()
                            .and_then(|s| ClientMessage::from_text(&s)),
                        _ => None,
                    }
                }
            });
            if let Some(msg) = msg {
                if matches!(&msg, ClientMessage::Json(ClientMsg::BleHello { .. })) {
                    ble_diagnostic("hello.parsed");
                }
                let state = state_write.clone();
                let session_nonce = confirmed_nonce_write.clone();
                let notify = notify_tx_write.clone();
                rt_write.spawn(async move {
                    match msg {
                        ClientMessage::Json(ClientMsg::BleHello { v, nonce }) => {
                            ble_diagnostic(&format!("hello.handle version={v}"));
                            if v != 1
                                || nonce.len() != 32
                                || !nonce.chars().all(|c| c.is_ascii_hexdigit())
                            {
                                warn!("BLE: rejected invalid application handshake");
                                ble_diagnostic("hello.reject invalid");
                                return;
                            }

                            let busy = state.active_ws.lock().await.is_some()
                                || state.active_usb.lock().await.is_some();
                            if busy {
                                ble_diagnostic("hello.reject busy");
                                let wait = serde_json::json!({
                                    "a": "wait",
                                    "reason": "busy",
                                    "transport": "ble",
                                    "nonce": nonce,
                                })
                                .to_string();
                                let frame = TlvFrame {
                                    frame_type: FRAME_CONTROL,
                                    payload: wait.into_bytes(),
                                }
                                .encode();
                                let _ = notify.send(frame);
                                return;
                            }

                            let newly_confirmed = {
                                let mut current = session_nonce
                                    .lock()
                                    .unwrap_or_else(|error| error.into_inner());
                                match current.as_deref() {
                                    None => {
                                        *current = Some(nonce.clone());
                                        true
                                    }
                                    Some(existing) if existing == nonce => false,
                                    Some(_) => {
                                        *current = Some(nonce.clone());
                                        true
                                    }
                                }
                            };

                            let device_name = "蓝牙设备".to_string();
                            if newly_confirmed {
                                state.release_gamepad_for_owner_switch(crate::server::SESSION_BLE);
                                *state.active_ble.lock().await = Some(notify.clone());
                                *state.ble_device_name.lock().await = Some(device_name.clone());
                                *state.connected_device.lock().await = Some(device_name.clone());
                                state.send_event("✅ 蓝牙应用层握手成功".to_string());
                                state.emit_gui_event(
                                    "device-authenticated",
                                    serde_json::json!({ "device_name": device_name }),
                                );
                                info!("BLE controller confirmed by application handshake");
                            }

                            let ack = serde_json::json!({
                                "a": "ctrl_ok",
                                "transport": "ble",
                                "nonce": nonce,
                            })
                            .to_string();
                            let frame = TlvFrame {
                                frame_type: FRAME_CONTROL,
                                payload: ack.into_bytes(),
                            }
                            .encode();
                            let _ = notify.send(frame);
                            ble_diagnostic("hello.ack.queued");
                            if newly_confirmed {
                                state.push_ime_status().await;
                            }
                        }
                        other => {
                            let confirmed = session_nonce
                                .lock()
                                .unwrap_or_else(|error| error.into_inner())
                                .is_some();
                            if !confirmed {
                                warn!("BLE: dropped input before application handshake");
                                return;
                            }
                            crate::server::handle_client_message_static(
                                other,
                                &state,
                                crate::server::SESSION_BLE,
                            )
                            .await;
                        }
                    }
                });
            } else if control_write {
                ble_diagnostic("rx.control.decode-failed");
            }
        }
        Ok(())
    }))?;

    // 5. 监听订阅状态变化 — 用作连接/断开检测
    //    手机订阅 TX Notify 时 SubscribedClients > 0 → 已连接
    //    断开时归零 → 已断开
    let state_sub = state.clone();
    let flag_sub = connected_flag.clone();
    let confirmed_nonce_sub = confirmed_nonce.clone();
    let motion_decoder_sub = ble_motion_decoder.clone();
    let touch_decoder_sub = ble_touch_decoder.clone();
    let fragment_decoder_sub = ble_fragment_decoder.clone();
    let active_client_sub = active_client.clone();
    let rt = tokio::runtime::Handle::current();
    tx_char.SubscribedClientsChanged(&TypedEventHandler::<
        GattLocalCharacteristic,
        windows::core::IInspectable,
    >::new(move |sender, _args| {
        if let Some(sender) = sender.as_ref() {
            let clients = sender.SubscribedClients()?;
            let count = clients.Size()?;
            ble_diagnostic(&format!("subscribe.count={count}"));
            let was = flag_sub.load(Ordering::SeqCst);
            if count > 0 && !was {
                flag_sub.store(true, Ordering::SeqCst);
                let client = clients.GetAt(0)?;
                ble_diagnostic("subscriber.retain server-only");
                *active_client_sub
                    .lock()
                    .unwrap_or_else(|error| error.into_inner()) = Some(client);
                *confirmed_nonce_sub
                    .lock()
                    .unwrap_or_else(|error| error.into_inner()) = None;
                *motion_decoder_sub
                    .lock()
                    .unwrap_or_else(|error| error.into_inner()) =
                    BleMotionRecordV1Decoder::default();
                *touch_decoder_sub
                    .lock()
                    .unwrap_or_else(|error| error.into_inner()) =
                    BleTouchRecordV1Decoder::default();
                fragment_decoder_sub
                    .lock()
                    .unwrap_or_else(|error| error.into_inner())
                    .reset();
                state_sub.send_event("🔵 BLE GATT 已连接，等待应用层握手".to_string());
            } else if count == 0 && was {
                flag_sub.store(false, Ordering::SeqCst);
                active_client_sub
                    .lock()
                    .unwrap_or_else(|error| error.into_inner())
                    .take();
                let was_confirmed = confirmed_nonce_sub
                    .lock()
                    .unwrap_or_else(|error| error.into_inner())
                    .take()
                    .is_some();
                *motion_decoder_sub
                    .lock()
                    .unwrap_or_else(|error| error.into_inner()) =
                    BleMotionRecordV1Decoder::default();
                *touch_decoder_sub
                    .lock()
                    .unwrap_or_else(|error| error.into_inner()) =
                    BleTouchRecordV1Decoder::default();
                fragment_decoder_sub
                    .lock()
                    .unwrap_or_else(|error| error.into_inner())
                    .reset();
                let st = state_sub.clone();
                rt.spawn(async move {
                    // 统一复位入口（BLE 服务保持运行，recovering=true）
                    st.reset_session(
                        crate::server::ResetReason::SessionEnd,
                        Some("蓝牙设备"),
                        true,
                    )
                    .await;
                });
                state_sub.send_event(if was_confirmed {
                    "❌ 蓝牙设备已断开".to_string()
                } else {
                    "蓝牙设备在确认前断开".to_string()
                });
            }
        }
        Ok(())
    }))?;
    info!("BLE: subscribed-clients listener registered");

    // 6. 开始广播
    let adv_params = GattServiceProviderAdvertisingParameters::new()?;
    adv_params.SetIsConnectable(true)?;
    adv_params.SetIsDiscoverable(true)?;
    provider.StartAdvertisingWithParameters(&adv_params)?;
    info!("BLE GATT Server: advertising as 'NexusPad'");

    // 7. 等待停止信号
    stop_rx.recv().await.ok();

    // 8. 停止广播（统一复位入口；服务整体停止，recovering=false）
    provider.StopAdvertising()?;
    state
        .reset_session(
            crate::server::ResetReason::ServerStop,
            Some("蓝牙设备"),
            false,
        )
        .await;
    active_client
        .lock()
        .unwrap_or_else(|error| error.into_inner())
        .take();
    heartbeat_task.abort();
    notify_task.abort();
    info!("BLE GATT Server: advertising stopped");

    Ok(())
}
