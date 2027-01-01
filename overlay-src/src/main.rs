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
        Threading::{
            CreateMutexW, GetCurrentProcess, GetCurrentThreadId, OpenProcess, WaitForSingleObject,
        },
    },
    UI::{HiDpi::*, WindowsAndMessaging::*},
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
            PostThreadMessageW(GetCurrentThreadId(), WM_NULL, 0, 0);
            return 1;
        }
    }
    CallNextHookEx(null_mut(), code, message, data)
}

unsafe extern "system" fn window_proc(
    hwnd: HWND,
    message: u32,
    wparam: WPARAM,
    lparam: LPARAM,
) -> LRESULT {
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
    let window = create_layer(class, position, size, include_in_capture)?;
    Canvas::new(size)?.paint(window.0, position, &raw[12..])?;
    Ok(window)
}

unsafe fn create_layer(
    class: &[u16],
    position: POINT,
    size: SIZE,
    include_in_capture: bool,
) -> io::Result<Window> {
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
    Ok(window)
}

struct Canvas {
    dc: HDC,
    bitmap: HBITMAP,
    old: HGDIOBJ,
    bits: *mut std::ffi::c_void,
    size: SIZE,
}
impl Drop for Canvas {
    fn drop(&mut self) {
        unsafe {
            if !self.old.is_null() {
                SelectObject(self.dc, self.old);
            }
            if !self.bitmap.is_null() {
                DeleteObject(self.bitmap);
            }
            DeleteDC(self.dc);
        }
    }
}
impl Canvas {
    unsafe fn new(size: SIZE) -> io::Result<Self> {
        let dc = CreateCompatibleDC(null_mut());
        require(!dc.is_null())?;
        let mut canvas = Self {
            dc,
            bitmap: null_mut(),
            old: null_mut(),
            bits: null_mut(),
            size,
        };
        let mut info: BITMAPINFO = mem::zeroed();
        info.bmiHeader.biSize = mem::size_of::<BITMAPINFOHEADER>() as u32;
        info.bmiHeader.biWidth = size.cx;
        info.bmiHeader.biHeight = -size.cy;
        info.bmiHeader.biPlanes = 1;
        info.bmiHeader.biBitCount = 32;
        info.bmiHeader.biCompression = BI_RGB;
        canvas.bitmap =
            CreateDIBSection(dc, &info, DIB_RGB_COLORS, &mut canvas.bits, null_mut(), 0);
        require(!canvas.bitmap.is_null() && !canvas.bits.is_null())?;
        canvas.old = SelectObject(dc, canvas.bitmap);
        require(!canvas.old.is_null())?;
        Ok(canvas)
    }
    unsafe fn paint(&mut self, hwnd: HWND, position: POINT, pixels: &[u8]) -> io::Result<()> {
        if pixels.len() != self.size.cx as usize * self.size.cy as usize * 4 {
            return Err(io::ErrorKind::InvalidData.into());
        }
        copy_nonoverlapping(pixels.as_ptr(), self.bits.cast(), pixels.len());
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
                &self.size,
                self.dc,
                &origin,
                0,
                &blend,
                ULW_ALPHA,
            ) != 0,
        )
    }
}

const PULSE: u32 = WM_APP + 17;
const SIDE: i32 = 72;
fn pulse_frame(pixels: &mut [u8], t: f32) {
    draw_frame::<true>(pixels, t)
}
fn draw_frame<const MIRROR: bool>(pixels: &mut [u8], t: f32) {
    let radius = 7.0 + 24.0 * (1.0 - (1.0 - t).powi(3));
    let fade = (1.0 - t * t).clamp(0., 1.);
    let side = SIDE as usize;
    let span = if MIRROR { side / 2 } else { side };
    let stride = side * 4;
    for row in 0..span {
        let line = &mut pixels[row * stride..(row + 1) * stride];
        let y = (row as i32 - SIDE / 2) as f32 + 0.5;
        for col in 0..span {
            let x = (col as i32 - SIDE / 2) as f32 + 0.5;
            let d = (x * x + y * y).sqrt();
            let ring = (d - radius).abs();
            let edge = (1.9 - ring).clamp(0., 1.) * (1. - t);
            let core = (4.5 - d).clamp(0., 1.);
            let rim = (6. - d).clamp(0., 1.) - core;
            let halo = (1. - d / 18.).max(0.).powi(2) * 0.65;
            let a = (edge + core + rim + halo).min(1.) * fade;
            let rgba = [
                (255. * a) as u8,
                ((151. + 104. * rim) * a) as u8,
                ((38. + 217. * rim) * a) as u8,
                (255. * a) as u8,
            ];
            line[col * 4..col * 4 + 4].copy_from_slice(&rgba);
            if MIRROR {
                let right = stride - (col + 1) * 4;
                line[right..right + 4].copy_from_slice(&rgba);
            }
        }
        if MIRROR {
            pixels.copy_within(row * stride..(row + 1) * stride, (side - 1 - row) * stride);
        }
    }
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
        let mut timer = SetTimer(null_mut(), 0, 48, None);
        require(timer != 0)?;
        let mut animating = false;
        for window in &windows {
            ShowWindow(window.0, SW_SHOWNOACTIVATE);
        }
        fs::write(ready, b"ready")?;
        let mut message: MSG = mem::zeroed();
        let mut cancelled_at = None;
        let mut key_check = std::time::Instant::now();
        let size = SIZE { cx: SIDE, cy: SIDE };
        let mut marker: Option<(Window, Canvas)> = None;
        let mut pulse = None;
        let mut frame = vec![0; (SIDE * SIDE * 4) as usize];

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
                    marker = None;
                    pulse = None;
                    cancelled_at = Some(std::time::Instant::now());
                }
                if !ESC_HELD.load(Relaxed) || cancelled_at.unwrap().elapsed().as_secs() >= 2 {
                    return Ok(());
                }
            }
            if message.message == PULSE && !windows.is_empty() && cancelled_at.is_none() {
                let pos = POINT {
                    x: (message.wParam as i32).saturating_sub(SIDE / 2),
                    y: (message.lParam as i32).saturating_sub(SIDE / 2),
                };
                if marker.is_none() {
                    marker = create_layer(&class, pos, size, include)
                        .and_then(|w| Canvas::new(size).map(|c| (w, c)))
                        .ok();
                }
                if marker.is_some() {
                    pulse = Some((pos, std::time::Instant::now()));
                }
            }
            if message.message == PULSE || message.message == WM_TIMER {
                if let (Some((window, canvas)), Some((pos, start))) = (&mut marker, pulse) {
                    let t = start.elapsed().as_secs_f32() / 0.48;
                    if t >= 1. {
                        ShowWindow(window.0, SW_HIDE);
                        pulse = None;
                    } else {
                        pulse_frame(&mut frame, t);
                        if canvas.paint(window.0, pos, &frame).is_ok()
                            && IsWindowVisible(window.0) == 0
                        {
                            ShowWindow(window.0, SW_SHOWNOACTIVATE);
                        }
                    }
                }
            }
            if pulse.is_some() != animating {
                let next = SetTimer(null_mut(), 0, if pulse.is_some() { 12 } else { 48 }, None);
                if next != 0 {
                    KillTimer(null_mut(), timer);
                    timer = next;
                    animating = pulse.is_some();
                }
            }
            if message.message == WM_TIMER && (!animating || key_check.elapsed().as_millis() >= 48)
            {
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
    fn mirrored_frames_match_full_render() {
        let mut full = vec![0; (SIDE * SIDE * 4) as usize];
        let mut mirrored = full.clone();
        for i in 0..=60 {
            let t = i as f32 / 60.;
            draw_frame::<false>(&mut full, t);
            pulse_frame(&mut mirrored, t);
            assert!(full == mirrored, "frame {i}");
        }
    }

    #[test]
    #[ignore = "local rendering benchmark"]
    fn compare_pulse_cost() {
        let mut frame = vec![0; (SIDE * SIDE * 4) as usize];
        for (name, draw) in [
            ("full", draw_frame::<false> as fn(&mut [u8], f32)),
            ("mirror", pulse_frame),
        ] {
            let start = std::time::Instant::now();
            for i in 0..2000 {
                draw(&mut frame, (i % 60) as f32 / 60.);
                std::hint::black_box(&frame);
            }
            println!("{name}: {:?} per frame", start.elapsed() / 2000);
        }
    }

    #[test]
    fn pulse_expands_and_fades() {
        let mut pixels = vec![0; (SIDE * SIDE * 4) as usize];
        let alpha =
            |frame: &[u8], x: i32| frame[((SIDE / 2 * SIDE + SIDE / 2 + x) * 4 + 3) as usize];
        pulse_frame(&mut pixels, 0.);
        assert!(alpha(&pixels, 7) > alpha(&pixels, 28));
        pulse_frame(&mut pixels, 0.5);
        assert!(alpha(&pixels, 28) > alpha(&pixels, 7));
        assert!(pixels
            .chunks_exact(4)
            .all(|p| p[..3].iter().all(|&v| v <= p[3])));
        pulse_frame(&mut pixels, 1.);
        assert!(pixels.iter().all(|&v| v == 0));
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
