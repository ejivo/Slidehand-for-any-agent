use super::*;
use std::os::windows::io::{AsRawHandle, FromRawHandle, OwnedHandle};
use windows_sys::Win32::{
    Storage::FileSystem::*,
    System::{Pipes::*, IO::*},
};

const MAX: usize = 32 * 1024 * 1024;
fn handle(h: HANDLE) -> R<OwnedHandle> {
    if h.is_null() || h == INVALID_HANDLE_VALUE {
        return Err(std::io::Error::last_os_error().into());
    }
    Ok(unsafe { OwnedHandle::from_raw_handle(h) })
}
fn name(epoch: &str) -> R<Vec<u16>> {
    epoch.parse::<u128>()?;
    Ok(wide(&format!(r"\\.\pipe\AgentComputerUse-{epoch}")))
}
pub struct Pipe(OwnedHandle);
impl Pipe {
    pub fn listen(epoch: &str) -> R<Self> {
        Ok(Self(handle(unsafe {
            CreateNamedPipeW(
                name(epoch)?.as_ptr(),
                PIPE_ACCESS_DUPLEX | FILE_FLAG_OVERLAPPED | FILE_FLAG_FIRST_PIPE_INSTANCE,
                PIPE_REJECT_REMOTE_CLIENTS,
                1,
                65536,
                65536,
                1000,
                null(),
            )
        })?))
    }
    fn raw(&self) -> HANDLE {
        self.0.as_raw_handle()
    }
    // Cancel and reap pending operations before dropping the stack OVERLAPPED or its buffers.
    fn io(
        &self,
        limit: u32,
        stop: Option<&dyn Fn() -> bool>,
        op: impl FnOnce(HANDLE, *mut OVERLAPPED) -> i32,
    ) -> R<usize> {
        unsafe {
            let event = handle(CreateEventW(null(), 1, 0, null()))?;
            let mut ov = OVERLAPPED {
                hEvent: event.as_raw_handle(),
                ..Default::default()
            };
            let h = self.raw();
            if op(h, &mut ov) == 0 {
                match GetLastError() {
                    ERROR_PIPE_CONNECTED if stop.is_some() => return Ok(0),
                    ERROR_IO_PENDING => {}
                    _ => return err("host_disconnected"),
                }
            }
            let mut n = 0;
            loop {
                match WaitForSingleObject(ov.hEvent, limit) {
                    WAIT_OBJECT_0 => break,
                    WAIT_TIMEOUT if stop.is_some_and(|f| !f()) => continue,
                    _ => {}
                }
                CancelIoEx(h, &ov);
                GetOverlappedResult(h, &ov, &mut n, 1);
                return err("host_timeout");
            }
            if GetOverlappedResult(h, &ov, &mut n, 0) == 0 {
                return err("host_disconnected");
            }
            Ok(n as usize)
        }
    }
    fn receive(&self, mut dst: &mut [u8], ms: u32) -> R<()> {
        let start = Instant::now();
        while !dst.is_empty() {
            let wait = ms.saturating_sub(start.elapsed().as_millis() as u32);
            let n = self.io(wait, None, |h, o| unsafe {
                ReadFile(h, dst.as_mut_ptr(), dst.len() as u32, null_mut(), o)
            })?;
            if n == 0 {
                return err("host_disconnected");
            }
            dst = &mut dst[n..];
        }
        Ok(())
    }
    fn send(&self, data: &[u8]) -> R<()> {
        let n = self.io(5000, None, |h, o| unsafe {
            WriteFile(h, data.as_ptr(), data.len() as u32, null_mut(), o)
        })?;
        if n != data.len() {
            return err("host_disconnected");
        }
        Ok(())
    }
    fn put(&self, v: &V) -> R<()> {
        let data = serde_json::to_vec(v)?;
        if data.len() > MAX {
            return err("message_too_large");
        }
        self.send(&(data.len() as u32).to_le_bytes())?;
        self.send(&data)
    }
    fn get(&self, wait: u32) -> R<V> {
        let mut size = [0; 4];
        self.receive(&mut size, wait)?;
        let n = u32::from_le_bytes(size) as usize;
        if n > MAX {
            return err("message_too_large");
        }
        let mut data = vec![0; n];
        self.receive(&mut data, 5000)?;
        Ok(serde_json::from_slice(&data)?)
    }
    pub fn connected(&self) -> bool {
        unsafe {
            PeekNamedPipe(
                self.raw(),
                null_mut(),
                0,
                null_mut(),
                null_mut(),
                null_mut(),
            ) != 0
        }
    }
    pub fn serve_one(
        &self,
        epoch: &str,
        stop: impl Fn() -> bool,
        run: impl FnOnce(Vec<String>) -> V,
    ) -> bool {
        let mut used = false;
        let _ = (|| -> R<()> {
            self.io(200, Some(&stop), |h, o| unsafe { ConnectNamedPipe(h, o) })?;
            let msg = self.get(2000)?;
            let mut pid = 0;
            if unsafe { GetNamedPipeClientProcessId(self.raw(), &mut pid) } == 0
                || msg["pid"] != pid
                || msg["epoch"] != epoch
                || !self.connected()
            {
                return err("stale_request");
            }
            let sent = msg["sent"].as_u64().ok_or("stale_request")?;
            if (now() / 1_000_000).abs_diff(sent as u128) > 5000 {
                return err("stale_request");
            }
            let args = serde_json::from_value(msg["args"].clone())?;
            used = true;
            self.put(&run(args))?;
            self.receive(&mut [0], 1000)
        })();
        unsafe {
            DisconnectNamedPipe(self.raw());
        }
        used
    }
}
pub fn request(info: &V, args: &[String], may_activate: bool) -> R<V> {
    let epoch = info["epoch"].as_str().ok_or("host_upgrade_required")?;
    let path = name(epoch)?;
    let open = || unsafe {
        CreateFileW(
            path.as_ptr(),
            GENERIC_READ | GENERIC_WRITE,
            0,
            null(),
            OPEN_EXISTING,
            FILE_FLAG_OVERLAPPED | SECURITY_SQOS_PRESENT | SECURITY_IDENTIFICATION,
            null_mut(),
        )
    };
    let mut raw = open();
    if raw == INVALID_HANDLE_VALUE && unsafe { GetLastError() } == ERROR_PIPE_BUSY {
        unsafe {
            WaitNamedPipeW(path.as_ptr(), 500);
        }
        raw = open()
    }
    let pipe = Pipe(handle(raw).map_err(|_| "host_disconnected")?);
    let mut pid = 0;
    if unsafe { GetNamedPipeServerProcessId(pipe.raw(), &mut pid) } == 0 || info["pid"] != pid {
        return err("host_disconnected");
    }
    // The interactive client may have foreground rights the scheduled host lacks.
    // Delegate only to the verified pipe server. Windows may still refuse the switch.
    if may_activate {
        unsafe {
            AllowSetForegroundWindow(pid);
        }
    }
    pipe.put(&json!({"pid":std::process::id(),"epoch":epoch,"sent":(now()/1_000_000) as u64,"args":args}))?;
    // Batches allow 60 s of work plus up to 24 mandatory 5 s gaps.
    let reply = pipe.get(if args.first().is_some_and(|s| s == "batch") {
        190_000
    } else {
        120_000
    })?;
    let _ = pipe.send(&[1]);
    Ok(reply)
}
