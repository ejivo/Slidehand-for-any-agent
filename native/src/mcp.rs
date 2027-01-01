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
        {"name":"acu_snapshot","description":"For browser reading, request the default snapshot once. Use state.text when source=uia_document, otherwise inspect the OCR report. Use find for labels, controls for UI Automation, delta for changes including revisits. Reuse only a retained base_id. page.known is a structural hint. Verify live targets. Request include_image only for visual or unresolved targets. Coordinates are screenshot pixels.",
         "inputSchema":{"type":"object","properties":{"window":{"type":"integer","minimum":1},"activate":{"type":"boolean"},"controls":{"type":"boolean"},"find":{"type":"string","minLength":1},"delta":{"type":"boolean"},"base_id":{"type":"string"},"page_region":{"type":"string","description":"Fixed button x,y,width,height in original screenshot pixels. Reuse page.verify with --verify-page."},"local_ocr":{"type":"boolean"},"include_image":{"type":"boolean"}},"additionalProperties":false}},
        {"name":"acu_batch","description":"Run 1-24 desktop CLI argument arrays in order. Use snapshot, expect-text, click-label, click, move, scroll, hold, drag, type, key, key-down, key-up, select, perform, set-value. Default input gap 1 s with verified fast paths. Set --action-gap-ms 1000..5000 for slow targets. Add --verify-text LABEL and optional --verify-ms 0..5000 to check text after a step. For known visual states use --verify-color X,Y,RRGGBB;X,Y,RRGGBB with original screenshot coordinates after click, type, hold, scroll or key. Use --verify-page with page.verify for fixed buttons on animated backgrounds, or --verify-page ID for a previously confirmed visual page from preview.page.id (kind=visual), optionally alongside --verify-color. Requires two matching frames. Stop on failure. Do not replay if phase=verify. summary=true omits the last result.",
         "inputSchema":{"type":"object","properties":{"summary":{"type":"boolean"},"steps":{"type":"array","minItems":1,"maxItems":24,"items":{"type":"array","minItems":1,"items":{"type":"string"}}}},"required":["steps"],"additionalProperties":false}}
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
                    "find" | "base_id" | "page_region" if v.is_string() => {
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
        "acu_batch"
            if fields
                .iter()
                .all(|(k, v)| k == "steps" || (k == "summary" && v.is_boolean())) =>
        {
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
                            | "request-token"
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
            if p["summary"] == true {
                out.push("--compact".into());
            }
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

use std::os::windows::io::{AsRawHandle, FromRawHandle, OwnedHandle};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex};

// One event per request, shared with the optional Windows host.
pub struct Signal(OwnedHandle);
impl Signal {
    fn create(token: &str) -> R<Self> {
        let name = wide(&format!("Local\\Slidehand-request-{token}"));
        let h = unsafe { CreateEventW(null(), 1, 0, name.as_ptr()) };
        if h.is_null() {
            return err("cancel_unavailable");
        }
        Ok(Self(unsafe { OwnedHandle::from_raw_handle(h) }))
    }
    pub fn open(token: &str) -> R<Self> {
        if token.is_empty()
            || token.len() > 64
            || !token.bytes().all(|c| c.is_ascii_digit() || c == b'-')
        {
            return err("invalid_request_token");
        }
        let name = wide(&format!("Local\\Slidehand-request-{token}"));
        let h = unsafe { OpenEventW(0x0010_0000, 0, name.as_ptr()) };
        if h.is_null() {
            return err("cancel_unavailable");
        }
        Ok(Self(unsafe { OwnedHandle::from_raw_handle(h) }))
    }
    pub fn cancelled(&self) -> bool {
        unsafe { WaitForSingleObject(self.0.as_raw_handle(), 0) != WAIT_TIMEOUT }
    }
    fn signal(&self) {
        unsafe {
            SetEvent(self.0.as_raw_handle());
        }
    }
}
type Requests = Arc<Mutex<HashMap<String, (String, Signal)>>>;
static DISCONNECTED: AtomicBool = AtomicBool::new(false);

enum Incoming {
    Wake,
    Invalid,
    Request(V, Option<String>),
}
type Sender = mpsc::SyncSender<Incoming>;
fn disconnect(tx: &Sender) {
    DISCONNECTED.store(true, Ordering::Release);
    let _ = tx.try_send(Incoming::Wake);
}

fn watch_agent(tx: Sender) {
    use std::os::windows::io::AsRawHandle;
    use windows_sys::Win32::System::Pipes::GetNamedPipeServerProcessId;
    let mut pid = 0;
    unsafe {
        if GetNamedPipeServerProcessId(io::stdin().as_raw_handle(), &mut pid) == 0
            || pid == 0
            || pid == std::process::id()
        {
            return;
        }
        let handle = OpenProcess(0x0010_0000, 0, pid);
        if handle.is_null() {
            return;
        }
        let raw = handle as usize;
        std::thread::spawn(move || {
            let exited = WaitForSingleObject(raw as _, u32::MAX) == 0;
            CloseHandle(raw as _);
            if exited {
                disconnect(&tx);
            }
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
    fn new(dir: PathBuf, home: PathBuf, session: V, wake: Sender) -> Self {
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
                    let _ = wake.try_send(Incoming::Wake);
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
    requests: Requests,
    token: Option<String>,
    wake: Sender,
    watch: Option<EscapeWatch>,
    owner: String,
    initialized: bool,
    active: bool,
    last: Instant,
}
impl Connection {
    fn new(wake: Sender) -> Self {
        Self {
            wake,
            requests: Requests::default(),
            token: None,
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
        if let Some(token) = &self.token {
            args.push(format!("--request-token={token}"));
        }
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
                json!({"protocolVersion":protocol,"capabilities":{"tools":{},"logging":{}},"serverInfo":{"name":"slidehand","version":env!("CARGO_PKG_VERSION")}})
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
    let (tx, rx) = mpsc::sync_channel(16);
    watch_agent(tx.clone());
    let mut conn = Connection::new(tx.clone());
    let requests = conn.requests.clone();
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
                    // Consume cancellation on the reader, even while dispatch is blocked.
                    let mut registered = None;
                    let parsed = serde_json::from_slice::<V>(&line);
                    if let Ok(req) = &parsed {
                        if req["jsonrpc"] == "2.0"
                            && req.get("id").is_none()
                            && req["method"] == "notifications/cancelled"
                        {
                            let id = req["params"]["requestId"].to_string();
                            if let Some((_, event)) = requests.lock().unwrap().get(&id) {
                                event.signal();
                            }
                            continue;
                        }
                        let id = &req["id"];
                        if req["jsonrpc"] == "2.0"
                            && req["method"] == "tools/call"
                            && (id.is_string() || id.is_i64() || id.is_u64())
                            && matches!(
                                req["params"]["name"].as_str(),
                                Some("acu_batch" | "acu_snapshot")
                            )
                        {
                            let mut active = requests.lock().unwrap();
                            let key = id.to_string();
                            let token = format!("{}-{}", std::process::id(), now());
                            if active.contains_key(&key) {
                                let _ = send(
                                    &json!({"jsonrpc":"2.0","id":id,"error":{"code":-32600,"message":"Duplicate request id"}}),
                                );
                                continue;
                            }
                            let Ok(event) = Signal::create(&token) else {
                                break;
                            };
                            active.insert(key.clone(), (token, event));
                            registered = Some(key);
                        }
                    }
                    let message = match parsed {
                        Ok(req) => Incoming::Request(req, registered),
                        Err(_) => Incoming::Invalid,
                    };
                    if let Err(failed) = tx.try_send(message) {
                        let mpsc::TrySendError::Full(message) = failed else {
                            break;
                        };
                        if let Incoming::Request(req, key) = message {
                            if let Some(key) = key {
                                requests.lock().unwrap().remove(&key);
                            }
                            if let Some(id) = req.get("id") {
                                let _ = send(
                                    &json!({"jsonrpc":"2.0","id":id,"error":{"code":-32000,"message":"Queue full"}}),
                                );
                            }
                        }
                    }
                }
                _ => break,
            }
        }
        disconnect(&tx);
    });
    loop {
        if DISCONNECTED.load(Ordering::Acquire) {
            break;
        }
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
        if conn
            .watch
            .as_ref()
            .is_some_and(|w| w.cancelled.load(Ordering::Acquire))
        {
            conn.cleanup();
        }
        if DISCONNECTED.load(Ordering::Acquire) {
            break;
        }
        let reply = match line {
            Incoming::Wake => continue,
            Incoming::Request(req, key) => {
                if let Some(k) = key.as_ref() {
                    conn.token = conn.requests.lock().unwrap().get(k).map(|(t, _)| t.clone());
                }
                let reply = conn.dispatch(req);
                conn.token = None;
                if let Some(k) = key {
                    conn.requests.lock().unwrap().remove(&k);
                }
                reply
            }
            Incoming::Invalid => Some(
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
    fn request_events_are_isolated() {
        let token = format!("{}-{}", std::process::id(), now());
        let event = Signal::create(&token).unwrap();
        let worker = Signal::open(&token).unwrap();
        let other = Signal::create(&format!("{token}-1")).unwrap();
        assert!(!worker.cancelled());
        event.signal();
        assert!(worker.cancelled());
        assert!(!other.cancelled());
        assert!(Signal::open("../outside").is_err());
    }
    #[test]
    fn constrain_arguments() {
        assert!(argv(
            "acu_batch",
            &json!({"summary":"true","steps":[["snapshot"]]})
        )
        .is_err());
        assert!(argv(
            "acu_batch",
            &json!({"steps":[["snapshot","--request-token=1"]]})
        )
        .is_err());
        let compact = argv("acu_batch", &json!({"summary":true,"steps":[["snapshot"]]})).unwrap();
        assert!(Args::parse(&compact).unwrap().has("compact"));
        assert!(argv("acu_batch", &json!({"steps":[["type","--text-file=test"]]})).is_err());
        assert!(argv("acu_snapshot", &json!({"window":0})).is_err());
        let region = argv("acu_snapshot", &json!({"window":123,"page_region":"10,20,80,32"})).unwrap();
        assert_eq!(Args::parse(&region).unwrap().get("page-region"), Some("10,20,80,32"));
        let a =
            Args::parse(&argv("acu_snapshot", &json!({"find":"--window","delta":true})).unwrap())
                .unwrap();
        assert_eq!(a.get("find"), Some("--window"));
        assert!(a.has("delta") && a.has("fast"));
    }
}
