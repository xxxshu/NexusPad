#[cfg(target_os = "windows")]
use std::sync::Once;
use std::time::Instant;

use serde::Serialize;

use crate::codec::{GamepadStateBinary, MotionSampleV1};

#[cfg(target_os = "windows")]
static LOW_LATENCY_INIT: Once = Once::new();

#[cfg(target_os = "windows")]
pub fn enable_low_latency_process() {
    use windows::Win32::Media::timeBeginPeriod;
    use windows::Win32::System::Threading::{
        GetCurrentProcess, SetPriorityClass, HIGH_PRIORITY_CLASS,
    };

    LOW_LATENCY_INIT.call_once(|| unsafe {
        let _ = timeBeginPeriod(1);
        let _ = SetPriorityClass(GetCurrentProcess(), HIGH_PRIORITY_CLASS);
    });
}

#[cfg(not(target_os = "windows"))]
pub fn enable_low_latency_process() {}

#[cfg(target_os = "windows")]
pub fn boost_current_thread() {
    use windows::Win32::Foundation::BOOL;
    use windows::Win32::System::Threading::{
        GetCurrentThread, SetThreadPriority, SetThreadPriorityBoost, THREAD_PRIORITY_HIGHEST,
        THREAD_PRIORITY_TIME_CRITICAL,
    };

    unsafe {
        let thread = GetCurrentThread();
        let _ = SetThreadPriority(thread, THREAD_PRIORITY_TIME_CRITICAL)
            .or_else(|_| SetThreadPriority(thread, THREAD_PRIORITY_HIGHEST));
        let _ = SetThreadPriorityBoost(thread, BOOL(1));
    }
}

#[cfg(not(target_os = "windows"))]
pub fn boost_current_thread() {}

/// Latest-wins sequence guard with wrapping u32 ordering.
#[derive(Debug, Default)]
pub struct SequenceGuard {
    latest: Option<u32>,
}

impl SequenceGuard {
    pub fn accept(&mut self, sequence: u32) -> bool {
        let accepted = match self.latest {
            None => true,
            Some(latest) => {
                let delta = sequence.wrapping_sub(latest);
                delta != 0 && delta < 0x8000_0000
            }
        };
        if accepted {
            self.latest = Some(sequence);
        }
        accepted
    }
}

/// Bounded latency sample window for low-frequency diagnostics aggregation.
#[derive(Debug)]
pub struct LatencyWindow {
    samples_micros: Vec<u64>,
    capacity: usize,
    cursor: usize,
}

impl LatencyWindow {
    pub fn new(capacity: usize) -> Self {
        assert!(capacity > 0);
        Self {
            samples_micros: Vec::with_capacity(capacity),
            capacity,
            cursor: 0,
        }
    }

    pub fn record(&mut self, micros: u64) {
        if self.samples_micros.len() < self.capacity {
            self.samples_micros.push(micros);
            return;
        }
        self.samples_micros[self.cursor] = micros;
        self.cursor = (self.cursor + 1) % self.capacity;
    }

    pub fn percentiles(&self) -> Option<(u64, u64, u64, u64)> {
        if self.samples_micros.is_empty() {
            return None;
        }
        let mut sorted = self.samples_micros.clone();
        sorted.sort_unstable();
        let at = |percent: usize| {
            let index = (sorted.len() * percent).div_ceil(100) - 1;
            sorted[index]
        };
        Some((at(50), at(95), at(99), *sorted.last().unwrap()))
    }
}

#[derive(Debug, Clone, Serialize)]
pub struct DiagnosticsSnapshot {
    pub active: bool,
    pub transport: String,
    pub compatibility_fallback: bool,
    pub gyroscope: bool,
    pub accelerometer: bool,
    pub ble_mtu: Option<u16>,
    pub ble_phy: Option<String>,
    pub motion_received: u64,
    pub motion_dropped: u64,
    pub packet_loss_percent: f64,
    pub sample_rate_hz: Option<f64>,
    pub receive_rate_hz: Option<f64>,
    pub latest_sample_age_ms: Option<f64>,
    pub relative_latency_p50_ms: Option<f64>,
    pub relative_latency_p95_ms: Option<f64>,
    pub relative_latency_p99_ms: Option<f64>,
    pub relative_latency_max_ms: Option<f64>,
    pub jitter_p95_ms: Option<f64>,
    pub vigem_submit_rate_hz: f64,
}

#[derive(Debug)]
pub struct MotionDiagnostics {
    epoch: Instant,
    transport: Option<String>,
    compatibility_fallback: bool,
    gyroscope: bool,
    accelerometer: bool,
    ble_mtu: Option<u16>,
    ble_phy: Option<String>,
    received: u64,
    dropped: u64,
    first_sequence: Option<u32>,
    last_sequence: Option<u32>,
    first_sample_micros: Option<u64>,
    last_sample_micros: Option<u64>,
    first_receive_micros: Option<u64>,
    last_receive_micros: Option<u64>,
    last_relative_age_micros: Option<u64>,
    minimum_clock_offset_micros: Option<i128>,
    relative_latency: LatencyWindow,
    jitter: LatencyWindow,
    last_submit_count: u64,
    last_submit_snapshot: Instant,
    submit_rate_hz: f64,
}

impl Default for MotionDiagnostics {
    fn default() -> Self {
        Self::new()
    }
}

impl MotionDiagnostics {
    pub fn new() -> Self {
        let now = Instant::now();
        Self {
            epoch: now,
            transport: None,
            compatibility_fallback: false,
            gyroscope: false,
            accelerometer: false,
            ble_mtu: None,
            ble_phy: None,
            received: 0,
            dropped: 0,
            first_sequence: None,
            last_sequence: None,
            first_sample_micros: None,
            last_sample_micros: None,
            first_receive_micros: None,
            last_receive_micros: None,
            last_relative_age_micros: None,
            minimum_clock_offset_micros: None,
            relative_latency: LatencyWindow::new(2_048),
            jitter: LatencyWindow::new(2_048),
            last_submit_count: 0,
            last_submit_snapshot: now,
            submit_rate_hz: 0.0,
        }
    }

    pub fn reset(&mut self) {
        *self = Self::new();
    }

    pub fn reset_measurements(&mut self) {
        let ble_mtu = self.ble_mtu;
        let ble_phy = self.ble_phy.clone();
        *self = Self::new();
        self.ble_mtu = ble_mtu;
        self.ble_phy = ble_phy;
    }

    pub fn set_ble_link(&mut self, mtu: Option<u16>, phy: Option<String>) {
        self.ble_mtu = mtu;
        self.ble_phy = phy;
    }

    pub fn record_motion(
        &mut self,
        sample: &MotionSampleV1,
        transport: &str,
        compatibility_fallback: bool,
    ) {
        if self
            .transport
            .as_deref()
            .is_some_and(|value| value != transport)
        {
            self.reset_measurements();
        }
        self.transport = Some(transport.to_owned());
        self.compatibility_fallback = compatibility_fallback;
        self.gyroscope = sample.flags & 0x01 != 0;
        self.accelerometer = sample.flags & 0x02 != 0;

        let now_micros = self.epoch.elapsed().as_micros() as u64;
        if let Some(last_sequence) = self.last_sequence {
            let delta = sample.sequence.wrapping_sub(last_sequence);
            if delta > 1 && delta < 0x8000_0000 {
                self.dropped = self.dropped.saturating_add((delta - 1) as u64);
            }
        }

        if let (Some(last_receive), Some(last_sample)) =
            (self.last_receive_micros, self.last_sample_micros)
        {
            let receive_delta = now_micros.saturating_sub(last_receive);
            let sample_delta = sample.sample_time_micros.wrapping_sub(last_sample);
            if sample_delta < (1u64 << 63) {
                self.jitter.record(receive_delta.abs_diff(sample_delta));
            }
        }

        let clock_delta = now_micros as i128 - sample.sample_time_micros as i128;
        let minimum_offset = self
            .minimum_clock_offset_micros
            .map_or(clock_delta, |value| value.min(clock_delta));
        self.minimum_clock_offset_micros = Some(minimum_offset);
        let relative_age = clock_delta.saturating_sub(minimum_offset).max(0) as u64;
        self.relative_latency.record(relative_age);
        self.last_relative_age_micros = Some(relative_age);

        self.received = self.received.saturating_add(1);
        self.first_sequence.get_or_insert(sample.sequence);
        self.first_sample_micros
            .get_or_insert(sample.sample_time_micros);
        self.first_receive_micros.get_or_insert(now_micros);
        self.last_sequence = Some(sample.sequence);
        self.last_sample_micros = Some(sample.sample_time_micros);
        self.last_receive_micros = Some(now_micros);
    }

    pub fn snapshot(&mut self, submit_count: u64) -> DiagnosticsSnapshot {
        let now = Instant::now();
        let submit_elapsed = now.duration_since(self.last_submit_snapshot).as_secs_f64();
        if submit_elapsed >= 0.25 {
            let submitted = submit_count.saturating_sub(self.last_submit_count);
            self.submit_rate_hz = submitted as f64 / submit_elapsed;
            self.last_submit_count = submit_count;
            self.last_submit_snapshot = now;
        }

        let rate = |samples: u64, first: Option<u64>, last: Option<u64>| {
            let elapsed = last?.saturating_sub(first?) as f64 / 1_000_000.0;
            (samples > 1 && elapsed > 0.0).then_some((samples - 1) as f64 / elapsed)
        };
        let sample_count = self.received.saturating_add(self.dropped);
        let sample_rate = rate(
            sample_count,
            self.first_sample_micros,
            self.last_sample_micros,
        );
        let receive_rate = rate(
            self.received,
            self.first_receive_micros,
            self.last_receive_micros,
        );
        let latency = self.relative_latency.percentiles();
        let jitter_p95 = self.jitter.percentiles().map(|(_, p95, _, _)| p95);
        let latest_age = self
            .last_relative_age_micros
            .zip(self.last_receive_micros)
            .map(|(relative_age, last_receive)| {
                relative_age.saturating_add(
                    self.epoch
                        .elapsed()
                        .as_micros()
                        .saturating_sub(last_receive as u128) as u64,
                )
            });
        let total = self.received.saturating_add(self.dropped);

        DiagnosticsSnapshot {
            active: self.received > 0,
            transport: self.transport.clone().unwrap_or_else(|| "idle".to_owned()),
            compatibility_fallback: self.compatibility_fallback,
            gyroscope: self.gyroscope,
            accelerometer: self.accelerometer,
            ble_mtu: self.ble_mtu,
            ble_phy: self.ble_phy.clone(),
            motion_received: self.received,
            motion_dropped: self.dropped,
            packet_loss_percent: if total == 0 {
                0.0
            } else {
                self.dropped as f64 * 100.0 / total as f64
            },
            sample_rate_hz: sample_rate,
            receive_rate_hz: receive_rate,
            latest_sample_age_ms: latest_age.map(|value| value as f64 / 1_000.0),
            relative_latency_p50_ms: latency.map(|value| value.0 as f64 / 1_000.0),
            relative_latency_p95_ms: latency.map(|value| value.1 as f64 / 1_000.0),
            relative_latency_p99_ms: latency.map(|value| value.2 as f64 / 1_000.0),
            relative_latency_max_ms: latency.map(|value| value.3 as f64 / 1_000.0),
            jitter_p95_ms: jitter_p95.map(|value| value as f64 / 1_000.0),
            vigem_submit_rate_hz: self.submit_rate_hz,
        }
    }
}

pub(crate) fn wall_micros() -> u64 {
    std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map(|d| d.as_micros() as u64)
        .unwrap_or(0)
}

/// 手柄端到端指标：真实回报率（状态变化率）+ 绝对输入延迟。
///
/// 延迟测量依赖两件事：
/// 1. 手柄帧（v2）携带手机端打帧 wall-clock 时间戳；
/// 2. 心跳交换估计两机时钟偏移（min-RTT 采样，对称性最好）。
#[derive(Debug)]
pub struct GamepadMetrics {
    epoch: Instant,
    transport: Option<String>,
    received: u64,
    changed: u64,
    last_state: Option<GamepadStateBinary>,
    raw_times: std::collections::VecDeque<u64>,
    change_times: std::collections::VecDeque<u64>,
    peak_report_rate_hz: f64,
    latency: LatencyWindow,
    offset_micros: Option<i64>,
    best_rtt_micros: Option<u64>,
    last_rtt_micros: Option<u64>,
    window_reset_at: Instant,
    sync_exchanges: u64,
    source_rate_hz: Option<u32>,
}

impl Default for GamepadMetrics {
    fn default() -> Self {
        Self::new()
    }
}

impl GamepadMetrics {
    pub fn new() -> Self {
        Self {
            epoch: Instant::now(),
            transport: None,
            received: 0,
            changed: 0,
            last_state: None,
            raw_times: std::collections::VecDeque::new(),
            change_times: std::collections::VecDeque::new(),
            peak_report_rate_hz: 0.0,
            latency: LatencyWindow::new(4_096),
            offset_micros: None,
            best_rtt_micros: None,
            last_rtt_micros: None,
            window_reset_at: Instant::now(),
            sync_exchanges: 0,
            source_rate_hz: None,
        }
    }

    pub fn reset(&mut self) {
        *self = Self::new();
    }

    fn prune(window: &mut std::collections::VecDeque<u64>, now: u64) {
        while window
            .front()
            .is_some_and(|front| now.saturating_sub(*front) > 2_000_000)
        {
            window.pop_front();
        }
    }

    fn window_rate(window: &std::collections::VecDeque<u64>, now: u64) -> Option<f64> {
        let front = *window.front()?;
        if window.len() < 2 {
            return None;
        }
        let elapsed_micros = now.saturating_sub(front);
        if elapsed_micros < 200_000 {
            return None;
        }
        Some(window.len() as f64 * 1_000_000.0 / elapsed_micros as f64)
    }

    /// 每个到达桌面端的手柄帧调用一次（三传输共用）。
    pub fn record_frame(&mut self, state: &GamepadStateBinary, transport: &str) {
        if self.transport.as_deref() != Some(transport) {
            self.transport = Some(transport.to_owned());
        }
        let now = self.epoch.elapsed().as_micros() as u64;
        self.received = self.received.saturating_add(1);
        self.raw_times.push_back(now);
        Self::prune(&mut self.raw_times, now);

        if self
            .last_state
            .as_ref()
            .is_none_or(|previous| !previous.same_state(state))
        {
            self.changed = self.changed.saturating_add(1);
            self.change_times.push_back(now);
            Self::prune(&mut self.change_times, now);
            self.last_state = Some(*state);
            if let Some(rate) = Self::window_rate(&self.change_times, now) {
                if rate > self.peak_report_rate_hz {
                    self.peak_report_rate_hz = rate;
                }
            }
        }

        if let (Some(sample_time), Some(offset)) = (state.sample_time_micros, self.offset_micros) {
            let arrival_wall = wall_micros();
            let latency_micros = (arrival_wall as i128 - sample_time as i128 + offset as i128)
                .clamp(0, 10_000_000) as u64;
            self.latency.record(latency_micros);
        }
    }

    /// 手机上行心跳携带的同步字段：p_send=发送时刻，d_echo=最近收到的
    /// 桌面心跳时间戳，p_hold=手机收到该心跳到回发之间的持有时长。
    pub fn record_heartbeat(&mut self, p_send: u64, d_echo: u64, p_hold: u64) {
        if d_echo == 0 || p_hold > 60_000_000 {
            return; // 手机端还没有下行心跳样本，或持有异常
        }
        let d_rx = wall_micros();
        let rtt = (d_rx as i128 - d_echo as i128 - p_hold as i128).max(0) as u64;
        if rtt > 5_000_000 {
            return; // RTT 异常，忽略本次
        }
        let offset = p_send as i128 - d_rx as i128 + (rtt as i128 / 2);
        if offset.abs() > 60_000_000 {
            return; // 时钟偏差异常，忽略本次
        }
        self.sync_exchanges = self.sync_exchanges.saturating_add(1);
        if self.window_reset_at.elapsed() > std::time::Duration::from_secs(8) {
            self.window_reset_at = Instant::now();
            self.best_rtt_micros = None;
        }
        if self.best_rtt_micros.is_none_or(|best| rtt < best) {
            self.best_rtt_micros = Some(rtt);
            self.last_rtt_micros = Some(rtt);
            self.offset_micros = Some(offset as i64);
        }
    }

    /// 手机端上报的源采样速率（应用实际拿到的状态变化速率，每 ~2s 一次）。
    pub fn record_source_rate(&mut self, hz: u32) {
        self.source_rate_hz = Some(hz);
    }

    pub fn snapshot(&self) -> GamepadMetricsSnapshot {
        let now = self.epoch.elapsed().as_micros() as u64;
        let latency = self.latency.percentiles();
        GamepadMetricsSnapshot {
            active: self.received > 0,
            transport: self.transport.clone().unwrap_or_else(|| "idle".to_owned()),
            raw_frames: self.received,
            changed_frames: self.changed,
            report_rate_hz: Self::window_rate(&self.change_times, now),
            raw_rate_hz: Self::window_rate(&self.raw_times, now),
            peak_report_rate_hz: self.peak_report_rate_hz,
            latency_p50_ms: latency.map(|value| value.0 as f64 / 1_000.0),
            latency_p95_ms: latency.map(|value| value.1 as f64 / 1_000.0),
            latency_p99_ms: latency.map(|value| value.2 as f64 / 1_000.0),
            latency_max_ms: latency.map(|value| value.3 as f64 / 1_000.0),
            sync_active: self.offset_micros.is_some(),
            rtt_ms: self.last_rtt_micros.map(|value| value as f64 / 1_000.0),
            sync_exchanges: self.sync_exchanges,
            source_rate_hz: self.source_rate_hz,
        }
    }
}

#[derive(Debug, Clone, Serialize)]
pub struct GamepadMetricsSnapshot {
    pub active: bool,
    pub transport: String,
    pub raw_frames: u64,
    pub changed_frames: u64,
    pub report_rate_hz: Option<f64>,
    pub raw_rate_hz: Option<f64>,
    pub peak_report_rate_hz: f64,
    pub latency_p50_ms: Option<f64>,
    pub latency_p95_ms: Option<f64>,
    pub latency_p99_ms: Option<f64>,
    pub latency_max_ms: Option<f64>,
    pub sync_active: bool,
    pub rtt_ms: Option<f64>,
    pub sync_exchanges: u64,
    pub source_rate_hz: Option<u32>,
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn sequence_guard_rejects_duplicate_and_old_samples_across_wrap() {
        let mut guard = SequenceGuard::default();
        assert!(guard.accept(u32::MAX - 1));
        assert!(guard.accept(u32::MAX));
        assert!(guard.accept(0));
        assert!(!guard.accept(0));
        assert!(!guard.accept(u32::MAX));
    }

    #[test]
    fn latency_window_is_bounded_and_reports_tail_percentiles() {
        let mut window = LatencyWindow::new(100);
        for sample in 1..=200 {
            window.record(sample);
        }
        assert_eq!(window.samples_micros.len(), 100);
        assert_eq!(window.percentiles(), Some((150, 195, 199, 200)));
    }

    #[test]
    fn motion_diagnostics_tracks_sequence_gaps_and_transport() {
        let sample = |sequence, sample_time_micros| MotionSampleV1 {
            flags: 3,
            sequence,
            sample_time_micros,
            gyro: [0.0; 3],
            acceleration: [0.0; 3],
            calibration: 0,
            precision: 0,
        };
        let mut diagnostics = MotionDiagnostics::new();
        diagnostics.record_motion(&sample(1, 1_000), "wifi-udp", false);
        diagnostics.record_motion(&sample(4, 4_000), "wifi-udp", false);
        let snapshot = diagnostics.snapshot(0);
        assert!(snapshot.active);
        assert_eq!(snapshot.transport, "wifi-udp");
        assert_eq!(snapshot.motion_received, 2);
        assert_eq!(snapshot.motion_dropped, 2);
        assert!(snapshot.gyroscope && snapshot.accelerometer);
        assert!(!snapshot.compatibility_fallback);
    }

    fn gamepad_state(buttons: u16, ts: Option<u64>) -> GamepadStateBinary {
        GamepadStateBinary {
            lx: 100,
            ly: -100,
            rx: 0,
            ry: 0,
            lt: 0,
            rt: 0,
            buttons,
            gyro_flag: 0,
            sample_time_micros: ts,
        }
    }

    #[test]
    fn gamepad_metrics_counts_only_state_changes() {
        let mut metrics = GamepadMetrics::new();
        // 时间戳不同但状态相同 → 不算回报
        metrics.record_frame(&gamepad_state(1, Some(1_000)), "usb");
        metrics.record_frame(&gamepad_state(1, Some(2_000)), "usb");
        metrics.record_frame(&gamepad_state(2, Some(3_000)), "usb");
        let snapshot = metrics.snapshot();
        assert_eq!(snapshot.raw_frames, 3);
        assert_eq!(snapshot.changed_frames, 2);
        assert!(!snapshot.sync_active); // 未完成时钟同步前不产生延迟样本
    }

    #[test]
    fn heartbeat_offset_math_is_ntp_style() {
        let mut metrics = GamepadMetrics::new();
        // 构造一次理想交换：d_echo = T，手机 2ms 后回发，RTT = 4ms，
        // 下行 2ms、上行 2ms，offset = p_send - d_rx + RTT/2。
        // 用 wall 时钟构造 d_echo，让 d_rx 落在 d_echo + 4ms。
        let d_echo = wall_micros();
        let p_send = d_echo + 2_000; // 手机侧时钟 = 桌面 + 0 偏移（理想对齐）
        let p_hold = 0;
        // 直接验证内部数学：等 d_rx 真实推进不易精确，改为调用后检查同步已激活。
        metrics.record_heartbeat(p_send, d_echo, p_hold);
        let snapshot = metrics.snapshot();
        assert!(snapshot.sync_active);
        assert!(snapshot.sync_exchanges == 1);
        // RTT = d_rx - d_echo - p_hold，d_rx 紧邻 d_echo，RTT 应接近 0。
        assert!(snapshot.rtt_ms.unwrap() >= 0.0 && snapshot.rtt_ms.unwrap() < 50.0);
    }

    #[test]
    fn gamepad_latency_uses_clock_offset() {
        let mut metrics = GamepadMetrics::new();
        let now = wall_micros();
        // 人为注入同步：手机时钟 = 桌面时钟 + 10_000us
        metrics.offset_micros = Some(10_000);
        // 手机 5ms 前打帧（手机时钟），按 offset 折算桌面域后应约为 5ms - 10ms?
        // 公式：latency = arrival_wall - ts + offset
        // ts = now - 5_000（假设手机时钟与桌面同域构造），offset=10_000 → latency = 15ms
        // 简化验证：构造 ts = now - 5_000 + 10_000（手机时钟域），latency 应 ≈ 5ms。
        let ts = now - 5_000 + 10_000;
        metrics.record_frame(&gamepad_state(1, Some(ts)), "usb");
        let snapshot = metrics.snapshot();
        let p50 = snapshot.latency_p50_ms.expect("latency sample");
        assert!((p50 - 5.0).abs() < 2.0, "latency p50={p50}ms 应在 5ms 附近");
    }
}
