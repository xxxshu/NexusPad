/// TLV (Type-Length-Value) 二进制帧编解码 + 高频消息二进制结构
///
/// 帧格式: [1B type][2B length (big-endian)][NB payload]

// ─── 帧类型常量 ──────────────────────────────────────────

pub const FRAME_CONTROL: u8 = 0x01;
pub const FRAME_INPUT: u8 = 0x02;
pub const FRAME_GAMEPAD: u8 = 0x03;
pub const FRAME_RUMBLE: u8 = 0x05;
pub const FRAME_MOTION: u8 = 0x06;
pub const FRAME_BLE_MOTION: u8 = 0x07;
pub const FRAME_BLE_FRAGMENT: u8 = 0x08;
pub const FRAME_TOUCH: u8 = 0x09;
pub const FRAME_BLE_TOUCH: u8 = 0x0A;
pub const FRAME_HEARTBEAT: u8 = 0xFF;

const BLE_FRAGMENT_HEADER_LEN: usize = 3;
const BLE_FRAGMENT_FLAG_START: u8 = 1 << 0;
const BLE_FRAGMENT_FLAG_END: u8 = 1 << 1;

pub const RUMBLE_VERSION: u8 = 0x01;
pub const MOTION_VERSION: u8 = 0x01;
pub const UDP_FAST_VERSION: u8 = 0x01;
pub const UDP_FAST_HEADER_LEN: usize = 32;
pub const UDP_FAST_MAGIC: [u8; 2] = *b"NP";
pub const TOUCH_VERSION: u8 = 0x01;
pub const TOUCH_FLAG_SLOT_1_ACTIVE: u8 = 1 << 0;
pub const TOUCH_FLAG_SLOT_2_ACTIVE: u8 = 1 << 1;
pub const TOUCH_FLAG_BUTTON_DOWN: u8 = 1 << 2;
pub const TOUCH_FLAG_FORCE_RELEASE: u8 = 1 << 3;
const TOUCH_FLAGS_MASK: u8 = TOUCH_FLAG_SLOT_1_ACTIVE
    | TOUCH_FLAG_SLOT_2_ACTIVE
    | TOUCH_FLAG_BUTTON_DOWN
    | TOUCH_FLAG_FORCE_RELEASE;
const DS4_TOUCH_MAX_X: u16 = 1919;
const DS4_TOUCH_MAX_Y: u16 = 942;

// ─── 输入帧子类型 ────────────────────────────────────────

pub const INPUT_SUB_MOVE: u8 = 0x01;
pub const INPUT_SUB_SCROLL: u8 = 0x02;

// ─── TLV 帧编解码 ───────────────────────────────────────

pub struct TlvFrame {
    pub frame_type: u8,
    pub payload: Vec<u8>,
}

impl TlvFrame {
    /// 编码为字节
    pub fn encode(&self) -> Vec<u8> {
        let len = self.payload.len();
        let mut buf = Vec::with_capacity(3 + len);
        buf.push(self.frame_type);
        buf.extend_from_slice(&(len as u16).to_be_bytes());
        buf.extend_from_slice(&self.payload);
        buf
    }

    /// 从字节解码，返回 (帧, 消耗字节数) 或 None
    pub fn decode(data: &[u8]) -> Option<(Self, usize)> {
        if data.len() < 3 {
            return None;
        }
        let frame_type = data[0];
        let len = u16::from_be_bytes([data[1], data[2]]) as usize;
        if data.len() < 3 + len {
            return None;
        }
        Some((
            Self {
                frame_type,
                payload: data[3..3 + len].to_vec(),
            },
            3 + len,
        ))
    }

    pub fn header(data: &[u8]) -> Option<(u8, usize, usize)> {
        if data.len() < 3 {
            return None;
        }
        let frame_type = data[0];
        let len = u16::from_be_bytes([data[1], data[2]]) as usize;
        if data.len() < 3 + len {
            return None;
        }
        Some((frame_type, len, 3 + len))
    }
}

pub fn encode_ble_fragments(
    payload: &[u8],
    max_record_len: usize,
    message_id: u8,
) -> Option<Vec<Vec<u8>>> {
    if payload.is_empty() || max_record_len <= BLE_FRAGMENT_HEADER_LEN {
        return None;
    }
    let chunk_len = max_record_len - BLE_FRAGMENT_HEADER_LEN;
    let mut records = Vec::new();
    for (index, chunk) in payload.chunks(chunk_len).enumerate() {
        let offset = index * chunk_len;
        let mut flags = 0;
        if offset == 0 {
            flags |= BLE_FRAGMENT_FLAG_START;
        }
        if offset + chunk.len() == payload.len() {
            flags |= BLE_FRAGMENT_FLAG_END;
        }
        let mut record = Vec::with_capacity(BLE_FRAGMENT_HEADER_LEN + chunk.len());
        record.extend_from_slice(&[FRAME_BLE_FRAGMENT, message_id, flags]);
        record.extend_from_slice(chunk);
        records.push(record);
    }
    Some(records)
}

// ─── 手柄帧二进制解码 ────────────────────────────────────

/// 手柄状态二进制结构 (type=0x03 payload)
///
/// 布局: [2B lx][2B ly][2B rx][2B ry][1B lt][1B rt][2B buttons][1B gyro_flag]
/// 可选扩展（v2，用于端到端延迟测量）: [8B 手机端 wall-clock micros 时间戳]
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct GamepadStateBinary {
    pub lx: i16,
    pub ly: i16,
    pub rx: i16,
    pub ry: i16,
    pub lt: u8,
    pub rt: u8,
    pub buttons: u16,
    pub gyro_flag: u8,
    /// 手机端打帧时间戳（wall-clock micros），仅 v2 帧（payload ≥ 21B）存在。
    pub sample_time_micros: Option<u64>,
}

impl GamepadStateBinary {
    /// 最小 payload 长度 (无陀螺仪、无时间戳)
    pub const MIN_LEN: usize = 13;

    /// 带时间戳的 payload 长度
    pub const TIMESTAMPED_LEN: usize = 21;

    /// 从 payload 字节解码（向后兼容：旧 13B 帧时间戳为 None）
    pub fn decode(payload: &[u8]) -> Option<Self> {
        if payload.len() < Self::MIN_LEN {
            return None;
        }
        let sample_time_micros = if payload.len() >= Self::TIMESTAMPED_LEN {
            Some(u64::from_be_bytes(payload[13..21].try_into().ok()?))
        } else {
            None
        };
        Some(Self {
            lx: i16::from_be_bytes([payload[0], payload[1]]),
            ly: i16::from_be_bytes([payload[2], payload[3]]),
            rx: i16::from_be_bytes([payload[4], payload[5]]),
            ry: i16::from_be_bytes([payload[6], payload[7]]),
            lt: payload[8],
            rt: payload[9],
            buttons: u16::from_be_bytes([payload[10], payload[11]]),
            gyro_flag: payload[12],
            sample_time_micros,
        })
    }

    /// 语义状态比较（排除时间戳）——用于「真实回报率」统计：
    /// 只有按键/摇杆/扳机状态真正变化才算一次回报。
    pub fn same_state(&self, other: &Self) -> bool {
        self.lx == other.lx
            && self.ly == other.ly
            && self.rx == other.rx
            && self.ry == other.ry
            && self.lt == other.lt
            && self.rt == other.rt
            && self.buttons == other.buttons
            && self.gyro_flag == other.gyro_flag
    }

    /// 转换为 f64 值，匹配现有 GamepadManager::update 签名
    pub fn to_f64(&self) -> (f64, f64, f64, f64, f64, f64, u32) {
        (
            self.lx as f64 / 32767.0,
            self.ly as f64 / 32767.0,
            self.rx as f64 / 32767.0,
            self.ry as f64 / 32767.0,
            self.lt as f64 / 255.0,
            self.rt as f64 / 255.0,
            self.buttons as u32,
        )
    }
}

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct TouchPointV1 {
    pub active: bool,
    pub tracking_id: u8,
    pub x: u16,
    pub y: u16,
}

impl TouchPointV1 {
    fn encode(self) -> Option<[u8; 4]> {
        if self.tracking_id > 0x7F || self.x > DS4_TOUCH_MAX_X || self.y > DS4_TOUCH_MAX_Y {
            return None;
        }
        Some([
            if self.active { 0 } else { 0x80 } | self.tracking_id,
            self.x as u8,
            ((self.y as u8 & 0x0F) << 4) | ((self.x >> 8) as u8 & 0x0F),
            (self.y >> 4) as u8,
        ])
    }

    fn decode(encoded: &[u8]) -> Option<Self> {
        if encoded.len() != 4 {
            return None;
        }
        let point = Self {
            active: encoded[0] & 0x80 == 0,
            tracking_id: encoded[0] & 0x7F,
            x: encoded[1] as u16 | ((encoded[2] as u16 & 0x0F) << 8),
            y: ((encoded[2] as u16 >> 4) & 0x0F) | ((encoded[3] as u16) << 4),
        };
        point.encode()?;
        Some(point)
    }
}

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct TouchSampleV1 {
    pub sequence: u32,
    pub sample_time_micros: u64,
    pub slots: [TouchPointV1; 2],
    pub touchpad_button_down: bool,
    pub force_release: bool,
}

impl TouchSampleV1 {
    pub const LEN: usize = 22;

    pub fn encode(self) -> Option<[u8; Self::LEN]> {
        let slot_1 = self.slots[0].encode()?;
        let slot_2 = self.slots[1].encode()?;
        let mut payload = [0u8; Self::LEN];
        payload[0] = TOUCH_VERSION;
        payload[1] = self.flags();
        payload[2..6].copy_from_slice(&self.sequence.to_be_bytes());
        payload[6..14].copy_from_slice(&self.sample_time_micros.to_be_bytes());
        payload[14..18].copy_from_slice(&slot_1);
        payload[18..22].copy_from_slice(&slot_2);
        Some(payload)
    }

    pub fn decode(payload: &[u8]) -> Option<Self> {
        if payload.len() != Self::LEN
            || payload[0] != TOUCH_VERSION
            || payload[1] & !TOUCH_FLAGS_MASK != 0
        {
            return None;
        }
        let slot_1 = TouchPointV1::decode(&payload[14..18])?;
        let slot_2 = TouchPointV1::decode(&payload[18..22])?;
        let flags = payload[1];
        if slot_1.active != (flags & TOUCH_FLAG_SLOT_1_ACTIVE != 0)
            || slot_2.active != (flags & TOUCH_FLAG_SLOT_2_ACTIVE != 0)
        {
            return None;
        }
        Some(Self {
            sequence: u32::from_be_bytes(payload[2..6].try_into().ok()?),
            sample_time_micros: u64::from_be_bytes(payload[6..14].try_into().ok()?),
            slots: if flags & TOUCH_FLAG_FORCE_RELEASE != 0 {
                [
                    TouchPointV1 {
                        active: false,
                        ..slot_1
                    },
                    TouchPointV1 {
                        active: false,
                        ..slot_2
                    },
                ]
            } else {
                [slot_1, slot_2]
            },
            touchpad_button_down: flags & TOUCH_FLAG_BUTTON_DOWN != 0
                && flags & TOUCH_FLAG_FORCE_RELEASE == 0,
            force_release: flags & TOUCH_FLAG_FORCE_RELEASE != 0,
        })
    }

    fn flags(self) -> u8 {
        (if self.slots[0].active {
            TOUCH_FLAG_SLOT_1_ACTIVE
        } else {
            0
        }) | (if self.slots[1].active {
            TOUCH_FLAG_SLOT_2_ACTIVE
        } else {
            0
        }) | (if self.touchpad_button_down {
            TOUCH_FLAG_BUTTON_DOWN
        } else {
            0
        }) | (if self.force_release {
            TOUCH_FLAG_FORCE_RELEASE
        } else {
            0
        })
    }
}

#[derive(Debug, Default)]
pub struct TouchSampleV1Decoder {
    latest_sequence: Option<u32>,
}

impl TouchSampleV1Decoder {
    pub fn decode(&mut self, payload: &[u8]) -> Option<TouchSampleV1> {
        let sample = TouchSampleV1::decode(payload)?;
        if let Some(latest) = self.latest_sequence {
            let delta = sample.sequence.wrapping_sub(latest);
            if delta == 0 || delta >= 0x8000_0000 {
                return None;
            }
        }
        self.latest_sequence = Some(sample.sequence);
        Some(sample)
    }
}

pub struct BleTouchRecordV1;

impl BleTouchRecordV1 {
    pub const LEN: usize = 15;

    pub fn encode(sample: TouchSampleV1) -> Option<[u8; Self::LEN]> {
        let payload = sample.encode()?;
        let mut record = [0u8; Self::LEN];
        record[0] = FRAME_BLE_TOUCH;
        record[1] = TOUCH_VERSION;
        record[2] = payload[1];
        record[3..5].copy_from_slice(&(sample.sequence as u16).to_be_bytes());
        record[5..7].copy_from_slice(&((sample.sample_time_micros / 1_000) as u16).to_be_bytes());
        record[7..11].copy_from_slice(&payload[14..18]);
        record[11..15].copy_from_slice(&payload[18..22]);
        Some(record)
    }
}

#[derive(Debug, Default)]
pub struct BleTouchRecordV1Decoder {
    latest_sequence_low: Option<u16>,
    extended_sequence: u32,
    latest_time_millis_low: Option<u16>,
    extended_time_millis: u64,
}

impl BleTouchRecordV1Decoder {
    pub fn decode(&mut self, record: &[u8]) -> Option<TouchSampleV1> {
        if record.len() != BleTouchRecordV1::LEN
            || record[0] != FRAME_BLE_TOUCH
            || record[1] != TOUCH_VERSION
        {
            return None;
        }
        let flags = record[2];
        let mut standard = [0u8; TouchSampleV1::LEN];
        standard[0] = TOUCH_VERSION;
        standard[1] = flags;
        standard[14..18].copy_from_slice(&record[7..11]);
        standard[18..22].copy_from_slice(&record[11..15]);

        let sequence_low = u16::from_be_bytes([record[3], record[4]]);
        let next_sequence = match self.latest_sequence_low {
            None => sequence_low as u32,
            Some(latest) => {
                let delta = sequence_low.wrapping_sub(latest);
                if delta == 0 || delta >= 0x8000 {
                    return None;
                }
                self.extended_sequence.wrapping_add(delta as u32)
            }
        };
        let time_low = u16::from_be_bytes([record[5], record[6]]);
        let next_time_millis = match self.latest_time_millis_low {
            None => time_low as u64,
            Some(latest) => {
                let delta = time_low.wrapping_sub(latest);
                if delta >= 0x8000 {
                    return None;
                }
                self.extended_time_millis.wrapping_add(delta as u64)
            }
        };
        standard[2..6].copy_from_slice(&next_sequence.to_be_bytes());
        standard[6..14].copy_from_slice(&(next_time_millis * 1_000).to_be_bytes());
        let sample = TouchSampleV1::decode(&standard)?;

        self.latest_sequence_low = Some(sequence_low);
        self.extended_sequence = next_sequence;
        self.latest_time_millis_low = Some(time_low);
        self.extended_time_millis = next_time_millis;
        Some(sample)
    }
}

/// Versioned six-axis snapshot (type=0x06 payload).
///
/// All integers are big-endian. Gyroscope values use 4096 counts/(rad/s),
/// acceleration uses 256 counts/(m/s^2), and the timestamp is phone monotonic
/// time in microseconds.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct MotionSampleV1 {
    pub flags: u8,
    pub sequence: u32,
    pub sample_time_micros: u64,
    pub gyro: [f32; 3],
    pub acceleration: [f32; 3],
    pub calibration: u8,
    pub precision: u8,
}

impl MotionSampleV1 {
    pub const LEN: usize = 28;
    pub const GYRO_SCALE: f32 = 4096.0;
    pub const ACCELERATION_SCALE: f32 = 256.0;

    fn decode_fixed(bytes: [u8; 2], scale: f32) -> f32 {
        i16::from_be_bytes(bytes) as f32 / scale
    }

    pub fn decode(payload: &[u8]) -> Option<Self> {
        if payload.len() != Self::LEN || payload[0] != MOTION_VERSION {
            return None;
        }
        Some(Self {
            flags: payload[1],
            sequence: u32::from_be_bytes(payload[2..6].try_into().ok()?),
            sample_time_micros: u64::from_be_bytes(payload[6..14].try_into().ok()?),
            gyro: [
                Self::decode_fixed([payload[14], payload[15]], Self::GYRO_SCALE),
                Self::decode_fixed([payload[16], payload[17]], Self::GYRO_SCALE),
                Self::decode_fixed([payload[18], payload[19]], Self::GYRO_SCALE),
            ],
            acceleration: [
                Self::decode_fixed([payload[20], payload[21]], Self::ACCELERATION_SCALE),
                Self::decode_fixed([payload[22], payload[23]], Self::ACCELERATION_SCALE),
                Self::decode_fixed([payload[24], payload[25]], Self::ACCELERATION_SCALE),
            ],
            calibration: payload[26],
            precision: payload[27],
        })
    }
}

/// Stateful decoder for the 18-byte BLE MotionRecordV1 wire format.
#[derive(Debug, Default)]
pub struct BleMotionRecordV1Decoder {
    latest_sequence_low: Option<u16>,
    extended_sequence: u32,
    latest_time_millis_low: Option<u16>,
    extended_time_millis: u64,
}

impl BleMotionRecordV1Decoder {
    pub const LEN: usize = 18;

    pub fn decode(&mut self, record: &[u8]) -> Option<MotionSampleV1> {
        if record.len() != Self::LEN || record[0] != FRAME_BLE_MOTION || record[1] & 0xe0 != 0 {
            return None;
        }

        let sequence_low = u16::from_be_bytes([record[2], record[3]]);
        let next_sequence = match self.latest_sequence_low {
            None => sequence_low as u32,
            Some(latest) => {
                let delta = sequence_low.wrapping_sub(latest);
                if delta == 0 || delta >= 0x8000 {
                    return None;
                }
                self.extended_sequence.wrapping_add(delta as u32)
            }
        };

        let time_millis_low = u16::from_be_bytes([record[4], record[5]]);
        let next_time_millis = match self.latest_time_millis_low {
            None => time_millis_low as u64,
            Some(latest) => self
                .extended_time_millis
                .wrapping_add(time_millis_low.wrapping_sub(latest) as u64),
        };

        self.latest_sequence_low = Some(sequence_low);
        self.extended_sequence = next_sequence;
        self.latest_time_millis_low = Some(time_millis_low);
        self.extended_time_millis = next_time_millis;

        let compact_flags = record[1];
        Some(MotionSampleV1 {
            flags: 0x01 | if compact_flags & 0x01 != 0 { 0x02 } else { 0 },
            sequence: next_sequence,
            sample_time_micros: next_time_millis * 1_000,
            gyro: [
                MotionSampleV1::decode_fixed([record[6], record[7]], MotionSampleV1::GYRO_SCALE),
                MotionSampleV1::decode_fixed([record[8], record[9]], MotionSampleV1::GYRO_SCALE),
                MotionSampleV1::decode_fixed([record[10], record[11]], MotionSampleV1::GYRO_SCALE),
            ],
            acceleration: [
                MotionSampleV1::decode_fixed(
                    [record[12], record[13]],
                    MotionSampleV1::ACCELERATION_SCALE,
                ),
                MotionSampleV1::decode_fixed(
                    [record[14], record[15]],
                    MotionSampleV1::ACCELERATION_SCALE,
                ),
                MotionSampleV1::decode_fixed(
                    [record[16], record[17]],
                    MotionSampleV1::ACCELERATION_SCALE,
                ),
            ],
            calibration: (compact_flags >> 1) & 0x03,
            precision: (compact_flags >> 3) & 0x03,
        })
    }
}

#[derive(Debug, Default)]
pub struct BleFragmentV1Decoder {
    message_id: Option<u8>,
    payload: Vec<u8>,
}

impl BleFragmentV1Decoder {
    const HEADER_LEN: usize = 3;
    const MAX_MESSAGE_LEN: usize = 4_096;
    const FLAG_START: u8 = 1 << 0;
    const FLAG_END: u8 = 1 << 1;

    /// Returns `Some(None)` while a valid message is incomplete.
    pub fn push(&mut self, record: &[u8]) -> Option<Option<Vec<u8>>> {
        if record.len() <= Self::HEADER_LEN
            || record[0] != FRAME_BLE_FRAGMENT
            || record[2] & !(Self::FLAG_START | Self::FLAG_END) != 0
        {
            self.reset();
            return None;
        }

        let message_id = record[1];
        let flags = record[2];
        if flags & Self::FLAG_START != 0 {
            self.payload.clear();
            self.message_id = Some(message_id);
        } else if self.message_id != Some(message_id) {
            self.reset();
            return None;
        }

        if self.payload.len() + record.len() - Self::HEADER_LEN > Self::MAX_MESSAGE_LEN {
            self.reset();
            return None;
        }
        self.payload.extend_from_slice(&record[Self::HEADER_LEN..]);

        if flags & Self::FLAG_END == 0 {
            return Some(None);
        }
        let payload = std::mem::take(&mut self.payload);
        self.message_id = None;
        Some(Some(payload))
    }

    pub fn reset(&mut self) {
        self.message_id = None;
        self.payload.clear();
    }
}

/// Session-bound UDP envelope for one or more complete TLV snapshots.
pub struct UdpFastPacketV1<'a> {
    pub flags: u8,
    pub token: [u8; 16],
    pub sequence: u32,
    pub sample_time_micros: u64,
    pub frames: &'a [u8],
}

impl<'a> UdpFastPacketV1<'a> {
    pub fn decode(datagram: &'a [u8]) -> Option<Self> {
        if datagram.len() <= UDP_FAST_HEADER_LEN
            || datagram[0..2] != UDP_FAST_MAGIC
            || datagram[2] != UDP_FAST_VERSION
        {
            return None;
        }
        Some(Self {
            flags: datagram[3],
            token: datagram[4..20].try_into().ok()?,
            sequence: u32::from_be_bytes(datagram[20..24].try_into().ok()?),
            sample_time_micros: u64::from_be_bytes(datagram[24..32].try_into().ok()?),
            frames: &datagram[UDP_FAST_HEADER_LEN..],
        })
    }

    #[cfg(test)]
    fn encode(&self) -> Vec<u8> {
        let mut datagram = Vec::with_capacity(UDP_FAST_HEADER_LEN + self.frames.len());
        datagram.extend_from_slice(&UDP_FAST_MAGIC);
        datagram.push(UDP_FAST_VERSION);
        datagram.push(self.flags);
        datagram.extend_from_slice(&self.token);
        datagram.extend_from_slice(&self.sequence.to_be_bytes());
        datagram.extend_from_slice(&self.sample_time_micros.to_be_bytes());
        datagram.extend_from_slice(self.frames);
        datagram
    }
}

/// Game-rumble payload (type=0x05).
///
/// Layout: [version][large motor][small motor][lease ms][sequence]
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct RumblePayload {
    pub large_motor: u8,
    pub small_motor: u8,
    pub lease_ms: u8,
    pub sequence: u8,
}

impl RumblePayload {
    #[cfg(test)]
    pub const LEN: usize = 5;

    pub fn encode(self) -> Vec<u8> {
        vec![
            RUMBLE_VERSION,
            self.large_motor,
            self.small_motor,
            self.lease_ms,
            self.sequence,
        ]
    }

    #[cfg(test)]
    pub fn decode(payload: &[u8]) -> Option<Self> {
        if payload.len() != Self::LEN || payload[0] != RUMBLE_VERSION {
            return None;
        }
        Some(Self {
            large_motor: payload[1],
            small_motor: payload[2],
            lease_ms: payload[3],
            sequence: payload[4],
        })
    }
}

// ─── 输入帧二进制解码 ────────────────────────────────────

/// 从输入帧 payload 解码 move 事件
pub fn decode_input_move(payload: &[u8]) -> Option<(i16, i16)> {
    if payload.len() < 5 || payload[0] != INPUT_SUB_MOVE {
        return None;
    }
    Some((
        i16::from_be_bytes([payload[1], payload[2]]),
        i16::from_be_bytes([payload[3], payload[4]]),
    ))
}

/// 从输入帧 payload 解码 scroll 事件
pub fn decode_input_scroll(payload: &[u8]) -> Option<(i16, i16)> {
    if payload.len() < 5 || payload[0] != INPUT_SUB_SCROLL {
        return None;
    }
    Some((
        i16::from_be_bytes([payload[1], payload[2]]),
        i16::from_be_bytes([payload[3], payload[4]]),
    ))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn rumble_payload_round_trips_inside_tlv() {
        let payload = RumblePayload {
            large_motor: 97,
            small_motor: 178,
            lease_ms: 150,
            sequence: 254,
        };
        let frame = TlvFrame {
            frame_type: FRAME_RUMBLE,
            payload: payload.encode(),
        };
        let encoded = frame.encode();
        let (decoded, consumed) = TlvFrame::decode(&encoded).expect("complete TLV");
        assert_eq!(consumed, encoded.len());
        assert_eq!(decoded.frame_type, FRAME_RUMBLE);
        assert_eq!(RumblePayload::decode(&decoded.payload), Some(payload));
    }

    #[test]
    fn rumble_payload_rejects_wrong_version_or_length() {
        assert!(RumblePayload::decode(&[2, 1, 2, 3, 4]).is_none());
        assert!(RumblePayload::decode(&[1, 1, 2, 3]).is_none());
    }

    #[test]
    fn legacy_gamepad_golden_vector_remains_stable() {
        let bytes = [
            0x03, 0x00, 0x0d, 0x80, 0x01, 0xc0, 0x01, 0x3f, 0xff, 0x7f, 0xff, 0x3f, 0xbf, 0xa5,
            0x5a, 0x00,
        ];
        let (frame, consumed) = TlvFrame::decode(&bytes).expect("golden gamepad frame");
        assert_eq!(consumed, bytes.len());
        assert_eq!(frame.frame_type, FRAME_GAMEPAD);
        let state = GamepadStateBinary::decode(&frame.payload).expect("gamepad payload");
        assert_eq!(state.lx, -32767);
        assert_eq!(state.ly, -16383);
        assert_eq!(state.rx, 16383);
        assert_eq!(state.ry, 32767);
        assert_eq!(state.buttons, 0xa55a);
        assert_eq!(state.gyro_flag, 0);
    }

    fn touch_golden_sample() -> TouchSampleV1 {
        TouchSampleV1 {
            sequence: 0x0102_0304,
            sample_time_micros: 0x0102_0304_0506_0708,
            slots: [
                TouchPointV1 {
                    active: true,
                    tracking_id: 0x2A,
                    x: 0x6AB,
                    y: 0x2CD,
                },
                TouchPointV1 {
                    active: true,
                    tracking_id: 0x7F,
                    x: 1919,
                    y: 942,
                },
            ],
            touchpad_button_down: true,
            force_release: false,
        }
    }

    #[test]
    fn touch_v1_matches_standard_and_ble_golden_vectors() {
        let sample = touch_golden_sample();
        let payload = sample.encode().expect("valid touch sample");
        let tlv = TlvFrame {
            frame_type: FRAME_TOUCH,
            payload: payload.to_vec(),
        }
        .encode();
        assert_eq!(
            tlv,
            [
                0x09, 0x00, 0x16, 0x01, 0x07, 0x01, 0x02, 0x03, 0x04, 0x01, 0x02, 0x03, 0x04, 0x05,
                0x06, 0x07, 0x08, 0x2A, 0xAB, 0xD6, 0x2C, 0x7F, 0x7F, 0xE7, 0x3A,
            ]
        );
        assert_eq!(TouchSampleV1::decode(&payload), Some(sample));

        let ble = BleTouchRecordV1::encode(sample).expect("valid BLE touch sample");
        assert_eq!(
            ble,
            [
                0x0A, 0x01, 0x07, 0x03, 0x04, 0x72, 0x2E, 0x2A, 0xAB, 0xD6, 0x2C, 0x7F, 0x7F, 0xE7,
                0x3A,
            ]
        );
        let decoded = BleTouchRecordV1Decoder::default()
            .decode(&ble)
            .expect("BLE golden touch");
        assert_eq!(decoded.sequence, 0x0304);
        assert_eq!(decoded.sample_time_micros, 0x722E * 1_000);
        assert_eq!(decoded.slots, sample.slots);
        assert!(decoded.touchpad_button_down);
    }

    #[test]
    fn touch_v1_rejects_malformed_frames_without_partial_acceptance() {
        let payload = touch_golden_sample().encode().unwrap();
        assert!(TouchSampleV1::decode(&payload[..21]).is_none());

        let mut bad = payload;
        bad[0] = 2;
        assert!(TouchSampleV1::decode(&bad).is_none());
        bad = payload;
        bad[1] |= 0x10;
        assert!(TouchSampleV1::decode(&bad).is_none());
        bad = payload;
        bad[1] &= !TOUCH_FLAG_SLOT_1_ACTIVE;
        assert!(TouchSampleV1::decode(&bad).is_none());
        bad = payload;
        bad[14] |= 0x80;
        assert!(TouchSampleV1::decode(&bad).is_none());
        bad = payload;
        bad[15..18].copy_from_slice(&[0x80, 0x07, 0x00]);
        assert!(TouchSampleV1::decode(&bad).is_none());
        bad = payload;
        bad[19..22].copy_from_slice(&[0x00, 0xF0, 0x3A]);
        assert!(TouchSampleV1::decode(&bad).is_none());
    }

    #[test]
    fn touch_v1_sequence_guards_accept_wrap_and_reject_old_samples() {
        let mut decoder = TouchSampleV1Decoder::default();
        let mut sample = touch_golden_sample();
        sample.sequence = u32::MAX;
        assert!(decoder.decode(&sample.encode().unwrap()).is_some());
        assert!(decoder.decode(&sample.encode().unwrap()).is_none());
        sample.sequence = 0;
        assert!(decoder.decode(&sample.encode().unwrap()).is_some());
        sample.sequence = u32::MAX;
        assert!(decoder.decode(&sample.encode().unwrap()).is_none());
    }

    #[test]
    fn touch_force_release_is_structurally_validated_then_normalized() {
        let mut sample = touch_golden_sample();
        sample.force_release = true;
        let decoded = TouchSampleV1::decode(&sample.encode().unwrap()).unwrap();
        assert!(decoded.force_release);
        assert!(!decoded.touchpad_button_down);
        assert!(!decoded.slots[0].active);
        assert!(!decoded.slots[1].active);
        assert_eq!(decoded.slots[0].tracking_id, sample.slots[0].tracking_id);
    }

    #[test]
    fn ble_touch_extends_wraps_and_rejects_duplicate_or_backward_records() {
        let mut decoder = BleTouchRecordV1Decoder::default();
        let mut sample = touch_golden_sample();
        sample.sequence = 0xFFFF;
        sample.sample_time_micros = 0xFFFF * 1_000;
        assert_eq!(
            decoder
                .decode(&BleTouchRecordV1::encode(sample).unwrap())
                .unwrap()
                .sequence,
            0xFFFF
        );
        assert!(decoder
            .decode(&BleTouchRecordV1::encode(sample).unwrap())
            .is_none());
        sample.sequence = 0;
        sample.sample_time_micros = 0x1_0000 * 1_000;
        let wrapped = decoder
            .decode(&BleTouchRecordV1::encode(sample).unwrap())
            .unwrap();
        assert_eq!(wrapped.sequence, 0x1_0000);
        assert_eq!(wrapped.sample_time_micros, 0x1_0000 * 1_000);
        sample.sequence = 1;
        sample.sample_time_micros = 0xFFFF * 1_000;
        assert!(decoder
            .decode(&BleTouchRecordV1::encode(sample).unwrap())
            .is_none());
        sample.sequence = 0xFFFF;
        assert!(decoder
            .decode(&BleTouchRecordV1::encode(sample).unwrap())
            .is_none());
    }

    #[test]
    fn motion_v1_golden_vector_decodes() {
        let bytes = [
            0x06, 0x00, 0x1c, 0x01, 0x03, 0x01, 0x02, 0x03, 0x04, 0x01, 0x02, 0x03, 0x04, 0x05,
            0x06, 0x07, 0x08, 0x10, 0x00, 0xf8, 0x00, 0x04, 0x00, 0x09, 0xd0, 0xfc, 0x00, 0x00,
            0x80, 0x02, 0x01,
        ];
        let (frame, consumed) = TlvFrame::decode(&bytes).expect("golden motion frame");
        assert_eq!(consumed, bytes.len());
        assert_eq!(frame.frame_type, FRAME_MOTION);
        let motion = MotionSampleV1::decode(&frame.payload).expect("motion payload");
        assert_eq!(motion.sequence, 0x0102_0304);
        assert_eq!(motion.sample_time_micros, 0x0102_0304_0506_0708);
        assert_eq!(motion.gyro, [1.0, -0.5, 0.25]);
        assert_eq!(motion.acceleration, [9.8125, -4.0, 0.5]);
        assert_eq!(motion.calibration, 2);
        assert_eq!(motion.precision, 1);
    }

    #[test]
    fn ble_motion_v1_golden_vector_decodes_and_extends_wraps() {
        let golden = [
            0x07, 0x0d, 0x03, 0x04, 0x72, 0x2e, 0x10, 0x00, 0xf8, 0x00, 0x04, 0x00, 0x09, 0xd0,
            0xfc, 0x00, 0x00, 0x80,
        ];
        let mut decoder = BleMotionRecordV1Decoder::default();
        let motion = decoder.decode(&golden).expect("BLE motion record");
        assert_eq!(motion.sequence, 0x0304);
        assert_eq!(motion.sample_time_micros, 0x722e * 1_000);
        assert_eq!(motion.gyro, [1.0, -0.5, 0.25]);
        assert_eq!(motion.acceleration, [9.8125, -4.0, 0.5]);
        assert_eq!(motion.calibration, 2);
        assert_eq!(motion.precision, 1);

        let mut wrap_decoder = BleMotionRecordV1Decoder::default();
        let mut before_wrap = golden;
        before_wrap[2..4].copy_from_slice(&u16::MAX.to_be_bytes());
        before_wrap[4..6].copy_from_slice(&u16::MAX.to_be_bytes());
        assert!(wrap_decoder.decode(&before_wrap).is_some());
        let mut after_wrap = golden;
        after_wrap[2..4].copy_from_slice(&0u16.to_be_bytes());
        after_wrap[4..6].copy_from_slice(&0u16.to_be_bytes());
        let wrapped = wrap_decoder
            .decode(&after_wrap)
            .expect("wrapped BLE record");
        assert_eq!(wrapped.sequence, 65_536);
        assert_eq!(wrapped.sample_time_micros, 65_536_000);
        assert!(wrap_decoder.decode(&before_wrap).is_none());
    }

    #[test]
    fn ble_fragment_v1_reassembles_control_payload_and_rejects_wrong_id() {
        let records = [
            vec![0x08, 0x2a, 0x01, 0, 1, 2, 3, 4],
            vec![0x08, 0x2a, 0x00, 5, 6, 7, 8, 9],
            vec![0x08, 0x2a, 0x00, 10, 11, 12, 13, 14],
            vec![0x08, 0x2a, 0x02, 15, 16, 17, 18, 19],
        ];
        let mut decoder = BleFragmentV1Decoder::default();
        for record in &records[..3] {
            assert_eq!(decoder.push(record), Some(None));
        }
        assert_eq!(decoder.push(&records[3]), Some(Some((0..20).collect())));

        assert_eq!(decoder.push(&records[0]), Some(None));
        let wrong_id = [0x08, 0x2b, 0x02, 5];
        assert_eq!(decoder.push(&wrong_id), None);
    }

    #[test]
    fn ble_fragment_v1_encoder_stays_within_default_att_payload() {
        let payload: Vec<u8> = (0..90).collect();
        let records = encode_ble_fragments(&payload, 20, 0x31).expect("fragments");
        assert!(records.len() > 1);
        assert!(records.iter().all(|record| record.len() <= 20));

        let mut decoder = BleFragmentV1Decoder::default();
        let mut complete = None;
        for record in records {
            if let Some(Some(value)) = decoder.push(&record) {
                complete = Some(value);
            }
        }
        assert_eq!(complete, Some(payload));
    }

    #[test]
    fn udp_fast_v1_golden_vector_round_trips() {
        let frames = [0x03, 0x00, 0x01, 0x7f, 0x06, 0x00, 0x01, 0x55];
        let packet = UdpFastPacketV1 {
            flags: 3,
            token: [
                0x00, 0x11, 0x22, 0x33, 0x44, 0x55, 0x66, 0x77, 0x88, 0x99, 0xaa, 0xbb, 0xcc, 0xdd,
                0xee, 0xff,
            ],
            sequence: 0x0102_0304,
            sample_time_micros: 0x0102_0304_0506_0708,
            frames: &frames,
        };
        let encoded = packet.encode();
        assert_eq!(&encoded[..4], &[0x4e, 0x50, 0x01, 0x03]);
        assert_eq!(&encoded[20..24], &[1, 2, 3, 4]);
        let decoded = UdpFastPacketV1::decode(&encoded).expect("UDP fast packet");
        assert_eq!(decoded.token, packet.token);
        assert_eq!(decoded.sequence, packet.sequence);
        assert_eq!(decoded.sample_time_micros, packet.sample_time_micros);
        assert_eq!(decoded.frames, frames);
    }

    #[test]
    fn udp_fast_v1_rejects_empty_or_wrong_version_datagrams() {
        let mut header = [0u8; UDP_FAST_HEADER_LEN];
        header[0..2].copy_from_slice(&UDP_FAST_MAGIC);
        header[2] = UDP_FAST_VERSION;
        assert!(UdpFastPacketV1::decode(&header).is_none());
        let mut with_payload = header.to_vec();
        with_payload.push(0);
        with_payload[2] = 2;
        assert!(UdpFastPacketV1::decode(&with_payload).is_none());
    }
}
