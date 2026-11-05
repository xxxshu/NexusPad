#![cfg(target_os = "windows")]

use std::ffi::c_void;

use crate::codec::MotionSampleV1;

pub type ClientHandle = *mut c_void;
pub type TargetHandle = *mut c_void;
pub type VigemError = u32;

pub const VIGEM_ERROR_NONE: VigemError = 0x2000_0000;
pub const VIGEM_ERROR_TIMED_OUT: VigemError = 0xE000_0018;

#[repr(C)]
#[derive(Clone, Copy, Default)]
pub struct XusbReport {
    pub buttons: u16,
    pub left_trigger: u8,
    pub right_trigger: u8,
    pub thumb_lx: i16,
    pub thumb_ly: i16,
    pub thumb_rx: i16,
    pub thumb_ry: i16,
}

#[repr(C)]
#[derive(Clone, Copy)]
pub struct Ds4Report {
    pub thumb_lx: u8,
    pub thumb_ly: u8,
    pub thumb_rx: u8,
    pub thumb_ry: u8,
    pub buttons: u16,
    pub special: u8,
    pub trigger_l: u8,
    pub trigger_r: u8,
}

impl Default for Ds4Report {
    fn default() -> Self {
        Self {
            thumb_lx: 0x80,
            thumb_ly: 0x80,
            thumb_rx: 0x80,
            thumb_ry: 0x80,
            buttons: 0x08,
            special: 0,
            trigger_l: 0,
            trigger_r: 0,
        }
    }
}

pub const DS4_TOUCH_MAX_X: u16 = 1919;
pub const DS4_TOUCH_MAX_Y: u16 = 942;
const DS4_TOUCH_INACTIVE: u8 = 0x80;
const DS4_TOUCH_TRACKING_MASK: u8 = 0x7F;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct Ds4TouchPoint {
    pub active: bool,
    pub tracking_id: u8,
    pub x: u16,
    pub y: u16,
}

impl Default for Ds4TouchPoint {
    fn default() -> Self {
        Self {
            active: false,
            tracking_id: 0,
            x: 0,
            y: 0,
        }
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Ds4TouchPointError {
    TrackingIdOutOfRange(u8),
    XOutOfRange(u16),
    YOutOfRange(u16),
}

pub fn encode_ds4_touch_point(point: Ds4TouchPoint) -> Result<[u8; 4], Ds4TouchPointError> {
    if point.tracking_id > DS4_TOUCH_TRACKING_MASK {
        return Err(Ds4TouchPointError::TrackingIdOutOfRange(point.tracking_id));
    }
    if point.x > DS4_TOUCH_MAX_X {
        return Err(Ds4TouchPointError::XOutOfRange(point.x));
    }
    if point.y > DS4_TOUCH_MAX_Y {
        return Err(Ds4TouchPointError::YOutOfRange(point.y));
    }

    Ok([
        if point.active { 0 } else { DS4_TOUCH_INACTIVE } | point.tracking_id,
        point.x as u8,
        ((point.y as u8 & 0x0F) << 4) | ((point.x >> 8) as u8 & 0x0F),
        (point.y >> 4) as u8,
    ])
}

pub fn decode_ds4_touch_point(encoded: [u8; 4]) -> Result<Ds4TouchPoint, Ds4TouchPointError> {
    let point = Ds4TouchPoint {
        active: encoded[0] & DS4_TOUCH_INACTIVE == 0,
        tracking_id: encoded[0] & DS4_TOUCH_TRACKING_MASK,
        x: encoded[1] as u16 | ((encoded[2] as u16 & 0x0F) << 8),
        y: ((encoded[2] as u16 >> 4) & 0x0F) | ((encoded[3] as u16) << 4),
    };
    encode_ds4_touch_point(point)?;
    Ok(point)
}

#[repr(C, packed)]
#[derive(Clone, Copy)]
pub struct Ds4Touch {
    pub packet_counter: u8,
    pub is_up_tracking_num_1: u8,
    pub touch_data_1: [u8; 3],
    pub is_up_tracking_num_2: u8,
    pub touch_data_2: [u8; 3],
}

impl Default for Ds4Touch {
    fn default() -> Self {
        Self::from_points(0, [Ds4TouchPoint::default(); 2])
            .expect("default DS4 touch points are valid")
    }
}

impl Ds4Touch {
    pub fn from_points(
        packet_counter: u8,
        points: [Ds4TouchPoint; 2],
    ) -> Result<Self, Ds4TouchPointError> {
        let first = encode_ds4_touch_point(points[0])?;
        let second = encode_ds4_touch_point(points[1])?;
        Ok(Self {
            packet_counter,
            is_up_tracking_num_1: first[0],
            touch_data_1: [first[1], first[2], first[3]],
            is_up_tracking_num_2: second[0],
            touch_data_2: [second[1], second[2], second[3]],
        })
    }

    pub fn points(self) -> Result<[Ds4TouchPoint; 2], Ds4TouchPointError> {
        Ok([
            decode_ds4_touch_point([
                self.is_up_tracking_num_1,
                self.touch_data_1[0],
                self.touch_data_1[1],
                self.touch_data_1[2],
            ])?,
            decode_ds4_touch_point([
                self.is_up_tracking_num_2,
                self.touch_data_2[0],
                self.touch_data_2[1],
                self.touch_data_2[2],
            ])?,
        ])
    }
}

#[derive(Clone, Copy)]
pub struct Ds4TouchHistory {
    slots: [Ds4TouchPoint; 2],
    reports: [Ds4Touch; 3],
    report_count: u8,
    next_tracking_id: u8,
    next_packet_counter: u8,
    touchpad_button_down: bool,
}

impl Default for Ds4TouchHistory {
    fn default() -> Self {
        Self {
            slots: [Ds4TouchPoint::default(); 2],
            reports: [Ds4Touch::default(); 3],
            report_count: 0,
            next_tracking_id: 0,
            next_packet_counter: 0,
            touchpad_button_down: false,
        }
    }
}

impl Ds4TouchHistory {
    pub fn slots(&self) -> [Ds4TouchPoint; 2] {
        self.slots
    }

    pub fn press(&mut self, slot: usize, x: u16, y: u16) -> Result<u8, Ds4TouchPointError> {
        let tracking_id = if self.slots[slot].active {
            self.slots[slot].tracking_id
        } else {
            let tracking_id = self.allocate_tracking_id();
            self.slots[slot].tracking_id = tracking_id;
            tracking_id
        };
        self.set_position(slot, x, y)?;
        self.slots[slot].active = true;
        Ok(tracking_id)
    }

    pub fn move_slot(&mut self, slot: usize, x: u16, y: u16) -> Result<(), Ds4TouchPointError> {
        self.set_position(slot, x, y)
    }

    pub fn release(&mut self, slot: usize) {
        self.slots[slot].active = false;
    }

    pub fn force_release(&mut self) {
        self.slots[0].active = false;
        self.slots[1].active = false;
        self.touchpad_button_down = false;
    }

    pub fn set_touchpad_button(&mut self, down: bool) {
        self.touchpad_button_down = down;
    }

    pub fn replace_snapshot(
        &mut self,
        slots: [Ds4TouchPoint; 2],
        touchpad_button_down: bool,
    ) -> Result<Ds4Touch, Ds4TouchPointError> {
        encode_ds4_touch_point(slots[0])?;
        encode_ds4_touch_point(slots[1])?;
        self.slots = slots;
        self.touchpad_button_down = touchpad_button_down;
        self.push_sample()
    }

    pub fn needs_release(&self) -> bool {
        self.touchpad_button_down || self.slots.iter().any(|slot| slot.active)
    }

    pub fn push_sample(&mut self) -> Result<Ds4Touch, Ds4TouchPointError> {
        let report = Ds4Touch::from_points(self.next_packet_counter, self.slots)?;
        self.next_packet_counter = self.next_packet_counter.wrapping_add(1);
        self.reports[2] = self.reports[1];
        self.reports[1] = self.reports[0];
        self.reports[0] = report;
        self.report_count = (self.report_count + 1).min(3);
        Ok(report)
    }

    pub fn apply_to_report(&self, report: &mut Ds4ReportEx) {
        report.touch_packet_count = self.report_count;
        report.current_touch = self.reports[0];
        report.previous_touch = [self.reports[1], self.reports[2]];
        report.special = merge_ds4_special(report.special, self.touchpad_button_down);
    }

    #[cfg(test)]
    fn set_next_tracking_id(&mut self, tracking_id: u8) {
        self.next_tracking_id = tracking_id & DS4_TOUCH_TRACKING_MASK;
    }

    #[cfg(test)]
    fn set_next_packet_counter(&mut self, packet_counter: u8) {
        self.next_packet_counter = packet_counter;
    }

    fn set_position(&mut self, slot: usize, x: u16, y: u16) -> Result<(), Ds4TouchPointError> {
        let candidate = Ds4TouchPoint {
            x,
            y,
            ..self.slots[slot]
        };
        encode_ds4_touch_point(candidate)?;
        self.slots[slot] = candidate;
        Ok(())
    }

    fn allocate_tracking_id(&mut self) -> u8 {
        for _ in 0..=DS4_TOUCH_TRACKING_MASK {
            let candidate = self.next_tracking_id;
            self.next_tracking_id = self.next_tracking_id.wrapping_add(1) & DS4_TOUCH_TRACKING_MASK;
            if !self
                .slots
                .iter()
                .any(|slot| slot.active && slot.tracking_id == candidate)
            {
                return candidate;
            }
        }
        unreachable!("two active DS4 slots cannot exhaust 128 tracking ids")
    }
}

pub fn merge_ds4_special(base: u8, touchpad_button_down: bool) -> u8 {
    if touchpad_button_down {
        base | 0x02
    } else {
        base & !0x02
    }
}

/// Packed DS4 v1 full input report, matching vendored ViGEm `DS4_REPORT_EX`.
#[repr(C, packed)]
#[derive(Clone, Copy)]
pub struct Ds4ReportEx {
    pub thumb_lx: u8,
    pub thumb_ly: u8,
    pub thumb_rx: u8,
    pub thumb_ry: u8,
    pub buttons: u16,
    pub special: u8,
    pub trigger_l: u8,
    pub trigger_r: u8,
    pub timestamp: u16,
    pub battery_level: u8,
    pub gyro_x: i16,
    pub gyro_y: i16,
    pub gyro_z: i16,
    pub accel_x: i16,
    pub accel_y: i16,
    pub accel_z: i16,
    pub unknown_1: [u8; 5],
    pub battery_level_special: u8,
    pub unknown_2: [u8; 2],
    pub touch_packet_count: u8,
    pub current_touch: Ds4Touch,
    pub previous_touch: [Ds4Touch; 2],
    pub report_buffer_tail: [u8; 3],
}

impl Default for Ds4ReportEx {
    fn default() -> Self {
        Self {
            thumb_lx: 0x80,
            thumb_ly: 0x80,
            thumb_rx: 0x80,
            thumb_ry: 0x80,
            buttons: 0x08,
            special: 0,
            trigger_l: 0,
            trigger_r: 0,
            timestamp: 0,
            battery_level: 0,
            gyro_x: 0,
            gyro_y: 0,
            gyro_z: 0,
            accel_x: 0,
            accel_y: 0,
            accel_z: 0,
            unknown_1: [0; 5],
            battery_level_special: 0,
            unknown_2: [0; 2],
            touch_packet_count: 0,
            current_touch: Ds4Touch::default(),
            previous_touch: [Ds4Touch::default(); 2],
            report_buffer_tail: [0; 3],
        }
    }
}

impl Ds4ReportEx {
    /// Applies SI-unit motion data using the fixed calibration report exposed by
    /// ViGEmBus' virtual DS4 implementation.
    pub fn set_motion(&mut self, sample: &MotionSampleV1) {
        self.timestamp = ds4_sensor_timestamp(sample.sample_time_micros);
        self.gyro_x = ds4_gyro_raw(sample.gyro[0], 0);
        self.gyro_y = ds4_gyro_raw(sample.gyro[1], 1);
        self.gyro_z = ds4_gyro_raw(sample.gyro[2], 2);
        self.accel_x = ds4_accel_raw(sample.acceleration[0], 0);
        self.accel_y = ds4_accel_raw(sample.acceleration[1], 1);
        self.accel_z = ds4_accel_raw(sample.acceleration[2], 2);
    }
}

// Values decoded from ViGEmBus' fixed USB feature report 0x02. Consumers use
// these ranges to normalize raw report fields, so the inverse conversion must
// preserve the per-axis calibration instead of assuming one generic scale.
const DS4_GYRO_SPEED_2X_DEG_S: f64 = 1080.0;
const DS4_GYRO_RAW_RANGES: [f64; 3] = [17_676.0, 17_771.0, 17_786.0];
const DS4_ACCEL_RAW_RANGES: [f64; 3] = [16_209.0, 16_148.0, 15_988.0];
const DS4_ACCEL_BIASES: [f64; 3] = [-297.0, -42.0, -512.0];
const STANDARD_GRAVITY: f64 = 9.806_65;

fn clamp_rounded_i16(value: f64) -> i16 {
    if !value.is_finite() {
        return 0;
    }
    value.round().clamp(i16::MIN as f64, i16::MAX as f64) as i16
}

fn ds4_gyro_raw(radians_per_second: f32, axis: usize) -> i16 {
    let degrees_per_second = radians_per_second as f64 * 180.0 / std::f64::consts::PI;
    clamp_rounded_i16(degrees_per_second * DS4_GYRO_RAW_RANGES[axis] / DS4_GYRO_SPEED_2X_DEG_S)
}

fn ds4_accel_raw(meters_per_second_squared: f32, axis: usize) -> i16 {
    clamp_rounded_i16(
        DS4_ACCEL_BIASES[axis]
            + meters_per_second_squared as f64 * DS4_ACCEL_RAW_RANGES[axis]
                / (2.0 * STANDARD_GRAVITY),
    )
}

fn ds4_sensor_timestamp(sample_time_micros: u64) -> u16 {
    // DS4 timestamps count 16/3 microsecond ticks and naturally wrap at 16 bits.
    (((sample_time_micros as u128 * 3 + 8) / 16) & u16::MAX as u128) as u16
}

#[repr(C)]
#[derive(Clone, Copy)]
pub struct Ds4OutputBuffer {
    pub buffer: [u8; 64],
}

impl Default for Ds4OutputBuffer {
    fn default() -> Self {
        Self { buffer: [0; 64] }
    }
}

pub type X360Notification =
    unsafe extern "system" fn(ClientHandle, TargetHandle, u8, u8, u8, *mut c_void);

extern "C" {
    pub fn vigem_alloc() -> ClientHandle;
    pub fn vigem_free(client: ClientHandle);
    pub fn vigem_connect(client: ClientHandle) -> VigemError;
    pub fn vigem_disconnect(client: ClientHandle);

    pub fn vigem_target_x360_alloc() -> TargetHandle;
    pub fn vigem_target_ds4_alloc() -> TargetHandle;
    pub fn vigem_target_free(target: TargetHandle);
    pub fn vigem_target_add(client: ClientHandle, target: TargetHandle) -> VigemError;
    pub fn vigem_target_remove(client: ClientHandle, target: TargetHandle) -> VigemError;

    pub fn vigem_target_x360_update(
        client: ClientHandle,
        target: TargetHandle,
        report: XusbReport,
    ) -> VigemError;
    pub fn vigem_target_ds4_update(
        client: ClientHandle,
        target: TargetHandle,
        report: Ds4Report,
    ) -> VigemError;
    pub fn vigem_target_ds4_update_ex(
        client: ClientHandle,
        target: TargetHandle,
        report: Ds4ReportEx,
    ) -> VigemError;

    pub fn vigem_target_x360_register_notification(
        client: ClientHandle,
        target: TargetHandle,
        callback: Option<X360Notification>,
        user_data: *mut c_void,
    ) -> VigemError;
    pub fn vigem_target_x360_unregister_notification(target: TargetHandle);

    pub fn vigem_target_ds4_await_output_report_timeout(
        client: ClientHandle,
        target: TargetHandle,
        milliseconds: u32,
        buffer: *mut Ds4OutputBuffer,
    ) -> VigemError;
}

#[inline]
pub fn succeeded(error: VigemError) -> bool {
    error == VIGEM_ERROR_NONE
}

pub fn error_string(error: VigemError) -> String {
    format!("0x{error:08X}")
}

#[cfg(test)]
mod tests {
    use super::*;

    fn motion(gyro: [f32; 3], acceleration: [f32; 3], micros: u64) -> MotionSampleV1 {
        MotionSampleV1 {
            flags: 1,
            sequence: 7,
            sample_time_micros: micros,
            gyro,
            acceleration,
            calibration: 2,
            precision: 1,
        }
    }

    #[test]
    fn ffi_report_layouts_match_upstream() {
        assert_eq!(std::mem::size_of::<XusbReport>(), 12);
        assert_eq!(std::mem::size_of::<Ds4Report>(), 10);
        assert_eq!(std::mem::size_of::<Ds4Touch>(), 9);
        assert_eq!(std::mem::size_of::<Ds4ReportEx>(), 63);
        assert_eq!(std::mem::offset_of!(Ds4ReportEx, timestamp), 9);
        assert_eq!(std::mem::offset_of!(Ds4ReportEx, gyro_x), 12);
        assert_eq!(std::mem::offset_of!(Ds4ReportEx, accel_x), 18);
        assert_eq!(std::mem::offset_of!(Ds4ReportEx, touch_packet_count), 32);
        assert_eq!(std::mem::offset_of!(Ds4ReportEx, current_touch), 33);
        assert_eq!(std::mem::offset_of!(Ds4ReportEx, previous_touch), 42);
        assert_eq!(std::mem::size_of::<Ds4OutputBuffer>(), 64);
    }

    #[test]
    fn touch_point_encoding_matches_ds4_golden_values() {
        let origin = Ds4TouchPoint {
            active: true,
            tracking_id: 0,
            x: 0,
            y: 0,
        };
        assert_eq!(encode_ds4_touch_point(origin), Ok([0x00, 0x00, 0x00, 0x00]));

        let mixed = Ds4TouchPoint {
            active: true,
            tracking_id: 0x2A,
            x: 0x6AB,
            y: 0x2CD,
        };
        assert_eq!(encode_ds4_touch_point(mixed), Ok([0x2A, 0xAB, 0xD6, 0x2C]));
        assert_eq!(decode_ds4_touch_point([0x2A, 0xAB, 0xD6, 0x2C]), Ok(mixed));

        let maximum_up = Ds4TouchPoint {
            active: false,
            tracking_id: 0x7F,
            x: DS4_TOUCH_MAX_X,
            y: DS4_TOUCH_MAX_Y,
        };
        assert_eq!(
            encode_ds4_touch_point(maximum_up),
            Ok([0xFF, 0x7F, 0xE7, 0x3A])
        );
        assert_eq!(
            decode_ds4_touch_point([0xFF, 0x7F, 0xE7, 0x3A]),
            Ok(maximum_up)
        );
    }

    #[test]
    fn touch_point_encoding_rejects_out_of_range_values() {
        assert_eq!(
            encode_ds4_touch_point(Ds4TouchPoint {
                tracking_id: 128,
                ..Ds4TouchPoint::default()
            }),
            Err(Ds4TouchPointError::TrackingIdOutOfRange(128))
        );
        assert_eq!(
            decode_ds4_touch_point([0, 0x80, 0x07, 0x00]),
            Err(Ds4TouchPointError::XOutOfRange(1920))
        );
        assert_eq!(
            decode_ds4_touch_point([0, 0x00, 0xF0, 0x3A]),
            Err(Ds4TouchPointError::YOutOfRange(943))
        );
    }

    #[test]
    fn touch_defaults_are_explicitly_up() {
        let touch = Ds4Touch::default();
        assert_eq!(touch.points().unwrap(), [Ds4TouchPoint::default(); 2]);

        let report = Ds4ReportEx::default();
        let count = report.touch_packet_count;
        assert_eq!(count, 0);
        assert_eq!(
            report.current_touch.points().unwrap(),
            [Ds4TouchPoint::default(); 2]
        );
    }

    #[test]
    fn touch_history_preserves_slots_and_rolls_three_reports() {
        let mut history = Ds4TouchHistory::default();
        assert_eq!(history.press(0, 10, 20), Ok(0));
        let first = history.push_sample().unwrap();
        assert_eq!(history.press(1, 30, 40), Ok(1));
        let second = history.push_sample().unwrap();
        history.release(0);
        let third = history.push_sample().unwrap();
        history.move_slot(1, 50, 60).unwrap();
        let fourth = history.push_sample().unwrap();

        let third_points = third.points().unwrap();
        assert!(!third_points[0].active);
        assert_eq!(third_points[0].tracking_id, 0);
        assert_eq!((third_points[0].x, third_points[0].y), (10, 20));
        assert_eq!(third_points[1].tracking_id, 1);

        let mut report = Ds4ReportEx::default();
        history.apply_to_report(&mut report);
        let count = report.touch_packet_count;
        let current = report.current_touch;
        let previous = report.previous_touch;
        assert_eq!(count, 3);
        assert_eq!(current.packet_counter, fourth.packet_counter);
        assert_eq!(previous[0].packet_counter, third.packet_counter);
        assert_eq!(previous[1].packet_counter, second.packet_counter);
        assert_ne!(previous[1].packet_counter, first.packet_counter);
    }

    #[test]
    fn touch_tracking_and_packet_counters_wrap_without_active_collision() {
        let mut history = Ds4TouchHistory::default();
        history.set_next_tracking_id(127);
        assert_eq!(history.press(0, 1, 2), Ok(127));
        assert_eq!(history.press(1, 3, 4), Ok(0));
        history.release(0);
        assert_eq!(history.press(0, 5, 6), Ok(1));
        assert_eq!(history.slots()[0].tracking_id, 1);

        history.set_next_packet_counter(255);
        assert_eq!(history.push_sample().unwrap().packet_counter, 255);
        assert_eq!(history.push_sample().unwrap().packet_counter, 0);
    }

    #[test]
    fn touchpad_special_bit_merges_independently_from_ps_button() {
        assert_eq!(merge_ds4_special(0x00, false), 0x00);
        assert_eq!(merge_ds4_special(0x01, false), 0x01);
        assert_eq!(merge_ds4_special(0x01, true), 0x03);
        assert_eq!(merge_ds4_special(0x03, false), 0x01);

        let mut history = Ds4TouchHistory::default();
        history.set_touchpad_button(true);
        let mut report = Ds4ReportEx {
            special: 0x01,
            ..Ds4ReportEx::default()
        };
        history.apply_to_report(&mut report);
        assert_eq!(report.special, 0x03);
        history.force_release();
        history.apply_to_report(&mut report);
        assert_eq!(report.special, 0x01);
    }

    #[test]
    fn motion_conversion_matches_vigembus_calibration_golden_values() {
        let mut report = Ds4ReportEx::default();
        report.set_motion(&motion(
            [1.0, 1.0, 1.0],
            [STANDARD_GRAVITY as f32; 3],
            1_000_000,
        ));

        let timestamp = report.timestamp;
        assert_eq!(timestamp, 56_428);
        assert_eq!(
            [report.gyro_x, report.gyro_y, report.gyro_z],
            [938, 943, 944]
        );
        assert_eq!(
            [report.accel_x, report.accel_y, report.accel_z],
            [7_808, 8_032, 7_482]
        );
    }

    #[test]
    fn zero_acceleration_encodes_calibrated_bias_and_timestamp_wraps() {
        let mut report = Ds4ReportEx::default();
        report.set_motion(&motion([0.0; 3], [0.0; 3], 349_531));

        let timestamp = report.timestamp;
        assert_eq!(timestamp, 1);
        assert_eq!([report.gyro_x, report.gyro_y, report.gyro_z], [0; 3]);
        assert_eq!(
            [report.accel_x, report.accel_y, report.accel_z],
            [-297, -42, -512]
        );
    }

    #[test]
    fn motion_conversion_saturates_out_of_range_values() {
        let mut report = Ds4ReportEx::default();
        report.set_motion(&motion(
            [f32::MAX, -f32::MAX, f32::NAN],
            [f32::MAX, -f32::MAX, f32::NAN],
            u64::MAX,
        ));

        let gyro = [report.gyro_x, report.gyro_y, report.gyro_z];
        let acceleration = [report.accel_x, report.accel_y, report.accel_z];
        assert_eq!(gyro, [i16::MAX, i16::MIN, 0]);
        assert_eq!(acceleration, [i16::MAX, i16::MIN, 0]);
    }
}
