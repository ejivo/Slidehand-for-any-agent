#![windows_subsystem = "windows"]

mod cursor;
mod keyboard_hold;

use std::{
    collections::HashMap,
    env,
    ffi::OsString,
    fs, io, mem,
    path::Path,
    ptr::{copy_nonoverlapping, null, null_mut},
    sync::atomic::{AtomicBool, Ordering::Relaxed},
};
use windows_sys::Win32::{
    Foundation::{
        CloseHandle, GetLastError, ERROR_ALREADY_EXISTS, HANDLE, HWND, LPARAM, LRESULT, POINT,
        SIZE, WAIT_TIMEOUT, WPARAM,
    },
    Graphics::Gdi::*,
    System::{
        JobObjects::IsProcessInJob,
        LibraryLoader::GetModuleHandleW,
        Threading::{CreateMutexW, GetCurrentProcess, OpenProcess, WaitForSingleObject},
    },
    UI::{HiDpi::*, Input::*, WindowsAndMessaging::*},
};

static CANCELLED: AtomicBool = AtomicBool::new(false);
static ESC_HELD: AtomicBool = AtomicBool::new(false);

fn intercept_escape(
    key: &KBDLLHOOKSTRUCT,
    message: u32,
    held: &AtomicBool,
    cancelled: &AtomicBool,
) -> bool {
    if key.vkCode != 0x1b || key.flags & LLKHF_INJECTED != 0 {
        return false;
    }
    match message {
        WM_KEYDOWN | WM_SYSKEYDOWN => {
            held.store(true, Relaxed);
            cancelled.store(true, Relaxed);
            true
        }
        WM_KEYUP | WM_SYSKEYUP => held.swap(false, Relaxed),
        _ => false,
    }
}

unsafe extern "system" fn keyboard(code: i32, message: WPARAM, data: LPARAM) -> LRESULT {
    if code == HC_ACTION as i32 {
        let key = &*(data as *const KBDLLHOOKSTRUCT);
        if intercept_escape(key, message as u32, &ESC_HELD, &CANCELLED) {
            return 1;
        }
    }
    CallNextHookEx(null_mut(), code, message, data)
}

fn raw_escape(event: &RAWINPUT) -> bool {
    if event.header.dwType != RIM_TYPEKEYBOARD || event.header.hDevice.is_null() {
        return false;
    }
    let key = unsafe { event.data.keyboard };
    key.VKey == 0x1b && matches!(key.Message, WM_KEYDOWN | WM_SYSKEYDOWN)
}

unsafe extern "system" fn window_proc(
    hwnd: HWND,
    message: u32,
    wparam: WPARAM,
    lparam: LPARAM,
) -> LRESULT {
    if message == WM_INPUT {
        let mut event: RAWINPUT = mem::zeroed();
        let mut size = mem::size_of::<RAWINPUT>() as u32;
        let bytes = GetRawInputData(
            lparam as HRAWINPUT,
            RID_INPUT,
            (&mut event as *mut RAWINPUT).cast(),
            &mut size,
            mem::size_of::<RAWINPUTHEADER>() as u32,
        );
        if bytes != u32::MAX
            && bytes as usize >= mem::size_of::<RAWINPUTHEADER>() + mem::size_of::<RAWKEYBOARD>()
            && raw_escape(&event)
        {
            CANCELLED.store(true, Relaxed);
        }
    }
    if message == WM_NCHITTEST {
        return HTTRANSPARENT as LRESULT;
    }
    DefWindowProcW(hwnd, message, wparam, lparam)
}

struct Window(HWND);
impl Drop for Window {
    fn drop(&mut self) {
        unsafe {
            DestroyWindow(self.0);
        }
    }
}

struct SessionHandle(HANDLE);
impl Drop for SessionHandle {
    fn drop(&mut self) {
        unsafe {
            CloseHandle(self.0);
        }
    }
}

fn require(success: bool) -> io::Result<()> {
    if success {
        Ok(())
    } else {
        Err(io::Error::last_os_error())
    }
}

unsafe fn layer(
    class: &[u16],
    path: &Path,
    position: POINT,
    include_in_capture: bool,
) -> io::Result<Window> {
    let raw = fs::read(path)?;
    let invalid = || io::Error::new(io::ErrorKind::InvalidData, "Invalid ACUI image");
    if raw.len() < 12 || &raw[..4] != b"ACUI" {
        return Err(invalid());
    }
    let width = u32::from_le_bytes(raw[4..8].try_into().unwrap());
    let height = u32::from_le_bytes(raw[8..12].try_into().unwrap());
    if !(1..=16384).contains(&width)
        || !(1..=16384).contains(&height)
        || raw.len() != 12 + width as usize * height as usize * 4
    {
        return Err(invalid());
    }
    let size = SIZE {
        cx: width as i32,
        cy: height as i32,
    };
    let hwnd = CreateWindowExW(
        WS_EX_LAYERED | WS_EX_TRANSPARENT | WS_EX_TOOLWINDOW | WS_EX_NOACTIVATE | WS_EX_TOPMOST,
        class.as_ptr(),
        class.as_ptr(),
        WS_POPUP,
        position.x,
        position.y,
        size.cx,
        size.cy,
        null_mut(),
        null_mut(),
        GetModuleHandleW(null()),
        null(),
    );
    require(!hwnd.is_null())?;
    let window = Window(hwnd);
    if !include_in_capture {
        require(SetWindowDisplayAffinity(hwnd, WDA_EXCLUDEFROMCAPTURE) != 0)?;
    }
    let dc = CreateCompatibleDC(null_mut());
    require(!dc.is_null())?;
    let result = (|| {
        let mut info: BITMAPINFO = mem::zeroed();
        info.bmiHeader.biSize = mem::size_of::<BITMAPINFOHEADER>() as u32;
        info.bmiHeader.biWidth = size.cx;
        info.bmiHeader.biHeight = -size.cy;
        info.bmiHeader.biPlanes = 1;
        info.bmiHeader.biBitCount = 32;
        info.bmiHeader.biCompression = BI_RGB;
        let mut bits = null_mut();
        let bitmap = CreateDIBSection(dc, &info, DIB_RGB_COLORS, &mut bits, null_mut(), 0);
        require(!bitmap.is_null())?;
        let old = SelectObject(dc, bitmap);
        let result = (|| {
            require(!old.is_null())?;
            copy_nonoverlapping(raw[12..].as_ptr(), bits.cast(), raw.len() - 12);
            let blend = BLENDFUNCTION {
                BlendOp: AC_SRC_OVER as u8,
                BlendFlags: 0,
                SourceConstantAlpha: 255,
                AlphaFormat: AC_SRC_ALPHA as u8,
            };
            let origin = POINT { x: 0, y: 0 };
            require(
                UpdateLayeredWindow(
                    hwnd,
                    null_mut(),
                    &position,
                    &size,
                    dc,
                    &origin,
                    0,
                    &blend,
                    ULW_ALPHA,
                ) != 0,
            )
        })();
        if !old.is_null() {
            SelectObject(dc, old);
        }
        DeleteObject(bitmap);
        result
    })();
    DeleteDC(dc);
    result?;
    Ok(window)
}

fn parameter<'a>(args: &'a HashMap<OsString, OsString>, name: &str) -> io::Result<&'a OsString> {
    args.get(&OsString::from(name))
        .ok_or_else(|| io::Error::new(io::ErrorKind::InvalidInput, format!("Missing {name}")))
}

fn coordinate(args: &HashMap<OsString, OsString>, name: &str) -> io::Result<i32> {
    parameter(args, name)?
        .to_string_lossy()
        .parse()
        .map_err(|error| io::Error::new(io::ErrorKind::InvalidInput, error))
}

fn session_mutex_name() -> Vec<u16> {
    "Local\\AgentComputerUseOverlaySession\0"
        .encode_utf16()
        .collect()
}

unsafe fn run(args: &HashMap<OsString, OsString>) -> io::Result<()> {
    let stop = Path::new(parameter(args, "--stop-file")?);
    let cancel = Path::new(parameter(args, "--cancel-file")?);
    let ready = Path::new(parameter(args, "--ready-file")?);
    let folder = ready
        .parent()
        .ok_or_else(|| io::Error::other("Missing session directory"))?;
    let owner = if let Some(pid) = args.get(&OsString::from("--owner-pid")) {
        let pid = pid
            .to_string_lossy()
            .parse::<u32>()
            .map_err(io::Error::other)?;
        let handle = OpenProcess(0x0010_0000, 0, pid); // SYNCHRONIZE
        require(!handle.is_null())?;
        Some(SessionHandle(handle))
    } else {
        None
    };
    let name = session_mutex_name();
    let handle = CreateMutexW(null(), 0, name.as_ptr());
    require(!handle.is_null())?;
    let _session = SessionHandle(handle);
    if GetLastError() == ERROR_ALREADY_EXISTS {
        return Err(io::Error::new(
            io::ErrorKind::AlreadyExists,
            "A Computer Use session is already active on this desktop.",
        ));
    }
    let class: Vec<u16> = "AgentComputerUseOverlay\0".encode_utf16().collect();
    let instance = GetModuleHandleW(null());
    SetProcessDpiAwarenessContext(DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2);
    let mut definition: WNDCLASSW = mem::zeroed();
    definition.hInstance = instance;
    definition.lpfnWndProc = Some(window_proc);
    definition.lpszClassName = class.as_ptr();
    require(RegisterClassW(&definition) != 0)?;

    let include = args
        .get(&OsString::from("--include-in-capture"))
        .is_some_and(|value| value == "yes");
    let mut windows = Vec::new();
    for name in ["glow", "banner"] {
        if let Some(raw) = args.get(&OsString::from(format!("--{name}-raw"))) {
            let position = POINT {
                x: coordinate(args, &format!("--{name}-x"))?,
                y: coordinate(args, &format!("--{name}-y"))?,
            };
            windows.push(layer(&class, Path::new(raw), position, include)?);
        }
    }

    if let Some(file) = args.get(&OsString::from("--cursor-file")) {
        let mut in_job = 0;
        if IsProcessInJob(GetCurrentProcess(), null_mut(), &mut in_job) == 0 || in_job != 0 {
            fs::write(folder.join("cursor-skipped"), b"job-bound")?;
        } else {
            cursor::start(Path::new(file), folder)?;
        }
    }

    let hook = SetWindowsHookExW(WH_KEYBOARD_LL, Some(keyboard), instance, 0);
    require(!hook.is_null())?;
    let result = (|| {
        if let Some(window) = windows.first() {
            let keyboard = RAWINPUTDEVICE {
                usUsagePage: 1,
                usUsage: 6,
                dwFlags: RIDEV_INPUTSINK,
                hwndTarget: window.0,
            };
            require(
                RegisterRawInputDevices(&keyboard, 1, mem::size_of::<RAWINPUTDEVICE>() as u32) != 0,
            )?;
        }
        require(SetTimer(null_mut(), 0, 12, None) != 0)?;
        for window in &windows {
            ShowWindow(window.0, SW_SHOWNOACTIVATE);
        }
        fs::write(ready, b"ready")?;
        let mut message: MSG = mem::zeroed();
        let mut cancelled_at = None;
        let mut key_check = std::time::Instant::now();

        loop {
            let result = GetMessageW(&mut message, null_mut(), 0, 0);
            require(result != -1)?;
            if result == 0
                || owner
                    .as_ref()
                    .is_some_and(|process| WaitForSingleObject(process.0, 0) != WAIT_TIMEOUT)
                || (stop.exists() && !CANCELLED.load(Relaxed))
            {
                return Ok(());
            }
            if CANCELLED.load(Relaxed) {
                if cancelled_at.is_none() {
                    fs::write(cancel, b"esc")?;
                    for window in &windows {
                        ShowWindow(window.0, SW_HIDE);
                    }
                    cancelled_at = Some(std::time::Instant::now());
                }
                if !ESC_HELD.load(Relaxed) || cancelled_at.unwrap().elapsed().as_secs() >= 2 {
                    return Ok(());
                }
            }
            if message.message == WM_TIMER && key_check.elapsed().as_millis() >= 48 {
                let _ = keyboard_hold::release_keys(folder, CANCELLED.load(Relaxed), false);
                key_check = std::time::Instant::now();
            }
            TranslateMessage(&message);
            DispatchMessageW(&message);
        }
    })();
    UnhookWindowsHookEx(hook);
    let _ = keyboard_hold::release_keys(folder, true, true);
    result
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn raw_escape_only_accepts_device_keydown() {
        let mut event: RAWINPUT = unsafe { mem::zeroed() };
        event.header.dwType = RIM_TYPEKEYBOARD;
        event.data.keyboard.VKey = 0x1b;
        event.data.keyboard.Message = WM_KEYDOWN;
        assert!(!raw_escape(&event));
        event.header.hDevice = std::ptr::dangling_mut();
        assert!(raw_escape(&event));
        event.data.keyboard.Message = WM_KEYUP;
        assert!(!raw_escape(&event));
        event.data.keyboard.Message = WM_SYSKEYDOWN;
        assert!(raw_escape(&event));
        event.data.keyboard.VKey = 0x41;
        assert!(!raw_escape(&event));
    }

    #[test]
    fn escape_hook_separates_injected_and_physical_input() {
        let held = AtomicBool::new(false);
        let cancelled = AtomicBool::new(false);
        let mut key = KBDLLHOOKSTRUCT {
            vkCode: 0x1b,
            flags: LLKHF_INJECTED,
            ..Default::default()
        };
        assert!(!intercept_escape(&key, WM_KEYDOWN, &held, &cancelled));
        assert!(!cancelled.load(Relaxed));
        key.flags = 0;
        assert!(intercept_escape(&key, WM_KEYDOWN, &held, &cancelled));
        assert!(cancelled.load(Relaxed));
        assert!(intercept_escape(&key, WM_KEYUP, &held, &cancelled));
        assert!(!held.load(Relaxed));
        assert!(!intercept_escape(&key, WM_KEYUP, &held, &cancelled));
    }
}

fn main() {
    let mut args = HashMap::new();
    let mut values = env::args_os().skip(1);
    while let Some(key) = values.next() {
        let Some(value) = values.next() else {
            std::process::exit(2)
        };
        args.insert(key, value);
    }
    if let Some(directory) = args.get(&OsString::from("--recover-cursor")) {
        let directory = Path::new(directory);
        if let Err(error) = cursor::recover_orphan(directory) {
            let _ = fs::write(directory.join("cursor-recovery-error"), error.to_string());
            std::process::exit(1);
        }
        return;
    }
    if let Some(owner) = args.get(&OsString::from("--cursor-owner")) {
        let result = owner
            .to_string_lossy()
            .parse::<u32>()
            .map_err(io::Error::other)
            .and_then(|pid| {
                cursor::restore_when_owner_exits(
                    pid,
                    Path::new(parameter(&args, "--cursor-directory")?),
                )
            });
        if let Err(error) = result {
            if let Ok(path) = parameter(&args, "--cursor-directory") {
                let _ = fs::write(
                    Path::new(path).join("cursor-guard-error"),
                    error.to_string(),
                );
            }
            std::process::exit(1);
        }
        return;
    }
    if let Err(error) = unsafe { run(&args) } {
        if let Ok(path) = parameter(&args, "--error-file") {
            let _ = fs::write(path, error.to_string());
        }
        std::process::exit(1);
    }
}
