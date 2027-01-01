use super::*;
use std::hash::{DefaultHasher, Hash, Hasher};
use std::process::Stdio;
use windows_sys::Win32::System::JobObjects::IsProcessInJob;
fn born(pid: u32) -> Option<u64> {
    unsafe {
        let h = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION | SYNCHRONIZE_MASK, 0, pid);
        if h.is_null() {
            return None;
        }
        let mut c = FILETIME::default();
        let mut other = [FILETIME::default(); 3];
        let live = WaitForSingleObject(h, 0) == WAIT_TIMEOUT
            && GetProcessTimes(h, &mut c, &mut other[0], &mut other[1], &mut other[2]) != 0;
        CloseHandle(h);
        live.then_some((c.dwHighDateTime as u64) << 32 | c.dwLowDateTime as u64)
    }
}
const SYNCHRONIZE_MASK: u32 = 0x100000;
fn alive(v: &V) -> bool {
    v["pid"]
        .as_u64()
        .and_then(|p| born(p as u32))
        .is_some_and(|t| Some(t) == v["created"].as_u64())
}
fn spawn(cmd: &mut Command, flags: u32) -> R<(std::process::Child, &'static str)> {
    use std::os::windows::io::AsRawHandle;
    // A long-lived child must not keep the calling shell's pipes open.
    for h in [
        std::io::stdin().as_raw_handle(),
        std::io::stdout().as_raw_handle(),
        std::io::stderr().as_raw_handle(),
    ] {
        unsafe {
            SetHandleInformation(h, HANDLE_FLAG_INHERIT, 0);
        }
    }
    cmd.stdin(Stdio::null())
        .stdout(Stdio::null())
        .stderr(Stdio::null());
    let mut job = 0;
    unsafe {
        IsProcessInJob(GetCurrentProcess(), null_mut(), &mut job);
    }
    if job != 0 {
        if let Ok(c) = cmd
            .creation_flags(flags | CREATE_BREAKAWAY_FROM_JOB)
            .spawn()
        {
            return Ok((c, "breakaway"));
        }
    }
    Ok((
        cmd.creation_flags(flags).spawn()?,
        if job != 0 { "job_bound" } else { "direct" },
    ))
}
impl App {
    pub fn paused(&self) -> bool {
        self.dir.join("cancel").exists() || self.home.join("esc-paused").exists()
    }

    pub fn check_pause(&self, a: &Args) -> R<()> {
        if !matches!(a.cmd.as_str(), "host" | "config" | "doctor" | "gpu-probe")
            && !(a.cmd == "session" && matches!(a.op.as_str(), "status" | "stop" | "resume"))
            && self.paused()
        {
            return err("user_cancelled");
        }
        Ok(())
    }

    pub fn overlay(&self) -> PathBuf {
        self.root.join("bin/cu-overlay.exe")
    }
    fn record(&self) -> V {
        read(&self.dir.join("session.json")).unwrap_or(V::Null)
    }
    pub fn session_live(&self) -> bool {
        alive(&self.record())
    }
    pub fn check_owner(&self, owner: &str, a: &Args) -> R<()> {
        let session = self.record();
        if a.cmd == "session" && matches!(a.op.as_str(), "status" | "resume") {
            return Ok(());
        }
        if a.cmd == "session" && a.op == "start" && !alive(&session) {
            return Ok(());
        }
        if session["mcp_owner"] != owner {
            return err(if alive(&session) {
                "session_in_use"
            } else {
                "no_active_session"
            });
        }
        Ok(())
    }
    pub fn require(&self) -> R<()> {
        if self.client.as_ref().is_some_and(|p| !p.connected()) {
            return err("client_disconnected");
        }
        if self.end.is_some_and(|t| Instant::now() >= t) {
            return err("batch_timeout");
        }
        if self.dir.join("cancel").exists() {
            return err("user_cancelled");
        }
        if self.cancel.as_ref().is_some_and(mcp::Signal::cancelled) {
            return err("request_cancelled");
        }
        let record = self.record();
        if self.dir.join("stop").exists() || !alive(&record) {
            return err("no_active_session");
        }
        self.check_session_permission(&record)?;
        if !desktop::unlocked() {
            return err("desktop_locked");
        }
        Ok(())
    }
    fn stop(&self) -> R<()> {
        if !self.dir.exists() {
            return Ok(());
        }
        let v = self.record();
        fs::write(self.dir.join("stop"), [])?;
        for _ in 0..150 {
            if !alive(&v) {
                break;
            }
            ms(20)
        }
        if alive(&v) {
            return err("stop_timeout");
        }
        if self.dir.join("cancel").exists() {
            write(&self.home.join("esc-paused"), &v["session_id"])?;
        }
        if self.dir.join("keyboard.lock").exists() {
            crate::keyboard_hold::release_keys(&self.dir, true, true)?;
        }
        if self.dir.join("cursor.cur").exists() && !self.dir.join("cursor-skipped").exists() {
            let status = Command::new(self.overlay())
                .arg("--recover-cursor")
                .arg(&self.dir)
                .creation_flags(CREATE_NO_WINDOW)
                .status()?;
            if !status.success() {
                return err("recovery_failed");
            }
        }
        for entry in fs::read_dir(&self.dir)? {
            let e = entry?;
            if e.file_type()?.is_file() {
                fs::remove_file(e.path())?
            }
        }
        fs::remove_dir(&self.dir)?;
        Ok(())
    }
    pub fn session(&self, a: &Args) -> R<V> {
        let v = self.record();
        match a.op.as_str() {
            "status" => {
                if self.paused() {
                    return Ok(
                        json!({"session":{"active":false,"paused":true,"reason":"user_cancelled","source":"physical_esc","retryable":false,"message":PAUSE_MESSAGE}}),
                    );
                }
                return Ok(
                    json!({"session":{"active":alive(&v)&&!self.dir.join("cancel").exists(),"overlay_pid":v["pid"],"permission":self.cfg["permission"],"elevated":v["elevated"]}}),
                );
            }
            "resume" => {
                if !self.paused() {
                    return err("not_paused");
                }
                if alive(&v) && !self.dir.join("cancel").exists() {
                    return err("session_in_use");
                }
                self.stop()?;
                fs::remove_file(self.home.join("esc-paused"))?;
                return Ok(json!({"session":{"active":false,"paused":false}}));
            }
            "stop" => {
                self.stop()?;
                return Ok(json!({"session":{"active":false,"paused":self.paused()}}));
            }
            "start" => (),
            _ => return err("invalid_operation"),
        }
        if !desktop::unlocked() {
            return err("desktop_locked");
        }
        if alive(&v) && !self.dir.join("cancel").exists() {
            self.check_session_permission(&v)?;
            return Ok(json!({"session":v}));
        }
        self.stop()?;
        self.check_pause(a)?;
        fs::create_dir(&self.dir)?;
        let mut c = Command::new(self.overlay());
        if let Some(owner) = a.get("mcp-owner") {
            let pid = owner
                .split_once('-')
                .ok_or("invalid_owner")?
                .0
                .parse::<u32>()?;
            c.arg("--owner-pid").arg(pid.to_string());
        }
        for m in ["stop", "cancel", "ready", "error"] {
            c.arg(format!("--{m}-file")).arg(self.dir.join(m));
        }
        let visible = !a.has("no-overlay") && self.cfg["overlay"] != false;
        if visible {
            desktop::layers(self, a, &mut c)?;
        }
        let elevated = permission::elevated()?;
        let (mut child, mode) = diagnostics::trace("overlay_start", || spawn(&mut c, CREATE_NEW_PROCESS_GROUP | DETACHED_PROCESS))?;
        let pid = child.id();
        let mut record = json!({"session_id":now().to_string(),"active":true,"overlay_visible":visible,"pid":pid,"overlay_pid":pid,"created":born(pid),"launch_mode":mode});
        record["permission"] = self.cfg["permission"].clone();
        record["elevated"] = json!(elevated);
        if let Some(owner) = a.get("mcp-owner") {
            record["mcp_owner"] = json!(owner)
        }
        if let Err(e) = write(&self.dir.join("session.json"), &record) {
            let _ = child.kill();
            return Err(e);
        }
        for _ in 0..250 {
            if child.try_wait()?.is_some() {
                break;
            }
            if self.dir.join("ready").exists() && alive(&record) {
                return Ok(json!({"session":record}));
            }
            ms(20)
        }
        let _ = fs::write(self.dir.join("stop"), []);
        err("overlay_start_failed")
    }
    pub fn launch(&self, a: &Args) -> R<V> {
        let path = fs::canonicalize(a.req("path")?)?;
        if path
            .extension()
            .is_some_and(|x| x.eq_ignore_ascii_case("exe"))
        {
            let (p, mode) = spawn(Command::new(path).args(&a.list), CREATE_NEW_PROCESS_GROUP)?;
            return Ok(json!({"launched":{"pid":p.id(),"launch_mode":mode}}));
        }
        if !a.list.is_empty() {
            return err("invalid_argument");
        }
        let r = unsafe {
            windows_sys::Win32::UI::Shell::ShellExecuteW(
                null_mut(),
                null(),
                wide(&path.to_string_lossy()).as_ptr(),
                null(),
                null(),
                SW_SHOWNORMAL,
            )
        };
        if r as usize <= 32 {
            return err("launch_failed");
        }
        Ok(json!({"launched":{"launch_mode":"shell"}}))
    }
    fn task(&self) -> String {
        let mut hash = DefaultHasher::new();
        self.home.hash(&mut hash);
        format!("AgentComputerUseRust-{:016x}", hash.finish())
    }
    fn taskcmd(&self) -> Command {
        let mut c = Command::new(
            PathBuf::from(env::var_os("SystemRoot").unwrap()).join("System32/schtasks.exe"),
        );
        c.creation_flags(CREATE_NO_WINDOW);
        c
    }
    pub fn host(&mut self, a: &Args) -> R<V> {
        let task = self.task();
        let info = self.home.join("rust-host.json");
        match a.op.as_str() {
            "status" => Ok(json!({"host":{
                "active":alive(&read(&info).unwrap_or_default()),
                "registered":self.home.join("rust-task").is_file(),
                "task":task,
                "state_directory":std::path::absolute(&self.home)?,
            }})),
            "stop" => {
                fs::write(self.home.join("exit"), [])?;
                Ok(json!({"host":{"stopping":true}}))
            }
            "provision" => Err(CommandError {
                code: "host_scheduler_requires_powershell",
                message: "Run .\\cu.ps1 host provision in the interactive PowerShell.".into(),
            }
            .into()),
            "serve" => {
                let _lock = lock(&self.home.join("host.lock"))?;
                let pid = std::process::id();
                let _ = fs::remove_file(self.home.join("exit"));
                let epoch = now().to_string();
                let pipe = std::sync::Arc::new(ipc::Pipe::listen(&epoch)?);
                write(&info, &json!({"pid":pid,"created":born(pid),"epoch":epoch}))?;
                let mut last = Instant::now();
                let mut stopping = false;
                let mut owner = None;
                while !stopping
                    && !owner
                        .as_ref()
                        .is_some_and(|p: &std::os::windows::io::OwnedHandle| {
                            use std::os::windows::io::AsRawHandle;
                            unsafe { WaitForSingleObject(p.as_raw_handle(), 0) != WAIT_TIMEOUT }
                        })
                    && last.elapsed() < Duration::from_secs(600)
                    && !self.home.join("exit").exists()
                    && !self.dir.join("cancel").exists()
                {
                    if pipe.serve_one(
                        &epoch,
                        || {
                            last.elapsed() >= Duration::from_secs(600)
                                || self.home.join("exit").exists()
                                || self.dir.join("cancel").exists()
                        },
                        |args| {
                            let result = (|| -> R<V> {
                                let a = Args::parse(&args)?;
                                if a.cmd == "host" {
                                    return err("invalid_command");
                                }
                                let mut app = App::new()?;
                                app.client = Some(pipe.clone());
                                let result = app.run(&a);
                                if result.is_ok() && a.cmd == "session" && a.op == "start" {
                                    owner = None;
                                    if let Some(token) = a.get("mcp-owner") {
                                        use std::os::windows::io::FromRawHandle;
                                        let pid = token
                                            .split_once('-')
                                            .ok_or("invalid_owner")?
                                            .0
                                            .parse::<u32>()?;
                                        let h = unsafe { OpenProcess(SYNCHRONIZE_MASK, 0, pid) };
                                        if h.is_null() {
                                            stopping = true;
                                            return err("client_disconnected");
                                        }
                                        owner = Some(unsafe {
                                            std::os::windows::io::OwnedHandle::from_raw_handle(h)
                                        });
                                    }
                                }
                                stopping = a.cmd == "session" && a.op == "stop" && result.is_ok();
                                result
                            })();
                            result.unwrap_or_else(|e| error(&*e))
                        },
                    ) {
                        last = Instant::now()
                    }
                }
                let _ = fs::remove_file(info);
                let _guard = lock(&self.home.join("rust.lock"))?;
                self.stop()?;
                Ok(json!({"host":{"active":false}}))
            }
            _ => err("invalid_operation"),
        }
    }
    pub fn route_checked(&mut self, args: &[String], a: &Args) -> R<V> {
        let result = self.route(args, a);
        if let Err(e) = self.check_pause(a) {
            let mut cancelled = error(&*e);
            if let Some(batch) = result.as_ref().ok().and_then(|v| v.get("batch")) {
                let mut info = batch.clone();
                if let Some(fields) = info.as_object_mut() {
                    fields.remove("final");
                }
                cancelled["batch"] = info;
            }
            return Ok(cancelled);
        }
        result
    }
    fn route(&mut self, args: &[String], a: &Args) -> R<V> {
        self.check_pause(a)?;
        if self.cfg["permission"] == "turbo" || a.cmd == "config" {
            return self.run(a);
        }
        if a.cmd == "session" && (a.op == "resume" || (self.paused() && a.op == "status")) {
            return self.run(a);
        }
        if matches!(
            a.cmd.as_str(),
            "host" | "doctor" | "gpu-probe" | "windows" | "apps" | "analyze"
        ) {
            return self.run(a);
        }
        let ready = || alive(&read(&self.home.join("rust-host.json")).unwrap_or_default());
        if !ready() {
            if !(a.cmd == "session"
                && a.op == "start"
                && a.has("agent-managed")
                && self.home.join("rust-task").exists())
            {
                return self.run(a);
            }
            if !self
                .taskcmd()
                .args(["/run", "/tn", &self.task()])
                .output()?
                .status
                .success()
            {
                return err("host_unavailable");
            }
            for _ in 0..300 {
                if ready() {
                    break;
                }
                ms(30)
            }
            if !ready() {
                return err("host_unavailable");
            }
        }
        if a.cmd == "session" && a.op == "stop" && a.get("mcp-owner").is_none() && self.dir.exists()
        {
            let _ = fs::write(self.dir.join("stop"), []);
        }
        let _lock = lock(&self.home.join("client.lock"))?;
        let host = read(&self.home.join("rust-host.json")).map_err(|_| "host_disconnected")?;
        let mut args = args.to_vec();
        for i in 1..args.len() {
            if matches!(
                args[i - 1].as_str(),
                "--file"
                    | "--text-file"
                    | "--value-file"
                    | "--save-screenshot"
                    | "--path"
                    | "--cursor-icon"
            ) && args[i] != "default"
            {
                args[i] = env::current_dir()?
                    .join(&args[i])
                    .to_string_lossy()
                    .into_owned();
            }
        }
        ipc::request(&host, &args, a.may_activate())
    }
}
