//! Windows IME handler via Imm32 API.
//!
//! - `get_ime_status()`: uses `GetForegroundWindow` + `ImmGetContext` +
//!   `ImmGetConversionStatus` + `IME_CMODE_NATIVE` to precisely detect Chinese mode.
//! - `toggle_ime()`: simulates LShift via keybd_event (default), or custom keys via SendInput.

use tracing::{info, warn};

use super::PlatformHandler;

// ─── Windows FFI declarations ─────────────────────────────
type HIMC = isize;
type HWND = isize;

#[link(name = "user32")]
extern "system" {
    fn GetForegroundWindow() -> HWND;
    fn GetWindow(hWnd: HWND, uCmd: u32) -> HWND;
    fn IsWindowVisible(hWnd: HWND) -> i32;
    fn keybd_event(bVk: u8, bScan: u8, dwFlags: u32, dwExtraInfo: usize);
    fn SendInput(cInputs: u32, pInputs: *const INPUT, cbSize: i32) -> u32;
    fn MapVirtualKeyW(uCode: u32, uMapType: u32) -> u32;
}

#[link(name = "imm32")]
extern "system" {
    fn ImmGetContext(hWnd: HWND) -> HIMC;
    fn ImmReleaseContext(hWnd: HWND, hIMC: HIMC) -> i32;
    fn ImmGetOpenStatus(hIMC: HIMC) -> i32;
    fn ImmGetConversionStatus(
        hIMC: HIMC,
        lpfdwConversion: *mut u32,
        lpfdwSentence: *mut u32,
    ) -> i32;
}

// ─── SendInput FFI types ─────────────────────────────────
const INPUT_KEYBOARD: u32 = 1;
const KEYEVENTF_KEYUP: u32 = 0x0002;
const KEYEVENTF_EXTENDEDKEY: u32 = 0x0001;
const IME_CMODE_NATIVE: u32 = 0x0001;
const GW_HWNDNEXT: u32 = 2;

// Extended keys that need KEYEVENTF_EXTENDEDKEY flag
const EXTENDED_KEYS: &[u8] = &[
    0x25, 0x26, 0x27, 0x28, // arrow keys
    0x24, 0x23, 0x2D, 0x2E, // Home, End, Insert, Delete
    0x5B, 0x5C, 0x5D, // LWin, RWin, Apps
    0x6A, 0x6B, 0x6F, // Multiply, Add, Divide
    0x90, // NumLock
];

#[repr(C)]
#[derive(Clone, Copy)]
struct KEYBDINPUT {
    wVk: u16,
    wScan: u16,
    dwFlags: u32,
    time: u32,
    dwExtraInfo: usize,
}

#[repr(C)]
#[derive(Clone, Copy)]
union INPUT_UNION {
    ki: std::mem::ManuallyDrop<KEYBDINPUT>,
    // INPUT contains a union whose largest Windows member is MOUSEINPUT.
    // Keeping the full union size makes INPUT 40 bytes on 64-bit Windows.
    _pad: [u8; 32],
}

#[repr(C)]
#[derive(Clone, Copy)]
struct INPUT {
    type_: u32,
    union_: INPUT_UNION,
}

/// Map common key name strings to Windows virtual key codes.
fn key_name_to_vk(name: &str) -> Option<u8> {
    let lower = name.trim().to_lowercase();
    match lower.as_str() {
        "win" | "windows" | "lwin" => Some(0x5B),
        "rwin" => Some(0x5C),
        "shift" | "lshift" => Some(0x10),
        "rshift" => Some(0xA1),
        "ctrl" | "lctrl" | "control" => Some(0x11),
        "rctrl" => Some(0xA3),
        "alt" | "lalt" => Some(0x12),
        "ralt" => Some(0xA5),
        "space" => Some(0x20),
        "capslock" | "caps_lock" => Some(0x14),
        "tab" => Some(0x09),
        "enter" | "return" => Some(0x0D),
        "escape" | "esc" => Some(0x1B),
        "backspace" => Some(0x08),
        "delete" | "del" => Some(0x2E),
        "insert" | "ins" => Some(0x2D),
        "home" => Some(0x24),
        "end" => Some(0x23),
        "pageup" | "page_up" => Some(0x21),
        "pagedown" | "page_down" => Some(0x22),
        "up" => Some(0x26),
        "down" => Some(0x28),
        "left" => Some(0x25),
        "right" => Some(0x27),
        "semicolon" => Some(0xBA),
        "equal" => Some(0xBB),
        "comma" => Some(0xBC),
        "minus" => Some(0xBD),
        "period" => Some(0xBE),
        "slash" => Some(0xBF),
        "grave" => Some(0xC0),
        "bracketleft" => Some(0xDB),
        "backslash" => Some(0xDC),
        "bracketright" => Some(0xDD),
        "quote" => Some(0xDE),
        "f1" => Some(0x70),
        "f2" => Some(0x71),
        "f3" => Some(0x72),
        "f4" => Some(0x73),
        "f5" => Some(0x74),
        "f6" => Some(0x75),
        "f7" => Some(0x76),
        "f8" => Some(0x77),
        "f9" => Some(0x78),
        "f10" => Some(0x79),
        "f11" => Some(0x7A),
        "f12" => Some(0x7B),
        // Single letters
        c if c.len() == 1 => {
            let ch = c.chars().next().unwrap();
            if ch.is_ascii_alphanumeric() || ch == ' ' {
                Some(ch.to_ascii_uppercase() as u8)
            } else {
                None
            }
        }
        _ => None,
    }
}

/// Build a SendInput KEYDOWN event for a given VK code.
fn make_key_input(vk: u8, key_up: bool) -> INPUT {
    let scan = unsafe { MapVirtualKeyW(vk as u32, 0) };
    let mut flags = if key_up { KEYEVENTF_KEYUP } else { 0 };
    if EXTENDED_KEYS.contains(&vk) {
        flags |= KEYEVENTF_EXTENDEDKEY;
    }
    INPUT {
        type_: INPUT_KEYBOARD,
        union_: INPUT_UNION {
            ki: std::mem::ManuallyDrop::new(KEYBDINPUT {
                wVk: vk as u16,
                wScan: scan as u16,
                dwFlags: flags,
                time: 0,
                dwExtraInfo: 0,
            }),
        },
    }
}

/// Simulate a key combo via SendInput. Keys is a "+" separated string like "ctrl+space".
fn send_key_combo(keys: &str) -> bool {
    let parts: Vec<&str> = keys.split('+').map(|s| s.trim()).collect();
    let mut vks: Vec<u8> = Vec::new();
    for part in &parts {
        if let Some(vk) = key_name_to_vk(part) {
            vks.push(vk);
        } else {
            warn!("Unknown key name '{}' in combo '{}', skipping", part, keys);
        }
    }
    if vks.is_empty() {
        warn!("No valid keys in combo '{}'", keys);
        return false;
    }

    // Build events: all key-down in order, then all key-up in reverse order
    let mut events: Vec<INPUT> = Vec::new();
    for &vk in &vks {
        events.push(make_key_input(vk, false));
    }
    for &vk in vks.iter().rev() {
        events.push(make_key_input(vk, true));
    }

    let sent = unsafe {
        SendInput(
            events.len() as u32,
            events.as_ptr(),
            std::mem::size_of::<INPUT>() as i32,
        )
    };
    if sent != events.len() as u32 {
        warn!(
            "SendInput only sent {}/{} events for combo '{}'",
            sent,
            events.len(),
            keys
        );
        return false;
    }
    info!("SendInput: simulated key combo '{}'", keys);
    true
}

/// Check if a window has a Chinese IME active.
/// Returns Some("ZH") or Some("EN") if the window has an IME context, None otherwise.
fn check_window_ime(hwnd: HWND) -> Option<String> {
    if hwnd == 0 {
        return None;
    }
    unsafe {
        let himc = ImmGetContext(hwnd);
        if himc == 0 {
            return None;
        }
        let is_open = ImmGetOpenStatus(himc);
        if is_open == 0 {
            ImmReleaseContext(hwnd, himc);
            return Some("EN".to_string());
        }
        let mut conversion: u32 = 0;
        let mut _sentence: u32 = 0;
        let ok = ImmGetConversionStatus(himc, &mut conversion, &mut _sentence);
        ImmReleaseContext(hwnd, himc);
        if ok != 0 && (conversion & IME_CMODE_NATIVE) != 0 {
            Some("ZH".to_string())
        } else {
            Some("EN".to_string())
        }
    }
}

/// 实际的 IME 状态探测（在 get_ime_status 的超时线程内执行）。
fn ime_status_impl() -> String {
    // 1. Try the foreground window first
    let fg = unsafe { GetForegroundWindow() };
    if let Some(status) = check_window_ime(fg) {
        info!("IME status from foreground window: {}", status);
        return status;
    }

    // 2. Walk the Z-order to find a visible window with an IME context
    //    (the foreground window might be a console/terminal without IME)
    let mut hwnd = unsafe { GetWindow(fg, GW_HWNDNEXT) };
    let mut checked = 0;
    while hwnd != 0 && checked < 10 {
        if unsafe { IsWindowVisible(hwnd) } != 0 {
            if let Some(status) = check_window_ime(hwnd) {
                info!("IME status from Z-order window #{}: {}", checked, status);
                return status;
            }
        }
        hwnd = unsafe { GetWindow(hwnd, GW_HWNDNEXT) };
        checked += 1;
    }

    warn!("No window with IME context found, defaulting EN");
    "EN".to_string()
}

pub struct WindowsHandler;

impl PlatformHandler for WindowsHandler {
    fn get_ime_status(&self) -> String {
        // IMM32 的 ImmGetContext 跨进程查询目标窗口的输入上下文，目标线程繁忙时
        // 可能阻塞数十秒（经典 IMM32 挂起）。探测放到独立线程并限制 500ms，
        // 超时返回缓存/默认 EN；单飞标志避免挂起时线程泄漏。
        static IN_FLIGHT: std::sync::atomic::AtomicBool = std::sync::atomic::AtomicBool::new(false);
        if IN_FLIGHT
            .compare_exchange(
                false,
                true,
                std::sync::atomic::Ordering::SeqCst,
                std::sync::atomic::Ordering::SeqCst,
            )
            .is_err()
        {
            return "EN".to_string();
        }

        let (tx, rx) = std::sync::mpsc::channel::<String>();
        std::thread::spawn(move || {
            let _ = tx.send(ime_status_impl());
            IN_FLIGHT.store(false, std::sync::atomic::Ordering::SeqCst);
        });
        rx.recv_timeout(std::time::Duration::from_millis(500))
            .unwrap_or_else(|_| "EN".to_string())
    }

    fn toggle_ime(&self, custom_keys: Option<&str>) {
        if let Some(keys) = custom_keys {
            send_key_combo(keys);
        } else {
            // Default: simulate LShift press+release
            // Most Chinese IMEs on Windows use Shift to toggle
            unsafe {
                keybd_event(0xA0, 0, 0, 0); // LShift down
                keybd_event(0xA0, 0, KEYEVENTF_KEYUP, 0); // LShift up
            }
            info!("Windows IME toggle: simulated LShift");
        }
    }

    fn send_key_combo(&self, keys: &str) -> bool {
        send_key_combo(keys)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn input_matches_windows_x64_abi() {
        #[cfg(target_pointer_width = "64")]
        assert_eq!(std::mem::size_of::<INPUT>(), 40);
    }

    #[test]
    fn maps_three_finger_shortcut_keys() {
        for key in ["win", "alt", "shift", "Tab", "d"] {
            assert!(key_name_to_vk(key).is_some(), "missing key mapping: {key}");
        }
    }

    #[test]
    fn maps_physical_symbol_keys_for_ime_input() {
        for key in [
            "semicolon",
            "equal",
            "comma",
            "minus",
            "period",
            "slash",
            "grave",
            "bracketleft",
            "backslash",
            "bracketright",
            "quote",
        ] {
            assert!(key_name_to_vk(key).is_some(), "missing OEM key: {key}");
        }
    }
}
