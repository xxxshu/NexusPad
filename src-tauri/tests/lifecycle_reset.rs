//! 统一会话复位入口（reset_session）的幂等与状态机测试。
//!
//! 作为集成测试放在 `tests/` 目录：本机测试 exe 需嵌入 manifest 才能避开
//! AppCompat shim 问题（见 `handover/2026-08-16-connection-lifecycle-progress.md` 1.5），
//! 而 `build.rs` 的 `cargo:rustc-link-arg-tests` 只对独立测试目标生效。

use std::net::{IpAddr, Ipv4Addr, SocketAddr};
use std::sync::atomic::Ordering;
use std::sync::Arc;

use axum::extract::ws::Message;
use tokio::sync::mpsc;

use remote_touchpad_lib::input::InputSimulator;
use remote_touchpad_lib::server::{ResetReason, ServerState, SESSION_USB};
use remote_touchpad_lib::usb::is_current_usb_session;

fn test_state() -> Arc<ServerState> {
    Arc::new(ServerState::new(InputSimulator::new_lazy(), None, None))
}

fn dummy_ws_tx() -> mpsc::UnboundedSender<Message> {
    let (tx, _rx) = mpsc::unbounded_channel::<Message>();
    tx
}

fn dummy_bytes_tx() -> mpsc::UnboundedSender<Vec<u8>> {
    let (tx, _rx) = mpsc::unbounded_channel::<Vec<u8>>();
    tx
}

#[tokio::test]
async fn reset_session_clears_all_slots_and_is_idempotent() {
    let state = test_state();

    // 填满三种传输槽位与设备名
    *state.connected_device.lock().await = Some("phone-a".to_string());
    *state.usb_device_name.lock().await = Some("NexusPad AOA 18D1:2D01".to_string());
    *state.ble_device_name.lock().await = Some("BLE-phone".to_string());
    *state.active_usb.lock().await = Some(dummy_bytes_tx());
    *state.active_ble.lock().await = Some(dummy_bytes_tx());
    *state.active_ws.lock().await = Some((
        SocketAddr::new(IpAddr::V4(Ipv4Addr::LOCALHOST), 12345),
        dummy_ws_tx(),
    ));

    let cleared = state
        .reset_session(
            ResetReason::SessionEnd,
            Some("NexusPad AOA 18D1:2D01"),
            false,
        )
        .await;
    assert!(cleared, "首次复位应清掉非空槽位");

    assert!(state.connected_device.lock().await.is_none());
    assert!(state.usb_device_name.lock().await.is_none());
    assert!(state.ble_device_name.lock().await.is_none());
    assert!(state.active_usb.lock().await.is_none());
    assert!(state.active_ble.lock().await.is_none());
    assert!(state.active_ws.lock().await.is_none());

    // 幂等：重复复位不 panic、不重新清出东西
    let cleared_again = state
        .reset_session(ResetReason::SessionEnd, None, false)
        .await;
    assert!(!cleared_again, "槽位已空，重复复位不应报告清理");
    assert!(state.connected_device.lock().await.is_none());
}

#[tokio::test]
async fn reset_session_with_no_session_is_a_safe_noop() {
    let state = test_state();
    assert!(
        !state
            .reset_session(ResetReason::ServerStop, None, false)
            .await
    );
    assert!(
        !state
            .reset_session(ResetReason::SessionEnd, None, false)
            .await
    );
}

#[tokio::test]
async fn reset_session_releases_gamepad_owner() {
    let state = test_state();
    // 无 ViGEm 环境下不能真正创建虚拟手柄，但复位必须清空 owner 槽位且幂等。
    // owner 清空行为与 destroy_gamepad 一致：对 None 安全。
    assert!(
        !state.destroy_gamepad_for(SESSION_USB),
        "无 owner 时销毁应返回 false"
    );
    state
        .reset_session(ResetReason::SessionEnd, None, false)
        .await;
    assert!(!state.destroy_gamepad_for(SESSION_USB));
}

#[tokio::test]
async fn usb_session_generation_guards_stale_callbacks() {
    let state = test_state();

    // 会话 A 开始（模拟 usb.rs 的 fetch_add 起始序列）
    let gen_a = state.usb_session_gen.fetch_add(1, Ordering::SeqCst) + 1;
    assert!(is_current_usb_session(&state, gen_a));
    *state.usb_device_name.lock().await = Some("session-A".to_string());

    // 会话 A 结束、会话 B 开始
    let gen_b = state.usb_session_gen.fetch_add(1, Ordering::SeqCst) + 1;
    *state.usb_device_name.lock().await = Some("session-B".to_string());

    // 旧会话 A 的代际不再有效：其迟到 confirm/清理必须被拒绝
    assert!(!is_current_usb_session(&state, gen_a));
    // 当前会话 B 的代际有效
    assert!(is_current_usb_session(&state, gen_b));
    assert_ne!(gen_a, gen_b);
}
