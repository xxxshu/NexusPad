use std::sync::Arc;

#[cfg(not(target_os = "windows"))]
use anyhow::Result;

use crate::codec::{GamepadStateBinary, MotionSampleV1, RumblePayload, TouchSampleV1};

pub type RumbleSink = Arc<dyn Fn(RumblePayload) -> bool + Send + Sync + 'static>;

#[cfg(target_os = "windows")]
mod windows_impl {
    use std::ffi::c_void;
    use std::sync::atomic::{AtomicBool, AtomicU64, AtomicUsize, Ordering};
    use std::sync::{Arc, Condvar, Mutex, Weak};
    use std::thread::{self, JoinHandle};
    use std::time::{Duration, Instant};

    use anyhow::{anyhow, Result};
    use tracing::{info, warn};

    use super::{GamepadStateBinary, MotionSampleV1, RumblePayload, RumbleSink, TouchSampleV1};
    use crate::perf::SequenceGuard;
    use crate::vigem_native::{
        self, ClientHandle, Ds4OutputBuffer, Ds4Report, Ds4ReportEx, Ds4TouchHistory,
        Ds4TouchPoint, TargetHandle, XusbReport,
    };

    const UPDATE_COALESCE: Duration = Duration::from_millis(4);
    const LEASE_REFRESH: Duration = Duration::from_millis(50);
    const LEASE_MS: u8 = 150;
    const DS4_WAIT_MS: u32 = 100;
    const DS4_INPUT_PERIOD: Duration = Duration::from_millis(4);
    const DS4_TOUCH_WATCHDOG: Duration = Duration::from_millis(100);

    #[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
    struct MotorState {
        large: u8,
        small: u8,
    }

    impl MotorState {
        fn is_zero(self) -> bool {
            self.large == 0 && self.small == 0
        }
    }

    #[derive(Default)]
    struct LatestInner {
        value: MotorState,
        revision: u64,
        stopping: bool,
    }

    #[derive(Default)]
    struct LatestRumble {
        inner: Mutex<LatestInner>,
        changed: Condvar,
    }

    impl LatestRumble {
        fn publish(&self, value: MotorState) {
            let mut inner = self.inner.lock().unwrap_or_else(|e| e.into_inner());
            if inner.stopping {
                return;
            }
            inner.value = value;
            inner.revision = inner.revision.wrapping_add(1);
            self.changed.notify_one();
        }

        fn stop(&self) {
            let mut inner = self.inner.lock().unwrap_or_else(|e| e.into_inner());
            inner.stopping = true;
            inner.revision = inner.revision.wrapping_add(1);
            self.changed.notify_all();
        }
    }

    #[derive(Default)]
    struct LatestDs4InputInner {
        gamepad: Option<GamepadStateBinary>,
        motion: Option<MotionSampleV1>,
        motion_sequence: SequenceGuard,
        touch_history: Ds4TouchHistory,
        touch_sequence: SequenceGuard,
        last_touch_update: Option<Instant>,
        stopping: bool,
    }

    #[derive(Default)]
    struct LatestDs4Input {
        inner: Mutex<LatestDs4InputInner>,
        changed: Condvar,
    }

    impl LatestDs4Input {
        fn publish_gamepad(&self, state: GamepadStateBinary) {
            let mut inner = self.inner.lock().unwrap_or_else(|e| e.into_inner());
            if inner.stopping {
                return;
            }
            if state.gyro_flag != 1 {
                inner.motion = None;
            }
            inner.gamepad = Some(state);
            self.changed.notify_one();
        }

        fn publish_motion(&self, sample: MotionSampleV1) -> bool {
            let mut inner = self.inner.lock().unwrap_or_else(|e| e.into_inner());
            if inner.stopping || !inner.motion_sequence.accept(sample.sequence) {
                return false;
            }
            inner.motion = Some(sample);
            self.changed.notify_one();
            true
        }

        fn publish_touch(&self, sample: TouchSampleV1) -> bool {
            let mut inner = self.inner.lock().unwrap_or_else(|e| e.into_inner());
            if inner.stopping || !inner.touch_sequence.accept(sample.sequence) {
                return false;
            }
            let slots = sample.slots.map(|point| Ds4TouchPoint {
                active: point.active,
                tracking_id: point.tracking_id,
                x: point.x,
                y: point.y,
            });
            if inner
                .touch_history
                .replace_snapshot(slots, sample.touchpad_button_down)
                .is_err()
            {
                return false;
            }
            inner.last_touch_update = Some(Instant::now());
            self.changed.notify_one();
            true
        }

        fn expire_touch_at(inner: &mut LatestDs4InputInner, now: Instant) -> bool {
            if !inner.touch_history.needs_release()
                || !inner.last_touch_update.is_some_and(|updated| {
                    now.saturating_duration_since(updated) >= DS4_TOUCH_WATCHDOG
                })
            {
                return false;
            }
            inner.touch_history.force_release();
            inner
                .touch_history
                .push_sample()
                .expect("validated DS4 touch state remains valid on release");
            inner.last_touch_update = None;
            true
        }

        fn stop(&self) {
            let mut inner = self.inner.lock().unwrap_or_else(|e| e.into_inner());
            inner.stopping = true;
            self.changed.notify_all();
        }
    }

    struct XboxCallbackContext {
        target: AtomicUsize,
        source: Mutex<Option<Weak<LatestRumble>>>,
    }

    impl XboxCallbackContext {
        fn new() -> Self {
            Self {
                target: AtomicUsize::new(0),
                source: Mutex::new(None),
            }
        }

        fn activate(&self, target: TargetHandle, source: &Arc<LatestRumble>) {
            *self.source.lock().unwrap_or_else(|e| e.into_inner()) = Some(Arc::downgrade(source));
            self.target.store(target as usize, Ordering::Release);
        }

        fn deactivate(&self) {
            self.target.store(0, Ordering::Release);
            *self.source.lock().unwrap_or_else(|e| e.into_inner()) = None;
        }

        fn publish(&self, target: TargetHandle, large: u8, small: u8) {
            if self.target.load(Ordering::Acquire) != target as usize {
                return;
            }
            let source = self
                .source
                .lock()
                .unwrap_or_else(|e| e.into_inner())
                .as_ref()
                .and_then(Weak::upgrade);
            if let Some(source) = source {
                source.publish(MotorState { large, small });
            }
        }
    }

    unsafe extern "system" fn xbox_notification(
        _client: ClientHandle,
        target: TargetHandle,
        large: u8,
        small: u8,
        _led: u8,
        user_data: *mut c_void,
    ) {
        if user_data.is_null() {
            return;
        }
        let context = unsafe { &*(user_data as *const XboxCallbackContext) };
        context.publish(target, large, small);
    }

    #[derive(Clone, Copy, Debug, PartialEq, Eq)]
    enum TargetKind {
        Xbox,
        Ds4,
    }

    fn start_feedback_worker(source: Arc<LatestRumble>, sink: RumbleSink) -> JoinHandle<()> {
        thread::Builder::new()
            .name("nexuspad-rumble-dispatch".into())
            .spawn(move || {
                let mut seen_revision = 0u64;
                let mut desired = MotorState::default();
                let mut last_sent = MotorState::default();
                let mut pending: Option<MotorState> = None;
                let mut pending_due: Option<Instant> = None;
                let mut lease_due: Option<Instant> = None;
                let mut sequence = 0u8;

                let send = |state: MotorState, sequence: &mut u8| {
                    let packet = RumblePayload {
                        large_motor: state.large,
                        small_motor: state.small,
                        lease_ms: if state.is_zero() { 0 } else { LEASE_MS },
                        sequence: *sequence,
                    };
                    *sequence = sequence.wrapping_add(1);
                    sink(packet)
                };

                loop {
                    let now = Instant::now();
                    let next_deadline = [pending_due, lease_due].into_iter().flatten().min();

                    let mut inner = source.inner.lock().unwrap_or_else(|e| e.into_inner());
                    let deadline_due = next_deadline.is_some_and(|deadline| deadline <= now);
                    if !inner.stopping && inner.revision == seen_revision && !deadline_due {
                        inner = if let Some(deadline) = next_deadline {
                            let timeout = deadline.saturating_duration_since(now);
                            source
                                .changed
                                .wait_timeout(inner, timeout)
                                .unwrap_or_else(|e| e.into_inner())
                                .0
                        } else {
                            source
                                .changed
                                .wait(inner)
                                .unwrap_or_else(|e| e.into_inner())
                        };
                    }

                    if inner.stopping {
                        drop(inner);
                        if !last_sent.is_zero() {
                            let _ = send(MotorState::default(), &mut sequence);
                        }
                        break;
                    }

                    let revision_changed = inner.revision != seen_revision;
                    if revision_changed {
                        seen_revision = inner.revision;
                        desired = inner.value;
                    }
                    drop(inner);

                    let now = Instant::now();
                    if revision_changed {
                        if desired == last_sent {
                            pending = None;
                            pending_due = None;
                        } else if desired.is_zero() || last_sent.is_zero() {
                            if !send(desired, &mut sequence) {
                                break;
                            }
                            last_sent = desired;
                            pending = None;
                            pending_due = None;
                            lease_due = (!last_sent.is_zero()).then_some(now + LEASE_REFRESH);
                        } else {
                            pending = Some(desired);
                            pending_due.get_or_insert(now + UPDATE_COALESCE);
                        }
                    }

                    if pending_due.is_some_and(|deadline| deadline <= now) {
                        if let Some(value) = pending.take() {
                            if !send(value, &mut sequence) {
                                break;
                            }
                            last_sent = value;
                            lease_due = (!last_sent.is_zero()).then_some(now + LEASE_REFRESH);
                        }
                        pending_due = None;
                    }

                    if lease_due.is_some_and(|deadline| deadline <= now) && !last_sent.is_zero() {
                        if !send(last_sent, &mut sequence) {
                            break;
                        }
                        lease_due = Some(now + LEASE_REFRESH);
                    }
                }
            })
            .expect("failed to spawn rumble dispatch thread")
    }

    fn start_ds4_input_worker(
        source: Arc<LatestDs4Input>,
        client: ClientHandle,
        target: TargetHandle,
        submit_count: Arc<AtomicU64>,
    ) -> std::io::Result<JoinHandle<()>> {
        let client_addr = client as usize;
        let target_addr = target as usize;
        thread::Builder::new()
            .name("nexuspad-ds4-input".into())
            .spawn(move || {
                crate::perf::boost_current_thread();
                let mut next_tick = Instant::now();

                loop {
                    let snapshot = {
                        let mut inner = source.inner.lock().unwrap_or_else(|e| e.into_inner());
                        while !inner.stopping && inner.gamepad.is_none() {
                            inner = source
                                .changed
                                .wait(inner)
                                .unwrap_or_else(|e| e.into_inner());
                        }
                        if inner.stopping {
                            None
                        } else {
                            let now = Instant::now();
                            if now < next_tick {
                                let timeout = next_tick.saturating_duration_since(now);
                                let _ = source
                                    .changed
                                    .wait_timeout(inner, timeout)
                                    .unwrap_or_else(|e| e.into_inner());
                                continue;
                            }
                            LatestDs4Input::expire_touch_at(&mut inner, now);
                            Some((
                                inner.gamepad.expect("checked above"),
                                inner.motion,
                                inner.touch_history,
                            ))
                        }
                    };

                    let Some((gamepad, motion, touch_history)) = snapshot else {
                        break;
                    };
                    let client = client_addr as ClientHandle;
                    let target = target_addr as TargetHandle;
                    let mut report = ds4_extended_report(gamepad);
                    if gamepad.gyro_flag == 1 {
                        if let Some(motion) = motion {
                            report.set_motion(&motion);
                        }
                    }
                    touch_history.apply_to_report(&mut report);
                    let error =
                        unsafe { vigem_native::vigem_target_ds4_update_ex(client, target, report) };
                    if !vigem_native::succeeded(error) {
                        warn!(
                            "DS4 input report failed: {}",
                            vigem_native::error_string(error)
                        );
                        break;
                    }
                    submit_count.fetch_add(1, Ordering::Relaxed);

                    let now = Instant::now();
                    next_tick += DS4_INPUT_PERIOD;
                    if next_tick <= now {
                        next_tick = now + DS4_INPUT_PERIOD;
                    }
                }

                let neutral = Ds4ReportEx::default();
                unsafe {
                    let _ = vigem_native::vigem_target_ds4_update_ex(
                        client_addr as ClientHandle,
                        target_addr as TargetHandle,
                        neutral,
                    );
                }
            })
    }

    fn connect_target(kind: TargetKind) -> Result<(ClientHandle, TargetHandle)> {
        unsafe {
            let client = vigem_native::vigem_alloc();
            if client.is_null() {
                return Err(anyhow!("ViGEm client allocation failed"));
            }
            let connect = vigem_native::vigem_connect(client);
            if !vigem_native::succeeded(connect) {
                vigem_native::vigem_free(client);
                return Err(anyhow!(
                    "ViGEm connect failed: {}",
                    vigem_native::error_string(connect)
                ));
            }

            let target = match kind {
                TargetKind::Xbox => vigem_native::vigem_target_x360_alloc(),
                TargetKind::Ds4 => vigem_native::vigem_target_ds4_alloc(),
            };
            if target.is_null() {
                vigem_native::vigem_disconnect(client);
                vigem_native::vigem_free(client);
                return Err(anyhow!("ViGEm target allocation failed"));
            }

            let add = vigem_native::vigem_target_add(client, target);
            if !vigem_native::succeeded(add) {
                vigem_native::vigem_target_free(target);
                vigem_native::vigem_disconnect(client);
                vigem_native::vigem_free(client);
                return Err(anyhow!(
                    "ViGEm target add failed: {}",
                    vigem_native::error_string(add)
                ));
            }
            Ok((client, target))
        }
    }

    const TOUCH_PROBE_SDK_COMMIT: &str = "b66d02d57e32cc8595369c53418b843e958649b4";
    const TOUCH_PROBE_CASE_VERSION: &str = "ds4-touch-v1.1";

    fn touch_probe_record_matches(
        contents: &str,
        driver_version: &str,
        application_version: &str,
        architecture: &str,
    ) -> bool {
        let has = |key: &str, expected: &str| {
            contents.lines().any(|line| {
                line.split_once('=')
                    .is_some_and(|(name, value)| name == key && value.trim() == expected)
            })
        };
        has("DRIVER_FILE_VERSION", driver_version)
            && has("SDK_COMMIT", TOUCH_PROBE_SDK_COMMIT)
            && has("APPLICATION_VERSION", application_version)
            && has("ARCHITECTURE", architecture)
            && has("TOUCH_CASE_VERSION", TOUCH_PROBE_CASE_VERSION)
            && has("CYCLES_REQUESTED", "100")
            && has("CYCLES_PASSED", "100")
            && has("XBOX_FEEDBACK", "PASS")
            && has("DS4_FEEDBACK", "PASS")
            && has("ROUTE_ISOLATION", "PASS")
            && has("DS4_TOUCH", "PASS")
            && has("GATE", "PASS")
            && has("PROBE_EXIT_CODE", "0")
    }

    fn verified_ds4_touch_probe() -> Option<std::path::PathBuf> {
        let driver_version = GamepadManager::driver_version()?;
        let architecture = match std::env::consts::ARCH {
            "x86_64" => "x64",
            "x86" => "x86",
            "aarch64" => "arm64",
            other => other,
        };
        let mut directory = std::path::PathBuf::from(std::env::var_os("LOCALAPPDATA")?);
        directory.push("NexusPad");
        directory.push("debug");
        directory.push("vigem-rumble-probe");
        let mut candidates = std::fs::read_dir(directory)
            .ok()?
            .filter_map(Result::ok)
            .map(|entry| entry.path())
            .filter(|path| {
                path.file_name()
                    .and_then(|name| name.to_str())
                    .is_some_and(|name| {
                        name.starts_with("probe_") && name.ends_with("_100cycles.log")
                    })
            })
            .collect::<Vec<_>>();
        candidates.sort_unstable_by(|left, right| right.file_name().cmp(&left.file_name()));
        candidates.into_iter().find(|path| {
            std::fs::read_to_string(path).ok().is_some_and(|contents| {
                touch_probe_record_matches(
                    &contents,
                    &driver_version,
                    env!("CARGO_PKG_VERSION"),
                    architecture,
                )
            })
        })
    }

    pub struct GamepadManager {
        client: usize,
        target: usize,
        kind: Option<TargetKind>,
        callback_context: Box<XboxCallbackContext>,
        source: Option<Arc<LatestRumble>>,
        feedback_worker: Option<JoinHandle<()>>,
        ds4_stop: Option<Arc<AtomicBool>>,
        ds4_worker: Option<JoinHandle<()>>,
        ds4_input: Option<Arc<LatestDs4Input>>,
        ds4_input_worker: Option<JoinHandle<()>>,
        submit_count: Arc<AtomicU64>,
    }

    impl GamepadManager {
        pub fn new() -> Self {
            Self {
                client: 0,
                target: 0,
                kind: None,
                callback_context: Box::new(XboxCallbackContext::new()),
                source: None,
                feedback_worker: None,
                ds4_stop: None,
                ds4_worker: None,
                ds4_input: None,
                ds4_input_worker: None,
                submit_count: Arc::new(AtomicU64::new(0)),
            }
        }

        pub fn is_installed() -> bool {
            unsafe {
                let client = vigem_native::vigem_alloc();
                if client.is_null() {
                    return false;
                }
                let result = vigem_native::vigem_connect(client);
                if vigem_native::succeeded(result) {
                    vigem_native::vigem_disconnect(client);
                }
                vigem_native::vigem_free(client);
                vigem_native::succeeded(result)
            }
        }

        pub fn driver_version() -> Option<String> {
            use std::os::windows::process::CommandExt;
            use std::process::Command;

            const CREATE_NO_WINDOW: u32 = 0x08000000;

            // Reading Win32_PnPSignedDriver can require elevated WMI access on
            // otherwise supported systems. The installed driver file exposes
            // the same version without requiring administrator privileges.
            let script = r#"(Get-Item -LiteralPath (Join-Path $env:windir 'System32\drivers\ViGEmBus.sys')).VersionInfo.FileVersion"#;
            let output = Command::new("powershell")
                .args(["-NoProfile", "-NonInteractive", "-Command", script])
                .creation_flags(CREATE_NO_WINDOW)
                .output()
                .ok()?;
            let version = String::from_utf8_lossy(&output.stdout).trim().to_string();
            (!version.is_empty()).then_some(version)
        }

        pub fn ds4_touch_available() -> bool {
            verified_ds4_touch_probe().is_some()
        }

        pub fn create_xbox(&mut self, sink: RumbleSink) -> Result<()> {
            self.create(TargetKind::Xbox, sink)
        }

        pub fn create_ds4(&mut self, sink: RumbleSink) -> Result<()> {
            self.create(TargetKind::Ds4, sink)
        }

        fn create(&mut self, kind: TargetKind, sink: RumbleSink) -> Result<()> {
            self.destroy();
            self.submit_count.store(0, Ordering::Relaxed);
            let (client, target) = connect_target(kind)?;
            let source = Arc::new(LatestRumble::default());
            let feedback_worker = start_feedback_worker(source.clone(), sink);

            match kind {
                TargetKind::Xbox => {
                    self.callback_context.activate(target, &source);
                    let result = unsafe {
                        vigem_native::vigem_target_x360_register_notification(
                            client,
                            target,
                            Some(xbox_notification),
                            self.callback_context.as_mut() as *mut XboxCallbackContext
                                as *mut c_void,
                        )
                    };
                    if !vigem_native::succeeded(result) {
                        self.callback_context.deactivate();
                        source.stop();
                        let _ = feedback_worker.join();
                        unsafe {
                            let _ = vigem_native::vigem_target_remove(client, target);
                            vigem_native::vigem_target_free(target);
                            vigem_native::vigem_disconnect(client);
                            vigem_native::vigem_free(client);
                        }
                        return Err(anyhow!(
                            "Xbox feedback registration failed: {}",
                            vigem_native::error_string(result)
                        ));
                    }
                }
                TargetKind::Ds4 => {
                    let stop = Arc::new(AtomicBool::new(false));
                    let stop_worker = stop.clone();
                    let source_worker = source.clone();
                    let client_addr = client as usize;
                    let target_addr = target as usize;
                    let worker_result = thread::Builder::new()
                        .name("nexuspad-ds4-feedback".into())
                        .spawn(move || {
                            while !stop_worker.load(Ordering::Acquire) {
                                let mut report = Ds4OutputBuffer::default();
                                let error = unsafe {
                                    vigem_native::vigem_target_ds4_await_output_report_timeout(
                                        client_addr as ClientHandle,
                                        target_addr as TargetHandle,
                                        DS4_WAIT_MS,
                                        &mut report,
                                    )
                                };
                                if vigem_native::succeeded(error) {
                                    source_worker.publish(MotorState {
                                        large: report.buffer[5],
                                        small: report.buffer[4],
                                    });
                                } else if error != vigem_native::VIGEM_ERROR_TIMED_OUT
                                    && !stop_worker.load(Ordering::Acquire)
                                {
                                    warn!(
                                        "DS4 output report failed: {}",
                                        vigem_native::error_string(error)
                                    );
                                    break;
                                }
                            }
                        });
                    let worker = match worker_result {
                        Ok(worker) => worker,
                        Err(error) => {
                            stop.store(true, Ordering::Release);
                            source.stop();
                            let _ = feedback_worker.join();
                            unsafe {
                                let _ = vigem_native::vigem_target_remove(client, target);
                                vigem_native::vigem_target_free(target);
                                vigem_native::vigem_disconnect(client);
                                vigem_native::vigem_free(client);
                            }
                            return Err(anyhow!("Failed to spawn DS4 feedback worker: {error}"));
                        }
                    };
                    self.ds4_stop = Some(stop);
                    self.ds4_worker = Some(worker);

                    let input = Arc::new(LatestDs4Input::default());
                    let input_worker = match start_ds4_input_worker(
                        input.clone(),
                        client,
                        target,
                        self.submit_count.clone(),
                    ) {
                        Ok(worker) => worker,
                        Err(error) => {
                            if let Some(stop) = self.ds4_stop.take() {
                                stop.store(true, Ordering::Release);
                            }
                            if let Some(worker) = self.ds4_worker.take() {
                                let _ = worker.join();
                            }
                            source.stop();
                            let _ = feedback_worker.join();
                            unsafe {
                                let _ = vigem_native::vigem_target_remove(client, target);
                                vigem_native::vigem_target_free(target);
                                vigem_native::vigem_disconnect(client);
                                vigem_native::vigem_free(client);
                            }
                            return Err(anyhow!("Failed to spawn DS4 input worker: {error}"));
                        }
                    };
                    self.ds4_input = Some(input);
                    self.ds4_input_worker = Some(input_worker);
                }
            }

            self.client = client as usize;
            self.target = target as usize;
            self.kind = Some(kind);
            self.source = Some(source);
            self.feedback_worker = Some(feedback_worker);
            info!(
                "Virtual {} gamepad created with feedback enabled",
                match kind {
                    TargetKind::Xbox => "Xbox 360",
                    TargetKind::Ds4 => "DS4",
                }
            );
            Ok(())
        }

        pub fn update(
            &mut self,
            lx: f64,
            ly: f64,
            rx: f64,
            ry: f64,
            lt: f64,
            rt: f64,
            buttons: u32,
        ) -> Result<()> {
            self.update_raw(
                (lx.clamp(-1.0, 1.0) * 32767.0) as i16,
                (ly.clamp(-1.0, 1.0) * 32767.0) as i16,
                (rx.clamp(-1.0, 1.0) * 32767.0) as i16,
                (ry.clamp(-1.0, 1.0) * 32767.0) as i16,
                (lt.clamp(0.0, 1.0) * 255.0) as u8,
                (rt.clamp(0.0, 1.0) * 255.0) as u8,
                buttons as u16,
            )
        }

        pub fn update_binary(&mut self, state: &GamepadStateBinary) -> Result<()> {
            if self.kind == Some(TargetKind::Ds4) {
                let source = self
                    .ds4_input
                    .as_ref()
                    .ok_or_else(|| anyhow!("DS4 input worker is unavailable"))?;
                source.publish_gamepad(*state);
                return Ok(());
            }
            self.update_raw(
                state.lx,
                state.ly,
                state.rx,
                state.ry,
                state.lt,
                state.rt,
                state.buttons,
            )
        }

        pub fn update_motion(&mut self, sample: &MotionSampleV1) -> Result<bool> {
            if self.client == 0 || self.target == 0 {
                return Err(anyhow!("No gamepad created"));
            }
            if self.kind != Some(TargetKind::Ds4) {
                return Ok(false);
            }
            let source = self
                .ds4_input
                .as_ref()
                .ok_or_else(|| anyhow!("DS4 input worker is unavailable"))?;
            Ok(source.publish_motion(*sample))
        }

        pub fn update_touch(&mut self, sample: &TouchSampleV1) -> Result<bool> {
            if self.client == 0 || self.target == 0 {
                return Err(anyhow!("No gamepad created"));
            }
            if self.kind != Some(TargetKind::Ds4) {
                return Ok(false);
            }
            let source = self
                .ds4_input
                .as_ref()
                .ok_or_else(|| anyhow!("DS4 input worker is unavailable"))?;
            Ok(source.publish_touch(*sample))
        }

        pub fn update_raw(
            &mut self,
            lx: i16,
            ly: i16,
            rx: i16,
            ry: i16,
            lt: u8,
            rt: u8,
            buttons: u16,
        ) -> Result<()> {
            if self.client == 0 || self.target == 0 {
                return Err(anyhow!("No gamepad created"));
            }
            let client = self.client as ClientHandle;
            let target = self.target as TargetHandle;
            let error = match self.kind {
                Some(TargetKind::Xbox) => {
                    let report = XusbReport {
                        buttons: map_buttons_xbox(buttons as u32),
                        left_trigger: lt,
                        right_trigger: rt,
                        thumb_lx: lx,
                        thumb_ly: ly.saturating_neg(),
                        thumb_rx: rx,
                        thumb_ry: ry.saturating_neg(),
                    };
                    unsafe { vigem_native::vigem_target_x360_update(client, target, report) }
                }
                Some(TargetKind::Ds4) => {
                    let source = self
                        .ds4_input
                        .as_ref()
                        .ok_or_else(|| anyhow!("DS4 input worker is unavailable"))?;
                    source.publish_gamepad(GamepadStateBinary {
                        lx,
                        ly,
                        rx,
                        ry,
                        lt,
                        rt,
                        buttons,
                        gyro_flag: 0,
                        sample_time_micros: None,
                    });
                    return Ok(());
                }
                None => return Err(anyhow!("No gamepad created")),
            };
            if vigem_native::succeeded(error) {
                self.submit_count.fetch_add(1, Ordering::Relaxed);
                Ok(())
            } else {
                Err(anyhow!(
                    "ViGEm update failed: {}",
                    vigem_native::error_string(error)
                ))
            }
        }

        pub fn destroy(&mut self) {
            if self.target == 0 || self.client == 0 {
                return;
            }
            let client = self.client as ClientHandle;
            let target = self.target as TargetHandle;

            match self.kind {
                Some(TargetKind::Xbox) => {
                    self.callback_context.deactivate();
                    unsafe { vigem_native::vigem_target_x360_unregister_notification(target) };
                }
                Some(TargetKind::Ds4) => {
                    if let Some(source) = self.ds4_input.take() {
                        source.stop();
                    }
                    if let Some(worker) = self.ds4_input_worker.take() {
                        let _ = worker.join();
                    }
                    if let Some(stop) = self.ds4_stop.take() {
                        stop.store(true, Ordering::Release);
                    }
                    if let Some(worker) = self.ds4_worker.take() {
                        let _ = worker.join();
                    }
                }
                None => {}
            }

            if let Some(source) = self.source.take() {
                source.stop();
            }
            if let Some(worker) = self.feedback_worker.take() {
                let _ = worker.join();
            }

            unsafe {
                let remove = vigem_native::vigem_target_remove(client, target);
                if !vigem_native::succeeded(remove) {
                    warn!(
                        "ViGEm target remove failed: {}",
                        vigem_native::error_string(remove)
                    );
                }
                vigem_native::vigem_target_free(target);
                vigem_native::vigem_disconnect(client);
                vigem_native::vigem_free(client);
            }

            self.client = 0;
            self.target = 0;
            self.kind = None;
            info!("Virtual gamepad destroyed");
        }

        pub fn submit_count(&self) -> u64 {
            self.submit_count.load(Ordering::Relaxed)
        }

        /// 当前虚拟手柄类型（供诊断面板显示「Xbox / DualShock 4 / 未创建」）。
        pub fn kind_name(&self) -> &'static str {
            match self.kind {
                Some(TargetKind::Xbox) => "xbox",
                Some(TargetKind::Ds4) => "ds4",
                None => "none",
            }
        }
    }

    impl Drop for GamepadManager {
        fn drop(&mut self) {
            self.destroy();
        }
    }

    #[cfg(test)]
    mod tests {
        use super::*;
        use std::sync::mpsc;

        #[test]
        fn feedback_worker_keeps_trailing_value_and_prioritizes_stop() {
            let source = Arc::new(LatestRumble::default());
            let (tx, rx) = mpsc::channel();
            let sink: RumbleSink = Arc::new(move |packet| tx.send(packet).is_ok());
            let worker = start_feedback_worker(source.clone(), sink);

            source.publish(MotorState {
                large: 10,
                small: 20,
            });
            let onset = rx.recv_timeout(Duration::from_millis(100)).unwrap();
            assert_eq!((onset.large_motor, onset.small_motor), (10, 20));

            source.publish(MotorState {
                large: 30,
                small: 40,
            });
            source.publish(MotorState {
                large: 50,
                small: 60,
            });
            let trailing = rx.recv_timeout(Duration::from_millis(100)).unwrap();
            assert_eq!((trailing.large_motor, trailing.small_motor), (50, 60));

            source.publish(MotorState::default());
            let stop = rx.recv_timeout(Duration::from_millis(100)).unwrap();
            assert_eq!(
                (stop.large_motor, stop.small_motor, stop.lease_ms),
                (0, 0, 0)
            );

            source.stop();
            worker.join().unwrap();
        }

        #[test]
        fn ds4_input_state_is_latest_wins_and_rejects_old_motion() {
            let source = LatestDs4Input::default();
            let first = GamepadStateBinary {
                lx: 1,
                ly: 2,
                rx: 3,
                ry: 4,
                lt: 5,
                rt: 6,
                buttons: 7,
                gyro_flag: 1,
                sample_time_micros: None,
            };
            let mut latest = first;
            latest.rx = 30;
            source.publish_gamepad(first);
            source.publish_gamepad(latest);

            let sample = MotionSampleV1 {
                flags: 1,
                sequence: 10,
                sample_time_micros: 20,
                gyro: [1.0, 2.0, 3.0],
                acceleration: [4.0, 5.0, 6.0],
                calibration: 2,
                precision: 1,
            };
            assert!(source.publish_motion(sample));
            assert!(!source.publish_motion(sample));
            let mut old = sample;
            old.sequence = 9;
            assert!(!source.publish_motion(old));

            let inner = source.inner.lock().unwrap();
            assert_eq!(inner.gamepad.expect("gamepad").rx, 30);
            assert_eq!(inner.motion.expect("motion").sequence, 10);
            drop(inner);

            let mut disabled = latest;
            disabled.gyro_flag = 0;
            source.publish_gamepad(disabled);
            assert!(source.inner.lock().unwrap().motion.is_none());
        }

        #[test]
        fn ds4_touch_is_latest_wins_and_watchdog_releases_without_tick_advances() {
            let source = LatestDs4Input::default();
            let sample = TouchSampleV1 {
                sequence: 10,
                sample_time_micros: 20,
                slots: [
                    crate::codec::TouchPointV1 {
                        active: true,
                        tracking_id: 42,
                        x: 100,
                        y: 200,
                    },
                    crate::codec::TouchPointV1 {
                        active: false,
                        tracking_id: 7,
                        x: 300,
                        y: 400,
                    },
                ],
                touchpad_button_down: true,
                force_release: false,
            };
            assert!(source.publish_touch(sample));
            assert!(!source.publish_touch(sample));

            let mut inner = source.inner.lock().unwrap();
            let mut report = ds4_extended_report(GamepadStateBinary {
                lx: 0,
                ly: 0,
                rx: 0,
                ry: 0,
                lt: 0,
                rt: 0,
                buttons: 1 << 14,
                gyro_flag: 0,
                sample_time_micros: None,
            });
            inner.touch_history.apply_to_report(&mut report);
            let count = report.touch_packet_count;
            assert_eq!(count, 1);
            assert_eq!(report.special, 0x03);
            inner.touch_history.apply_to_report(&mut report);
            assert_eq!(report.touch_packet_count, count);

            let before_expiry = inner.last_touch_update.unwrap();
            assert!(!LatestDs4Input::expire_touch_at(
                &mut inner,
                before_expiry + DS4_TOUCH_WATCHDOG - Duration::from_millis(1)
            ));
            assert!(LatestDs4Input::expire_touch_at(
                &mut inner,
                before_expiry + DS4_TOUCH_WATCHDOG
            ));
            let mut released = ds4_extended_report(GamepadStateBinary {
                lx: 0,
                ly: 0,
                rx: 0,
                ry: 0,
                lt: 0,
                rt: 0,
                buttons: 1 << 14,
                gyro_flag: 0,
                sample_time_micros: None,
            });
            inner.touch_history.apply_to_report(&mut released);
            assert_eq!(released.touch_packet_count, 2);
            assert_eq!(released.special, 0x01);
            assert!(released
                .current_touch
                .points()
                .unwrap()
                .iter()
                .all(|point| !point.active));
            assert!(!LatestDs4Input::expire_touch_at(
                &mut inner,
                before_expiry + DS4_TOUCH_WATCHDOG * 2
            ));
        }

        #[test]
        fn touch_probe_record_requires_exact_runtime_and_all_pass_markers() {
            let valid = concat!(
                "DRIVER_FILE_VERSION=1.21.442.0\n",
                "SDK_COMMIT=b66d02d57e32cc8595369c53418b843e958649b4\n",
                "APPLICATION_VERSION=0.9.6\n",
                "ARCHITECTURE=x64\n",
                "TOUCH_CASE_VERSION=ds4-touch-v1.1\n",
                "CYCLES_REQUESTED=100\nCYCLES_PASSED=100\n",
                "XBOX_FEEDBACK=PASS\nDS4_FEEDBACK=PASS\n",
                "ROUTE_ISOLATION=PASS\nDS4_TOUCH=PASS\nGATE=PASS\nPROBE_EXIT_CODE=0\n",
            );
            assert!(touch_probe_record_matches(
                valid,
                "1.21.442.0",
                "0.9.6",
                "x64"
            ));
            assert!(!touch_probe_record_matches(
                &valid.replace("DS4_TOUCH=PASS", "DS4_TOUCH=FAIL"),
                "1.21.442.0",
                "0.9.6",
                "x64"
            ));
            assert!(!touch_probe_record_matches(
                valid, "1.22.0.0", "0.9.6", "x64"
            ));
            assert!(!touch_probe_record_matches(
                valid,
                "1.21.442.0",
                "0.9.7",
                "x64"
            ));
        }
    }

    fn map_buttons_xbox(buttons: u32) -> u16 {
        let mut out = 0u16;
        if buttons & (1 << 0) != 0 {
            out |= 0x1000;
        }
        if buttons & (1 << 1) != 0 {
            out |= 0x2000;
        }
        if buttons & (1 << 2) != 0 {
            out |= 0x4000;
        }
        if buttons & (1 << 3) != 0 {
            out |= 0x8000;
        }
        if buttons & (1 << 4) != 0 {
            out |= 0x0001;
        }
        if buttons & (1 << 5) != 0 {
            out |= 0x0002;
        }
        if buttons & (1 << 6) != 0 {
            out |= 0x0004;
        }
        if buttons & (1 << 7) != 0 {
            out |= 0x0008;
        }
        if buttons & (1 << 8) != 0 {
            out |= 0x0100;
        }
        if buttons & (1 << 9) != 0 {
            out |= 0x0200;
        }
        if buttons & (1 << 10) != 0 {
            out |= 0x0040;
        }
        if buttons & (1 << 11) != 0 {
            out |= 0x0080;
        }
        if buttons & (1 << 12) != 0 {
            out |= 0x0020;
        }
        if buttons & (1 << 13) != 0 {
            out |= 0x0010;
        }
        if buttons & (1 << 14) != 0 {
            out |= 0x0400;
        }
        out
    }

    fn axis_i16_to_u8(value: i16) -> u8 {
        let normalized = (value as i32 + 32768).clamp(0, 65535);
        ((normalized * 255 + 32767) / 65535) as u8
    }

    fn map_buttons_ds4(buttons: u32, lt: u8, rt: u8) -> u16 {
        let up = buttons & (1 << 4) != 0;
        let down = buttons & (1 << 5) != 0;
        let left = buttons & (1 << 6) != 0;
        let right = buttons & (1 << 7) != 0;
        let dpad = match (up, down, left, right) {
            (true, false, false, true) => 1,
            (false, false, false, true) => 2,
            (false, true, false, true) => 3,
            (false, true, false, false) => 4,
            (false, true, true, false) => 5,
            (false, false, true, false) => 6,
            (true, false, true, false) => 7,
            (true, false, false, false) => 0,
            _ => 8,
        };
        let mut out = dpad;
        if buttons & (1 << 2) != 0 {
            out |= 1 << 4;
        }
        if buttons & (1 << 0) != 0 {
            out |= 1 << 5;
        }
        if buttons & (1 << 1) != 0 {
            out |= 1 << 6;
        }
        if buttons & (1 << 3) != 0 {
            out |= 1 << 7;
        }
        if buttons & (1 << 8) != 0 {
            out |= 1 << 8;
        }
        if buttons & (1 << 9) != 0 {
            out |= 1 << 9;
        }
        if lt > 0 {
            out |= 1 << 10;
        }
        if rt > 0 {
            out |= 1 << 11;
        }
        if buttons & (1 << 12) != 0 {
            out |= 1 << 12;
        }
        if buttons & (1 << 13) != 0 {
            out |= 1 << 13;
        }
        if buttons & (1 << 10) != 0 {
            out |= 1 << 14;
        }
        if buttons & (1 << 11) != 0 {
            out |= 1 << 15;
        }
        out
    }

    fn ds4_basic_report(state: GamepadStateBinary) -> Ds4Report {
        let mut report = Ds4Report {
            thumb_lx: axis_i16_to_u8(state.lx),
            thumb_ly: axis_i16_to_u8(state.ly),
            thumb_rx: axis_i16_to_u8(state.rx),
            thumb_ry: axis_i16_to_u8(state.ry),
            buttons: map_buttons_ds4(state.buttons as u32, state.lt, state.rt),
            special: 0,
            trigger_l: state.lt,
            trigger_r: state.rt,
        };
        if state.buttons & (1 << 14) != 0 {
            report.special |= 0x01;
        }
        report
    }

    fn ds4_extended_report(state: GamepadStateBinary) -> Ds4ReportEx {
        let basic = ds4_basic_report(state);
        Ds4ReportEx {
            thumb_lx: basic.thumb_lx,
            thumb_ly: basic.thumb_ly,
            thumb_rx: basic.thumb_rx,
            thumb_ry: basic.thumb_ry,
            buttons: basic.buttons,
            special: basic.special,
            trigger_l: basic.trigger_l,
            trigger_r: basic.trigger_r,
            ..Ds4ReportEx::default()
        }
    }
}

#[cfg(target_os = "windows")]
pub use windows_impl::GamepadManager;

#[cfg(not(target_os = "windows"))]
pub struct GamepadManager;

#[cfg(not(target_os = "windows"))]
impl GamepadManager {
    pub fn new() -> Self {
        Self
    }
    pub fn is_installed() -> bool {
        false
    }
    pub fn driver_version() -> Option<String> {
        None
    }
    pub fn ds4_touch_available() -> bool {
        false
    }
    pub fn create_xbox(&mut self, _sink: RumbleSink) -> Result<()> {
        Err(anyhow::anyhow!("Virtual gamepad only supported on Windows"))
    }
    pub fn create_ds4(&mut self, _sink: RumbleSink) -> Result<()> {
        Err(anyhow::anyhow!("Virtual gamepad only supported on Windows"))
    }
    pub fn update(
        &mut self,
        _lx: f64,
        _ly: f64,
        _rx: f64,
        _ry: f64,
        _lt: f64,
        _rt: f64,
        _buttons: u32,
    ) -> Result<()> {
        Ok(())
    }
    pub fn update_binary(&mut self, _state: &GamepadStateBinary) -> Result<()> {
        Ok(())
    }
    pub fn update_motion(&mut self, _sample: &MotionSampleV1) -> Result<bool> {
        Ok(false)
    }
    pub fn update_touch(&mut self, _sample: &TouchSampleV1) -> Result<bool> {
        Ok(false)
    }
    pub fn submit_count(&self) -> u64 {
        0
    }
    pub fn destroy(&mut self) {}
}
