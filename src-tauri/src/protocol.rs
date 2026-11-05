use serde::{Deserialize, Serialize};

use crate::codec::{
    self, GamepadStateBinary, MotionSampleV1, TlvFrame, TouchSampleV1, FRAME_GAMEPAD,
    FRAME_HEARTBEAT, FRAME_INPUT, FRAME_MOTION, FRAME_TOUCH, INPUT_SUB_MOVE, INPUT_SUB_SCROLL,
};

/// Client → Server messages
#[derive(Debug, Deserialize)]
#[serde(tag = "a")]
pub enum ClientMsg {
    #[serde(rename = "mv")]
    Move { x: f64, y: f64 },
    #[serde(rename = "clk")]
    Click {
        #[serde(default = "default_button")]
        b: u8,
    },
    #[serde(rename = "dbl")]
    DoubleClick,
    #[serde(rename = "md")]
    MouseDown {
        #[serde(default = "default_button")]
        b: u8,
    },
    #[serde(rename = "mu")]
    MouseUp {
        #[serde(default = "default_button")]
        b: u8,
    },
    #[serde(rename = "scr")]
    Scroll {
        #[serde(default)]
        y: f64,
        #[serde(default)]
        x: f64,
    },
    #[serde(rename = "pz")]
    PinchZoom { m: f64 },
    #[serde(rename = "type")]
    TypeText { t: String },
    #[serde(rename = "key")]
    Key { k: String },
    #[serde(rename = "kp")]
    KeyPress { k: String },
    #[serde(rename = "bs")]
    Backspace {
        #[serde(default = "default_one")]
        n: u32,
    },
    #[serde(rename = "ime")]
    ToggleIME {
        #[serde(default)]
        mode: String,
    },
    /// Request physical IME toggle (simulates platform key, no mode needed)
    #[serde(rename = "ime_toggle")]
    PressImeToggle,
    /// Request server to re-read and push current IME state
    #[serde(rename = "ime_refresh")]
    RefreshIme,
    #[serde(rename = "approval_resp")]
    ApprovalResp { r: String },
    #[serde(rename = "auth")]
    Auth { pin: String },
    /// Check if ViGEmBus driver is installed
    #[serde(rename = "vigem")]
    VigemCheck,
    /// Request to create a virtual gamepad (t = "xbox" | "ps" for DualShock 4)
    #[serde(rename = "gc")]
    GamepadConnect { t: String },
    /// Gamepad state snapshot (axes + triggers + button bitmask)
    #[serde(rename = "gp")]
    GamepadState {
        #[serde(default)]
        lx: f64,
        #[serde(default)]
        ly: f64,
        #[serde(default)]
        rx: f64,
        #[serde(default)]
        ry: f64,
        #[serde(default)]
        lt: f64,
        #[serde(default)]
        rt: f64,
        #[serde(default)]
        b: u32,
    },
    /// Request to destroy the virtual gamepad
    #[serde(rename = "gd")]
    GamepadDisconnect,
    /// Phone explicitly ended the current control session.
    #[serde(rename = "disconnect")]
    SessionDisconnect,
    /// 手机端源采样速率上报（每 ~2s；诊断页「手机源采样速率」，链路零损耗自证）
    #[serde(rename = "src_rate")]
    SrcRate { hz: u32 },
    /// BLE application-layer handshake. GATT subscription alone does not
    /// authorize input; the server echoes this nonce in ctrl_ok first.
    #[serde(rename = "ble_hello")]
    BleHello { v: u8, nonce: String },
    #[serde(rename = "caps")]
    Capabilities {
        v: u8,
        motion_v: u8,
        ds4_motion: bool,
        gyro_stick: bool,
        udp: bool,
        ble_fast: bool,
        gyro: bool,
        accel: bool,
        #[serde(default)]
        touch_v: u8,
        #[serde(default)]
        ds4_touch: bool,
        #[serde(default)]
        ble_touch: bool,
        #[serde(default)]
        ble_mtu: Option<u16>,
        #[serde(default)]
        ble_phy: Option<String>,
    },
}

#[cfg(test)]
mod tests {
    use super::{ClientMessage, ClientMsg};

    #[test]
    fn parses_ble_hello() {
        let message = ClientMessage::from_text(
            r#"{"a":"ble_hello","v":1,"nonce":"00112233445566778899aabbccddeeff"}"#,
        );

        assert!(matches!(
            message,
            Some(ClientMessage::Json(ClientMsg::BleHello { v: 1, nonce }))
                if nonce == "00112233445566778899aabbccddeeff"
        ));
    }

    #[test]
    fn old_capabilities_default_touch_fields() {
        let message = ClientMessage::from_text(
            r#"{"a":"caps","v":1,"motion_v":1,"ds4_motion":true,"gyro_stick":true,"udp":true,"ble_fast":true,"gyro":true,"accel":true}"#,
        );

        assert!(matches!(
            message,
            Some(ClientMessage::Json(ClientMsg::Capabilities {
                touch_v: 0,
                ds4_touch: false,
                ble_touch: false,
                ..
            }))
        ));
    }

    #[test]
    fn touch_binary_requires_one_exact_tlv_frame() {
        let mut bytes = vec![
            0x09, 0x00, 0x16, 0x01, 0x07, 0x01, 0x02, 0x03, 0x04, 0x01, 0x02, 0x03, 0x04, 0x05,
            0x06, 0x07, 0x08, 0x2A, 0xAB, 0xD6, 0x2C, 0x7F, 0x7F, 0xE7, 0x3A,
        ];
        assert!(matches!(
            ClientMessage::from_binary(&bytes),
            Some(ClientMessage::BinaryTouch(sample))
                if sample.sequence == 0x0102_0304 && sample.slots[1].x == 1919
        ));
        bytes.push(0);
        assert!(ClientMessage::from_binary(&bytes).is_none());
    }
}

fn default_button() -> u8 {
    1
}
fn default_one() -> u32 {
    1
}

/// Server → Client messages
#[derive(Debug, Clone, Serialize)]
#[serde(tag = "a")]
pub enum ServerMsg {
    #[serde(rename = "ctrl_ok")]
    CtrlOk {
        #[serde(skip_serializing_if = "Option::is_none")]
        proot: Option<bool>,
    },
    #[serde(rename = "wait")]
    Wait {
        #[serde(skip_serializing_if = "Option::is_none")]
        reason: Option<String>,
    },
    #[serde(rename = "approval_req")]
    ApprovalReq { ip: String },
    #[serde(rename = "auth_required")]
    AuthRequired,
    #[serde(rename = "auth_fail")]
    AuthFail,
    /// Push current IME status to client (sent on connect and after toggle)
    #[serde(rename = "ime_init")]
    ImeInit { status: String },
    /// ViGEmBus driver detection result
    #[serde(rename = "vigem")]
    VigemStatus { installed: bool },
    #[serde(rename = "caps")]
    Capabilities {
        v: u8,
        motion_v: u8,
        ds4_motion: bool,
        gyro_stick: bool,
        udp: bool,
        ble_fast: bool,
        touch_v: u8,
        ds4_touch: bool,
        ble_touch: bool,
        #[serde(skip_serializing_if = "Option::is_none")]
        udp_port: Option<u16>,
        #[serde(skip_serializing_if = "Option::is_none")]
        udp_token: Option<String>,
    },
}

// ─── 统一消息分发 ──────────────────────────────────────────

/// 解析后的客户端消息，可来自 JSON 文本帧或 TLV 二进制帧
pub enum ClientMessage {
    /// JSON 文本帧解析结果 (向后兼容)
    Json(ClientMsg),
    /// 二进制手柄帧 (type=0x03)
    BinaryGamepad(GamepadStateBinary),
    /// Versioned six-axis snapshot (type=0x06)
    BinaryMotion(MotionSampleV1),
    /// Versioned DS4 touch snapshot (type=0x09)
    BinaryTouch(TouchSampleV1),
    /// 二进制输入帧 — move (type=0x02, sub=0x01)
    BinaryMove { x: i16, y: i16 },
    /// 二进制输入帧 — scroll (type=0x02, sub=0x02)
    BinaryScroll { x: i16, y: i16 },
    /// 心跳帧 (type=0xFF)
    Heartbeat,
}

impl ClientMessage {
    /// 从 JSON 文本帧解析
    pub fn from_text(text: &str) -> Option<Self> {
        serde_json::from_str::<ClientMsg>(text)
            .ok()
            .map(ClientMessage::Json)
    }

    /// 从 TLV 二进制帧解析
    pub fn from_binary(data: &[u8]) -> Option<Self> {
        let (frame, consumed) = TlvFrame::decode(data)?;
        if consumed != data.len() {
            return None;
        }
        match frame.frame_type {
            FRAME_GAMEPAD => {
                GamepadStateBinary::decode(&frame.payload).map(ClientMessage::BinaryGamepad)
            }
            FRAME_MOTION => MotionSampleV1::decode(&frame.payload).map(ClientMessage::BinaryMotion),
            FRAME_TOUCH => TouchSampleV1::decode(&frame.payload).map(ClientMessage::BinaryTouch),
            FRAME_INPUT => {
                if frame.payload.is_empty() {
                    return None;
                }
                match frame.payload[0] {
                    INPUT_SUB_MOVE => codec::decode_input_move(&frame.payload)
                        .map(|(x, y)| ClientMessage::BinaryMove { x, y }),
                    INPUT_SUB_SCROLL => codec::decode_input_scroll(&frame.payload)
                        .map(|(x, y)| ClientMessage::BinaryScroll { x, y }),
                    _ => None,
                }
            }
            FRAME_HEARTBEAT => Some(ClientMessage::Heartbeat),
            _ => None,
        }
    }
}
