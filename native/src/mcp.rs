use super::*;
use std::{
    io::{self, BufRead, Read, Write},
    sync::mpsc,
};

const LIMIT: usize = 1_048_576;
const IDLE: Duration = Duration::from_secs(600);
fn tools() -> V {
    json!({"tools":[
        {"name":"acu_session","description":"Start authorized control. Stop when done. On user_cancelled or paused stop the entire task and wait. Only after a new explicit user instruction use resume to clear the pause, then start a fresh session.",
         "inputSchema":{"type":"object","properties":{"action":{"enum":["start","status","stop","resume"],"type":"string"}},"required":["action"],"additionalProperties":false}},
        {"name":"acu_windows","description":"List windows in the current control session.",
         "inputSchema":{"type":"object","properties":{},"additionalProperties":false}},
        {"name":"acu_snapshot","description":"Use OCR rows first. Use find for labels, controls for UI Automation, delta for changes. Request include_image only for visual or unresolved targets. Coordinates are screenshot pixels.",
         "inputSchema":{"type":"object","properties":{"window":{"type":"integer","minimum":1},"activate":{"type":"boolean"},"controls":{"type":"boolean"},"find":{"type":"string","minLength":1},"delta":{"type":"boolean"},"base_id":{"type":"string"},"local_ocr":{"type":"boolean"},"include_image":{"type":"boolean"}},"additionalProperties":false}},
        {"name":"acu_batch","description":"Run 1 to 24 desktop CLI argument arrays in order. Each value is a string. Use snapshot, expect-text, click-label, click, move, scroll, hold, drag, type, key, key-down, key-up, select, perform, set-value. Confirmed same-field editing, Enter and verified next-button links skip fixed gaps. For navigation use key --key enter --expect-ready NEXT or expect-text to wait for the new page. Unverified transitions keep a 1 s fallback. For slow windows add --action-gap-ms 1000..5000 to the next input. For an authorized reversible action in the foreground, invoke-button --window ID --text NAME --expect-name NEW invokes one unique button and checks the same button for NEW. Use --expect-ready NEXT instead of --expect-name for a different button that becomes ready. The next step must invoke NEXT in the same window. Check batch.verified. Never retry outcome_unknown. After a full controls snapshot, expect-button --window ID --observation-id STAMP --text NAME checks an observed button without clicking. In the same process, button-delta --window ID --observation-id STAMP reports observed button changes since that snapshot. Check pending, virtual and untracked counts. Partial reports never authorize input. Refresh the snapshot before acting on layout changes or full_observation_required. Stops on failure. Returns last result.",
         "inputSchema":{"type":"object","properties":{"steps":{"type":"array","minItems":1,"maxItems":24,"items":{"type":"array","minItems":1,"items":{"type":"string"}}}},"required":["steps"],"additionalProperties":false}}
    ]})
}
fn argv(name: &str, p: &V) -> R<Vec<String>> {
    let fields = p.as_object().ok_or("invalid_arguments")?;
    let mut out = vec![];
    match name {
        "acu_session" if fields.len() == 1 => {
            let action = p["action"].as_str().ok_or("invalid_action")?;
            if !matches!(action, "start" | "status" | "stop" | "resume") {
                return err("invalid_action");
            }
            out.extend(["session".into(), action.into()]);
        }
        "acu_windows" if fields.is_empty() => out.push("windows".into()),
        "acu_snapshot" => {
            out.extend(["snapshot".into(), "--llm".into()]);
            if p["controls"] != true {
                out.push("--fast".into())
            }
            for (k, v) in fields {
                let flag = k.replace('_', "-");
                match k.as_str() {
                    "window" if v.as_u64().is_some_and(|n| n > 0) => {
                        out.push(format!("--window={v}"))
                    }
                    "find" | "base_id" if v.is_string() => {
                        out.push(format!("--{flag}={}", v.as_str().unwrap()))
                    }
                    "controls" if v.is_boolean() => (),
                    "activate" | "delta" | "local_ocr" | "include_image" if v.is_boolean() => {
                        if v == true {
                            out.push(format!("--{flag}"))
                        }
                    }
                    _ => return err("invalid_arguments"),
                }
            }
        }
        "acu_batch" if fields.len() == 1 => {
            let rows: Vec<Vec<String>> = serde_json::from_value(p["steps"].clone())?;
            if !(1..=24).contains(&rows.len()) {
                return err("invalid_batch");
            }
            for row in &rows {
                let a = Args::parse(row)?;
                if a.v.keys().any(|k| {
                    matches!(
                        k.as_str(),
                        "file"
                            | "save-screenshot"
                            | "path"
                            | "prepare-pointer"
                            | "auto-pointer"
                            | "probe"
                            | "mcp-owner"
                    ) || k.ends_with("-file")
                }) {
                    return err("invalid_option");
                }
            }
            out.extend([
                "batch".into(),
                "--auto-pointer".into(),
                format!("--steps={}", p["steps"]),
            ]);
        }
        _ => return err("invalid_arguments"),
    }
    Ok(out)
}

fn send(v: &V) -> io::Result<()> {
    let mut output = io::stdout().lock();
    writeln!(output, "{v}")?;
    output.flush()
}

use std::sync::atomic::{AtomicBool, Ordering};
static DISCONNECTED: AtomicBool = AtomicBool::new(false);

fn disconnect(tx: &mpsc::SyncSender<Vec<u8>>) {
    DISCONNECTED.store(true, Ordering::Release);
    let _ = tx.try_send(Vec::new());
}

fn watch_agent(tx: mpsc::SyncSender<Vec<u8>>) {
    use std::os::windows::io::AsRawHandle;
    use windows_sys::Win32::System::Pipes::GetNamedPipeServerProcessId;
    let mut pid = 0;
    unsafe {
        if GetNamedPipeServerProcessId(io::stdin().as_raw_handle(), &mut pid) == 0
            || pid == 0 || pid == std::process::id() {
            return;
        }
        let handle = OpenProcess(0x0010_0000, 0, pid);
        if handle.is_null() { return; }
        let raw = handle as usize;
        std::thread::spawn(move || {
            let exited = WaitForSingleObject(raw as _, u32::MAX) == 0;
            CloseHandle(raw as _);
            if exited { disconnect(&tx); }
        });
    }
}

// Independent of stdin and blocking UIA/OCR calls. Only watch the owning session.
struct EscapeWatch {
    cancelled: std::sync::Arc<AtomicBool>,
    stop: mpsc::Sender<()>,
    worker: Option<std::thread::JoinHandle<()>>,
}
impl EscapeWatch {
    fn new(dir: PathBuf, home: PathBuf, session: V, wake: mpsc::SyncSender<Vec<u8>>) -> Self {
        let cancelled = std::sync::Arc::new(AtomicBool::new(false));
        let signal = cancelled.clone();
        let (stop, rx) = mpsc::channel();
        let worker = std::thread::spawn(move || {
            let cancel = dir.join("cancel");
            let saved = home.join("esc-paused");
            loop {
                if DISCONNECTED.load(Ordering::Acquire) {
                    if read(&dir.join("session.json")).is_ok_and(|v| v["session_id"] == session) {
                        let _ = fs::write(dir.join("stop"), []);
                    }
                    break;
                }
                if (cancel.exists()
                    && read(&dir.join("session.json")).is_ok_and(|v| v["session_id"] == session))
                    || (saved.exists() && read(&saved).is_ok_and(|v| v == session))
                {
                    let _ = send(&json!({"jsonrpc":"2.0","method":"notifications/message",
                        "params":{"level":"emergency","logger":"slidehand","data":{
                            "code":"user_cancelled","source":"physical_esc","paused":true,
                            "retryable":false,"message":PAUSE_MESSAGE}}}));
                    signal.store(true, Ordering::Release);
                    let _ = wake.try_send(Vec::new());
                    break;
                }
                if !matches!(
                    rx.recv_timeout(Duration::from_millis(20)),
                    Err(mpsc::RecvTimeoutError::Timeout)
                ) {
                    break;
                }
            }
        });
        Self {
            cancelled,
            stop,
            worker: Some(worker),
        }
    }
}
impl Drop for EscapeWatch {
    fn drop(&mut self) {
        let _ = self.stop.send(());
        if let Some(worker) = self.worker.take() {
            let _ = worker.join();
        }
    }
}

struct Connection {
    wake: mpsc::SyncSender<Vec<u8>>,
    watch: Option<EscapeWatch>,
    owner: String,
    initialized: bool,
    active: bool,
    last: Instant,
}
impl Connection {
    fn new(wake: mpsc::SyncSender<Vec<u8>>) -> Self {
        Self {
            wake,
            owner: format!("{}-{}", std::process::id(), now()),
            watch: None,
            initialized: false,
            active: false,
            last: Instant::now(),
        }
    }
    fn call(&mut self, name: &str, params: &V) -> R<V> {
        let mut args = argv(name, params)?;
        let mut app = App::new()?;
        let a = Args::parse(&args)?;
        app.check_pause(&a)?;
        if !self.active && name != "acu_session" {
            return err("no_active_session");
        }
        if !self.active && name == "acu_session" && params["action"] == "stop" {
            return Ok(json!({"ok":true,"session":{"active":false,"paused":app.paused()}}));
        }
        args.push(format!("--mcp-owner={}", self.owner));
        let a = Args::parse(&args)?;
        if name == "acu_windows" {
            app.check_owner(&self.owner, &a)?;
            app.require()?;
        }
        let mut value = app.route_checked(&args, &a)?;
        if value["ok"] != false {
            if name == "acu_session" {
                match a.op.as_str() {
                    "start" => {
                        if !self.active {
                            self.watch = Some(EscapeWatch::new(
                                app.dir,
                                app.home,
                                value["session"]["session_id"].clone(),
                                self.wake.clone(),
                            ));
                        }
                        self.active = true;
                        if let Some(m) = value["session"].as_object_mut() {
                            m.remove("mcp_owner");
                        }
                    }
                    "stop" | "resume" => {
                        self.watch = None;
                        self.active = false;
                        access::close();
                        vision::close();
                        gpu::close();
                    }
                    _ => (),
                }
            }
            self.last = Instant::now();
            value["ok"] = json!(true);
        }
        Ok(value)
    }
    fn cleanup(&mut self) {
        if self.active {
            let _ = self.call("acu_session", &json!({"action":"stop"}));
            self.watch = None;
            self.active = false;
            access::close();
            vision::close();
            gpu::close();
        }
    }
    fn dispatch(&mut self, req: V) -> Option<V> {
        let id = &req["id"];
        let fail = |code: i32, msg: &str| {
            Some(json!({"jsonrpc":"2.0","id":id,"error":{"code":code,"message":msg}}))
        };
        if req["jsonrpc"] != "2.0" || !req["method"].is_string() {
            return fail(-32600, "Invalid request");
        }
        if req.get("id").is_none() {
            return None;
        }
        if !id.is_string() && !id.is_i64() && !id.is_u64() {
            return fail(-32600, "Invalid request id");
        }
        let params = &req["params"];
        let result = match req["method"].as_str()? {
            "initialize" if !self.initialized => {
                let protocol = match params["protocolVersion"].as_str() {
                    Some(s @ ("2024-11-05" | "2025-03-26" | "2025-06-18" | "2025-11-25")) => s,
                    Some(_) => "2025-11-25",
                    None => return fail(-32602, "Missing protocolVersion"),
                };
                self.initialized = true;
                json!({"protocolVersion":protocol,"capabilities":{"tools":{},"logging":{}},"serverInfo":{"name":"slidehand","version":"0.4.3","labVersion":env!("CARGO_PKG_VERSION")}})
            }
            "ping" => json!({}),
            _ if !self.initialized => return fail(-32002, "Initialize first"),
            "logging/setLevel" => match params["level"].as_str() {
                // Only emergency messages are emitted, at every valid threshold.
                Some(
                    "debug" | "info" | "notice" | "warning" | "error" | "critical" | "alert"
                    | "emergency",
                ) => json!({}),
                _ => return fail(-32602, "Invalid logging level"),
            },
            "tools/list" => tools(),
            "tools/call" => {
                let Some(name) = params["name"].as_str() else {
                    return fail(-32602, "Missing tool name");
                };
                if !matches!(
                    name,
                    "acu_session" | "acu_windows" | "acu_snapshot" | "acu_batch"
                ) {
                    return fail(-32602, "Unknown tool");
                }
                let empty = json!({});
                let result = self
                    .call(name, params.get("arguments").unwrap_or(&empty))
                    .unwrap_or_else(|e| error(&*e));
                json!({"isError":result["ok"]==false,"content":[{"type":"text","text":result.to_string()}]})
            }
            _ => return fail(-32601, "Method not found"),
        };
        Some(json!({"jsonrpc":"2.0","id":id,"result":result}))
    }
}
impl Drop for Connection {
    fn drop(&mut self) {
        self.cleanup()
    }
}
pub fn serve() -> R<()> {
    let (tx, rx) = mpsc::sync_channel(1);
    watch_agent(tx.clone());
    let mut conn = Connection::new(tx.clone());
    std::thread::spawn(move || {
        let mut input = io::stdin().lock();
        loop {
            let mut line = vec![];
            match input
                .by_ref()
                .take((LIMIT + 1) as u64)
                .read_until(b'\n', &mut line)
            {
                Ok(n) if n > 0 && n <= LIMIT => {
                    if tx.send(line).is_err() {
                        break;
                    }
                }
                _ => break,
            }
        }
        disconnect(&tx);
    });
    loop {
        if DISCONNECTED.load(Ordering::Acquire) { break; }
        let wait = if conn.active {
            IDLE.saturating_sub(conn.last.elapsed())
        } else {
            IDLE
        };
        if wait.is_zero() {
            conn.cleanup();
            continue;
        }
        let line = match rx.recv_timeout(wait) {
            Ok(line) => line,
            Err(mpsc::RecvTimeoutError::Timeout) => continue,
            Err(_) => break,
        };
        if conn.watch.as_ref().is_some_and(|w| w.cancelled.load(Ordering::Acquire)) {
            conn.cleanup();
        }
        if line.is_empty() { continue; }
        if DISCONNECTED.load(Ordering::Acquire) {
            break;
        }
        let reply = match serde_json::from_slice(&line) {
            Ok(req) => conn.dispatch(req),
            Err(_) => Some(
                json!({"jsonrpc":"2.0","id":null,"error":{"code":-32700,"message":"Parse error"}}),
            ),
        };
        if let Some(reply) = reply {
            send(&reply)?;
        }
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn no_tools_before_handshake() {
        let mut c = Connection::new(mpsc::sync_channel(1).0);
        assert_eq!(
            c.dispatch(json!({"jsonrpc":"2.0","id":"a","method":"tools/list"}))
                .unwrap()["error"]["code"],
            -32002
        );
        assert!(c.dispatch(json!({"jsonrpc":"2.0","method":"tools/call","params":{"name":"acu_session","arguments":{"action":"start"}}})).is_none());
        assert!(!c.active)
    }
    #[test]
    fn constrain_arguments() {
        assert!(argv("acu_batch", &json!({"steps":[["type","--text-file=test"]]})).is_err());
        assert!(argv("acu_snapshot", &json!({"window":0})).is_err());
        let a =
            Args::parse(&argv("acu_snapshot", &json!({"find":"--window","delta":true})).unwrap())
                .unwrap();
        assert_eq!(a.get("find"), Some("--window"));
        assert!(a.has("delta") && a.has("fast"));
    }
}
