//! Windows native WinUSB backend for Android Open Accessory.
//!
//! This is used only after the phone has entered AOA mode. It opens the
//! WinUSB-bound AOA interface directly instead of asking libusb to open the
//! composite parent device, which is unreliable for 18D1:2D01 on Windows.

use std::collections::HashSet;
use std::ffi::c_void;
use std::mem::size_of;
use std::time::Duration;

use anyhow::{anyhow, Result};
use tracing::{info, warn};
use windows::core::{GUID, PCWSTR};
use windows::Win32::Devices::DeviceAndDriverInstallation::{
    SetupDiDestroyDeviceInfoList, SetupDiEnumDeviceInterfaces, SetupDiGetClassDevsW,
    SetupDiGetDeviceInterfaceDetailW, DIGCF_DEVICEINTERFACE, DIGCF_PRESENT, HDEVINFO,
    SP_DEVICE_INTERFACE_DATA, SP_DEVICE_INTERFACE_DETAIL_DATA_W,
};
use windows::Win32::Devices::Usb::{
    UsbdPipeTypeBulk, WinUsb_Free, WinUsb_Initialize, WinUsb_QueryInterfaceSettings,
    WinUsb_QueryPipe, WinUsb_ReadPipe, WinUsb_SetPipePolicy, WinUsb_WritePipe,
    PIPE_TRANSFER_TIMEOUT, USB_INTERFACE_DESCRIPTOR, WINUSB_INTERFACE_HANDLE,
    WINUSB_PIPE_INFORMATION,
};
use windows::Win32::Foundation::{CloseHandle, HANDLE, HWND};
use windows::Win32::Storage::FileSystem::{
    CreateFileW, FILE_ATTRIBUTE_NORMAL, FILE_FLAG_OVERLAPPED, FILE_GENERIC_READ,
    FILE_GENERIC_WRITE, FILE_SHARE_DELETE, FILE_SHARE_READ, FILE_SHARE_WRITE, OPEN_EXISTING,
};

const GUID_DEVINTERFACE_USB_DEVICE: GUID = GUID::from_u128(0xa5dcbf10_6530_11d2_901f_00c04fb951ed);

const AOA_PID_MIN: u16 = 0x2D00;
const AOA_PID_MAX: u16 = 0x2D05;

const WINUSB_TIMEOUT_ERROR: u32 = 0x8007_0079; // HRESULT_FROM_WIN32(ERROR_SEM_TIMEOUT)

#[derive(Debug, Clone)]
pub struct WinUsbAoaInfo {
    pub path: String,
    pub bulk_in: u8,
    pub bulk_out: u8,
    pub max_packet_size: u16,
}

pub struct WinUsbAoaDevice {
    pub info: WinUsbAoaInfo,
    device_handle: HANDLE,
    interface_handle: WINUSB_INTERFACE_HANDLE,
}

unsafe impl Send for WinUsbAoaDevice {}
unsafe impl Sync for WinUsbAoaDevice {}

impl Drop for WinUsbAoaDevice {
    fn drop(&mut self) {
        unsafe {
            if !self.interface_handle.is_invalid() {
                let _ = WinUsb_Free(self.interface_handle);
            }
            if !self.device_handle.is_invalid() {
                let _ = CloseHandle(self.device_handle);
            }
        }
    }
}

impl WinUsbAoaDevice {
    pub fn open_any() -> Result<Self> {
        let paths = find_aoa_interfaces();
        if paths.is_empty() {
            return Err(anyhow!(
                "未找到 Windows AOA WinUSB interface path；请确认 18D1:2D00/2D01 的 AOA interface 已安装 WinUSB"
            ));
        }

        let mut last_error = None;
        for candidate in paths {
            match Self::open_path(&candidate.path, candidate.guid) {
                Ok(device) => return Ok(device),
                Err(e) => {
                    warn!("WinUSB AOA open failed for {}: {}", candidate.path, e);
                    last_error = Some(e);
                }
            }
        }

        Err(last_error.unwrap_or_else(|| anyhow!("未找到可打开的 AOA WinUSB interface")))
    }

    pub fn read(&self, buf: &mut [u8]) -> Result<Option<usize>> {
        let mut transferred = 0u32;
        let result = unsafe {
            WinUsb_ReadPipe(
                self.interface_handle,
                self.info.bulk_in,
                Some(buf),
                Some(&mut transferred),
                None,
            )
        };

        match result {
            Ok(()) => Ok(Some(transferred as usize)),
            Err(e) if e.code().0 as u32 == WINUSB_TIMEOUT_ERROR => Ok(None),
            Err(e) => Err(anyhow!("WinUSB read failed: {}", e)),
        }
    }

    pub fn write(&self, data: &[u8]) -> Result<usize> {
        let mut transferred = 0u32;
        unsafe {
            WinUsb_WritePipe(
                self.interface_handle,
                self.info.bulk_out,
                data,
                Some(&mut transferred),
                None,
            )
        }
        .map_err(|e| anyhow!("WinUSB write failed: {}", e))?;
        Ok(transferred as usize)
    }

    fn open_path(path: &str, _guid: GUID) -> Result<Self> {
        let path_w = wide(path);
        let device_handle = unsafe {
            CreateFileW(
                PCWSTR(path_w.as_ptr()),
                FILE_GENERIC_READ.0 | FILE_GENERIC_WRITE.0,
                FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE,
                None,
                OPEN_EXISTING,
                FILE_ATTRIBUTE_NORMAL | FILE_FLAG_OVERLAPPED,
                None,
            )
        }
        .map_err(|e| anyhow!("CreateFileW failed: {}", e))?;

        let mut interface_handle = WINUSB_INTERFACE_HANDLE::default();
        if let Err(e) = unsafe { WinUsb_Initialize(device_handle, &mut interface_handle) } {
            unsafe {
                let _ = CloseHandle(device_handle);
            }
            return Err(anyhow!("WinUsb_Initialize failed: {}", e));
        }

        let info = match query_bulk_pipes(interface_handle, path.to_string()) {
            Ok(info) => info,
            Err(e) => {
                unsafe {
                    let _ = WinUsb_Free(interface_handle);
                    let _ = CloseHandle(device_handle);
                }
                return Err(e);
            }
        };

        set_pipe_timeout(interface_handle, info.bulk_in, Duration::from_millis(10));
        set_pipe_timeout(interface_handle, info.bulk_out, Duration::from_millis(100));

        info!(
            "WinUSB AOA opened: in=0x{:02X}, out=0x{:02X}, max_packet={}, path={}",
            info.bulk_in, info.bulk_out, info.max_packet_size, info.path
        );

        Ok(Self {
            info,
            device_handle,
            interface_handle,
        })
    }
}

#[derive(Clone)]
struct InterfaceCandidate {
    guid: GUID,
    path: String,
}

fn find_aoa_interfaces() -> Vec<InterfaceCandidate> {
    let mut candidates = Vec::new();
    let mut seen = HashSet::new();

    for guid in find_aoa_interface_guids() {
        for path in enumerate_interface_paths(guid) {
            let lower = path.to_ascii_lowercase();
            if !is_aoa_interface_path(&lower) {
                continue;
            }
            if seen.insert(lower) {
                candidates.push(InterfaceCandidate { guid, path });
            }
        }
    }

    candidates.sort_by_key(|candidate| {
        let lower = candidate.path.to_ascii_lowercase();
        if lower.contains("mi_00") {
            0
        } else {
            1
        }
    });

    candidates
}

pub fn has_present_aoa_interface() -> bool {
    !find_aoa_interfaces().is_empty()
}

fn find_aoa_interface_guids() -> Vec<GUID> {
    vec![GUID_DEVINTERFACE_USB_DEVICE]
}

fn enumerate_interface_paths(guid: GUID) -> Vec<String> {
    let mut paths = Vec::new();
    let info_set = unsafe {
        SetupDiGetClassDevsW(
            Some(&guid),
            PCWSTR::null(),
            HWND(std::ptr::null_mut()),
            DIGCF_PRESENT | DIGCF_DEVICEINTERFACE,
        )
    };

    let info_set = match info_set {
        Ok(info_set) => info_set,
        Err(e) => {
            warn!("SetupDiGetClassDevsW failed for {:?}: {}", guid, e);
            return paths;
        }
    };

    let mut index = 0u32;
    loop {
        let mut interface_data = SP_DEVICE_INTERFACE_DATA::default();
        interface_data.cbSize = size_of::<SP_DEVICE_INTERFACE_DATA>() as u32;

        let enum_result = unsafe {
            SetupDiEnumDeviceInterfaces(info_set, None, &guid, index, &mut interface_data)
        };

        if let Err(e) = enum_result {
            if e.code().0 as u32 != 0x8007_0103 {
                warn!("SetupDiEnumDeviceInterfaces stopped at {}: {}", index, e);
            }
            break;
        }

        if let Some(path) = get_interface_detail_path(info_set, &interface_data) {
            paths.push(path);
        }

        index += 1;
    }

    unsafe {
        let _ = SetupDiDestroyDeviceInfoList(info_set);
    }

    paths
}

fn get_interface_detail_path(
    info_set: HDEVINFO,
    interface_data: &SP_DEVICE_INTERFACE_DATA,
) -> Option<String> {
    let mut required_size = 0u32;
    let _ = unsafe {
        SetupDiGetDeviceInterfaceDetailW(
            info_set,
            interface_data,
            None,
            0,
            Some(&mut required_size),
            None,
        )
    };

    if required_size == 0 {
        return None;
    }

    let mut buffer = vec![0u8; required_size as usize];
    let detail = buffer.as_mut_ptr() as *mut SP_DEVICE_INTERFACE_DETAIL_DATA_W;
    unsafe {
        (*detail).cbSize = size_of::<SP_DEVICE_INTERFACE_DETAIL_DATA_W>() as u32;
    }

    unsafe {
        SetupDiGetDeviceInterfaceDetailW(
            info_set,
            interface_data,
            Some(detail),
            required_size,
            None,
            None,
        )
        .ok()?;
    }

    let path_ptr = unsafe { (*detail).DevicePath.as_ptr() };
    let mut len = 0usize;
    unsafe {
        while *path_ptr.add(len) != 0 {
            len += 1;
        }
        Some(String::from_utf16_lossy(std::slice::from_raw_parts(
            path_ptr, len,
        )))
    }
}

fn query_bulk_pipes(
    interface_handle: WINUSB_INTERFACE_HANDLE,
    path: String,
) -> Result<WinUsbAoaInfo> {
    let mut descriptor = USB_INTERFACE_DESCRIPTOR::default();
    unsafe { WinUsb_QueryInterfaceSettings(interface_handle, 0, &mut descriptor) }
        .map_err(|e| anyhow!("WinUsb_QueryInterfaceSettings failed: {}", e))?;

    let mut bulk_in = None;
    let mut bulk_out = None;
    let mut max_packet_size = 512u16;

    for idx in 0..descriptor.bNumEndpoints {
        let mut pipe = WINUSB_PIPE_INFORMATION::default();
        unsafe { WinUsb_QueryPipe(interface_handle, 0, idx, &mut pipe) }
            .map_err(|e| anyhow!("WinUsb_QueryPipe({}) failed: {}", idx, e))?;

        if pipe.PipeType == UsbdPipeTypeBulk {
            if pipe.PipeId & 0x80 != 0 {
                bulk_in = Some(pipe.PipeId);
                max_packet_size = pipe.MaximumPacketSize;
            } else {
                bulk_out = Some(pipe.PipeId);
            }
        }
    }

    Ok(WinUsbAoaInfo {
        path,
        bulk_in: bulk_in.ok_or_else(|| anyhow!("AOA WinUSB interface has no Bulk In pipe"))?,
        bulk_out: bulk_out.ok_or_else(|| anyhow!("AOA WinUSB interface has no Bulk Out pipe"))?,
        max_packet_size,
    })
}

fn set_pipe_timeout(interface_handle: WINUSB_INTERFACE_HANDLE, pipe: u8, timeout: Duration) {
    let timeout_ms = timeout.as_millis().min(u32::MAX as u128) as u32;
    let result = unsafe {
        WinUsb_SetPipePolicy(
            interface_handle,
            pipe,
            PIPE_TRANSFER_TIMEOUT,
            size_of::<u32>() as u32,
            &timeout_ms as *const u32 as *const c_void,
        )
    };
    if let Err(e) = result {
        warn!("WinUSB set timeout failed for pipe 0x{:02X}: {}", pipe, e);
    }
}

fn is_aoa_interface_path(lower_path: &str) -> bool {
    if !lower_path.contains("vid_18d1") {
        return false;
    }
    let has_aoa_pid =
        (AOA_PID_MIN..=AOA_PID_MAX).any(|pid| lower_path.contains(&format!("pid_{:04x}", pid)));
    if !has_aoa_pid {
        return false;
    }
    !lower_path.contains("mi_01")
}

fn wide(value: &str) -> Vec<u16> {
    value.encode_utf16().chain(std::iter::once(0)).collect()
}
