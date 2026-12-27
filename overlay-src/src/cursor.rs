use crate::{require, SessionHandle};
use std::{
    env, fs, io, iter, mem,
    os::windows::ffi::OsStrExt,
    path::Path,
    process::{self, Command},
    ptr::{null, null_mut},
    thread,
    time::{Duration, Instant},
};
use windows_sys::Win32::{
    Foundation::{
        GetLastError, ERROR_ALREADY_EXISTS, ERROR_FILE_NOT_FOUND, ERROR_SUCCESS, WAIT_OBJECT_0,
        WAIT_TIMEOUT,
    },
    System::{
        Registry::{RegGetValueW, HKEY_CURRENT_USER, RRF_RT_REG_EXPAND_SZ, RRF_RT_REG_SZ},
        Threading::{CreateMutexW, OpenMutexW, OpenProcess, WaitForSingleObject, INFINITE},
    },
    UI::WindowsAndMessaging::*,
};

const CURSOR_ROLES: [(u32, &str); 3] = [
    (OCR_NORMAL, "Arrow"),
    (OCR_IBEAM, "IBeam"),
    (OCR_HAND, "Hand"),
];

struct Cursor(HCURSOR);
impl Cursor {
    unsafe fn apply(self, role: u32) -> io::Result<()> {
        // SetSystemCursor consumes the handle.
        let handle = self.0;
        mem::forget(self);
        require(SetSystemCursor(handle, role) != 0)
    }
}

impl Drop for Cursor {
    fn drop(&mut self) {
        unsafe {
            DestroyCursor(self.0);
        }
    }
}

unsafe fn original_cursor(role: u32, registry_name: &str, recovering: bool) -> io::Result<Cursor> {
    let key: Vec<u16> = "Control Panel\\Cursors\0".encode_utf16().collect();
    let value: Vec<u16> = registry_name.encode_utf16().chain(iter::once(0)).collect();
    let mut path = vec![0u16; 32768];
    let mut size = (path.len() * mem::size_of::<u16>()) as u32;
    let result = RegGetValueW(
        HKEY_CURRENT_USER,
        key.as_ptr(),
        value.as_ptr(),
        RRF_RT_REG_SZ | RRF_RT_REG_EXPAND_SZ,
        null_mut(),
        path.as_mut_ptr().cast(),
        &mut size,
    );
    let handle = match result {
        // The cursor file preserves animated frames and their timing. CopyImage
        // on the shared system cursor can capture just the current frame.
        ERROR_SUCCESS if path[0] != 0 => LoadCursorFromFileW(path.as_ptr()),
        ERROR_SUCCESS | ERROR_FILE_NOT_FOUND if recovering => {
            let stock = match role {
                OCR_NORMAL => "aero_arrow.cur",
                OCR_IBEAM => "beam_i.cur",
                OCR_HAND => "aero_link.cur",
                _ => unreachable!(),
            };
            let system = env::var_os("SystemRoot")
                .ok_or_else(|| io::Error::other("SystemRoot is unavailable."))?;
            let stock = Path::new(&system).join("Cursors").join(stock);
            let path: Vec<u16> = stock
                .as_os_str()
                .encode_wide()
                .chain(iter::once(0))
                .collect();
            LoadCursorFromFileW(path.as_ptr())
        }
        ERROR_SUCCESS | ERROR_FILE_NOT_FOUND => {
            let shared = LoadCursorW(null_mut(), role as usize as *const u16);
            CopyImage(shared.cast(), IMAGE_CURSOR, 0, 0, 0).cast()
        }
        error => return Err(io::Error::from_raw_os_error(error as i32)),
    };
    require(!handle.is_null()).map_err(|error| {
        io::Error::other(format!(
            "Could not load the original {registry_name} cursor: {error}"
        ))
    })?;
    Ok(Cursor(handle))
}

pub fn start(cursor: &Path, directory: &Path) -> io::Result<()> {
    let ready = directory.join("cursor-guard-ready");
    let mut guard = Command::new(env::current_exe()?)
        .arg("--cursor-owner")
        .arg(process::id().to_string())
        .arg("--cursor-directory")
        .arg(directory)
        .spawn()?;
    let started = Instant::now();
    while !ready.exists() {
        if guard.try_wait()?.is_some() || started.elapsed().as_secs() >= 3 {
            if let Ok(detail) = fs::read_to_string(directory.join("cursor-guard-error")) {
                return Err(io::Error::other(detail));
            }
            return Err(io::Error::other(
                "Cursor recovery process failed to initialize.",
            ));
        }
        thread::sleep(Duration::from_millis(10));
    }
    let file: Vec<u16> = cursor
        .as_os_str()
        .encode_wide()
        .chain(iter::once(0))
        .collect();
    for (role, _) in CURSOR_ROLES {
        unsafe {
            let handle = LoadCursorFromFileW(file.as_ptr());
            require(!handle.is_null())?;
            Cursor(handle).apply(role)?;
        }
    }
    Ok(())
}

pub fn restore_when_owner_exits(owner: u32, directory: &Path) -> io::Result<()> {
    unsafe {
        let owner = OpenProcess(0x0010_0000, 0, owner); // SYNCHRONIZE
        require(!owner.is_null())?;
        let owner = SessionHandle(owner);
        let name = crate::session_mutex_name();
        let session = OpenMutexW(0x0010_0000, 0, name.as_ptr());
        require(!session.is_null())?;
        let session = SessionHandle(session);

        let mut originals = Vec::new();
        for (role, registry_name) in CURSOR_ROLES {
            originals.push((role, original_cursor(role, registry_name, false)?));
        }

        // Publish readiness only while the overlay is still around to apply the replacement.
        if WaitForSingleObject(owner.0, 0) != WAIT_TIMEOUT {
            return Ok(());
        }
        fs::write(directory.join("cursor-guard-ready"), b"ready")?;
        require(WaitForSingleObject(owner.0, INFINITE) == WAIT_OBJECT_0)?;
        let mut restored = true;
        for (role, saved) in originals {
            restored &= saved.apply(role).is_ok();
        }
        if !restored {
            require(SystemParametersInfoW(SPI_SETCURSORS, 0, null_mut(), 0) != 0)?;
        }
        fs::write(directory.join("cursor-restored"), b"restored")?;
        drop(session);
        Ok(())
    }
}

pub fn recover_orphan(directory: &Path) -> io::Result<()> {
    let restored = directory.join("cursor-restored");
    let deadline = Instant::now() + Duration::from_secs(2);
    let name = crate::session_mutex_name();
    let _session = loop {
        if restored.exists() {
            return Ok(());
        }
        let handle = unsafe { CreateMutexW(null(), 0, name.as_ptr()) };
        let error = unsafe { GetLastError() };
        require(!handle.is_null())?;
        let handle = SessionHandle(handle);
        if error != ERROR_ALREADY_EXISTS {
            break handle;
        }
        drop(handle);
        if Instant::now() >= deadline {
            return Err(io::Error::other(
                "A live overlay or cursor recovery process still owns the desktop session.",
            ));
        }
        thread::sleep(Duration::from_millis(30));
    };
    if restored.exists() {
        return Ok(());
    }
    unsafe {
        if SystemParametersInfoW(SPI_SETCURSORS, 0, null_mut(), 0) == 0 {
            let originals = CURSOR_ROLES
                .into_iter()
                .map(|(role, name)| original_cursor(role, name, true).map(|cursor| (role, cursor)))
                .collect::<io::Result<Vec<_>>>()?;
            for (role, original) in originals {
                original.apply(role)?;
            }
        }
    }
    fs::write(restored, b"restored")
}
