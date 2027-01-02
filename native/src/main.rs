use serde_json::{json, Value as V};
use std::{
    collections::HashMap,
    env, fs,
    os::windows::process::CommandExt,
    path::{Path, PathBuf},
    process::Command,
    ptr::{null, null_mut},
    thread::sleep,
    time::{Duration, Instant, SystemTime, UNIX_EPOCH},
};
use windows_sys::Win32::{
    Foundation::*,
    System::Threading::*,
    UI::{Input::KeyboardAndMouse::*, WindowsAndMessaging::*},
};
mod access;
mod action;
mod banner;
mod cache;
mod desktop;
mod diagnostics;
mod gpu;
mod ipc;
#[path = "../../overlay-src/src/keyboard_hold.rs"]
mod keyboard_hold;
mod lab;
mod engine;
mod mcp;
mod memory;
mod pacing;
mod permission;
mod session;
mod turbo;
mod vision;
type R<T> = Result<T, Box<dyn std::error::Error>>;
fn err<T>(code: &str) -> R<T> {
    Err(code.to_owned().into())
}
#[derive(Debug)]
struct CommandError {
    code: &'static str,
    message: String,
}
impl std::fmt::Display for CommandError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str(&self.message)
    }
}
impl std::error::Error for CommandError {}
fn now() -> u128 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap_or_default()
        .as_nanos()
}
fn wide(s: &str) -> Vec<u16> {
    s.encode_utf16().chain([0]).collect()
}
fn string(s: &[u16]) -> String {
    String::from_utf16_lossy(s.split(|c| *c == 0).next().unwrap())
}
#[test]
fn preview_cli_options() {
    let parse = |line: &str| {
        let args = Args::parse(&line.split_whitespace().map(String::from).collect::<Vec<_>>())?;
        App::preview_options(&args)
    };
    assert_eq!(parse("click").unwrap(), None);
    for cmd in ["click", "type", "hold", "scroll"] {
        assert_eq!(parse(&format!("{cmd} --preview 640 --preview-delay-ms 350")).unwrap(), Some((640, 350)));
    }
    assert!(parse("click --preview 319").is_err());
    assert!(parse("click --preview-delay-ms 3001").is_err());
    assert!(parse("key --preview 800").is_err());
}

fn ms(n: u64) {
    sleep(Duration::from_millis(n))
}
fn read(p: &Path) -> R<V> {
    Ok(serde_json::from_str(
        fs::read_to_string(p)?.trim_start_matches('\u{feff}'),
    )?)
}
fn write(p: &Path, v: &V) -> R<()> {
    write_bytes(p,&serde_json::to_vec(v)?)
}
fn write_bytes(p:&Path,data:&[u8])->R<()>{
    let tmp = p.with_extension(format!("{}.tmp", std::process::id()));
    fs::write(&tmp, data)?;
    fs::rename(tmp, p)?;
    Ok(())
}
fn lock(p: &Path) -> R<fs::File> {
    let f = fs::OpenOptions::new()
        .create(true)
        .truncate(false)
        .read(true)
        .write(true)
        .open(p)?;
    f.try_lock().map_err(|_| "busy")?;
    Ok(f)
}
const PAUSE_MESSAGE: &str = "The user pressed physical Esc. Stop all work on this task now, including other tools. Do not retry or restart. Wait for a new user instruction.";
fn error(e: &(dyn std::error::Error + 'static)) -> V {
    if e.to_string() == "user_cancelled" {
        return json!({"ok":false,"paused":true,"error":{"code":"user_cancelled","source":"physical_esc","retryable":false,"message":PAUSE_MESSAGE}});
    }
    if let Some(detail) = e.downcast_ref::<CommandError>() {
        return json!({"ok":false,"error":{"code":detail.code,"message":detail.message}});
    }
    let text = e.to_string();
    let code = if text.chars().all(|c| c.is_ascii_lowercase() || c == '_') {
        text.as_str()
    } else {
        "runtime_error"
    };
    json!({"ok":false,"error":{"code":code,"message":text}})
}
#[derive(Clone, Default)]
struct Args {
    cmd: String,
    op: String,
    v: HashMap<String, String>,
    list: Vec<String>,
}
impl Args {
    fn may_activate(&self) -> bool {
        match self.cmd.as_str() {
            "snapshot" | "state" => {
                self.has("activate") || (self.cmd == "state" && !self.has("no-activate"))
            }
            "batch" => true,
            "click" | "hold" | "scroll" | "move" | "drag" | "type" | "key" | "key-down"
            | "set-value" | "perform" => !self.has("foreground-only"),
            _ => false,
        }
    }
    fn parse(a: &[String]) -> R<Self> {
        let mut it = a.iter().peekable();
        let mut r = Self {
            cmd: it.next().ok_or("missing_command")?.clone(),
            ..Self::default()
        };
        if it.peek().is_some_and(|x| !x.starts_with("--")) {
            r.op = it.next().unwrap().clone()
        }
        while let Some(k) = it.next() {
            let raw = k.strip_prefix("--").ok_or("invalid_argument")?;
            let (name, value) = if let Some((n, v)) = raw.split_once('=') {
                (n, v)
            } else if matches!(
                raw,
                "fast"
                    | "llm"
                    | "include-image"
                    | "compact"
                    | "no-refresh"
                    | "no-overlay"
                    | "activate"
                    | "no-activate"
                    | "agent-managed"
                    | "no-vision"
                    | "no-text"
                    | "no-screenshot"
                    | "refresh-fast"
                    | "refresh-llm"
                    | "dry-run"
                    | "automatic"
                    | "compare"
                    | "keep-session"
                    | "prepare-pointer"
                    | "auto-pointer"
                    | "delta"
                    | "local-ocr"
                    | "foreground-only"
            ) {
                (raw, "true")
            } else {
                (raw, it.next().ok_or("missing_value")?.as_str())
            };
            if name == "names" || name == "arg" {
                r.list.push(value.into());
                if name == "names" {
                    while it.peek().is_some_and(|v| !v.starts_with("--")) {
                        r.list.push(it.next().unwrap().clone())
                    }
                }
            } else if r.v.insert(name.to_string(), value.to_string()).is_some() {
                return err("duplicate_option");
            }
        }
        Ok(r)
    }
    fn get(&self, k: &str) -> Option<&str> {
        self.v.get(k).map(String::as_str)
    }
    fn req(&self, k: &str) -> R<&str> {
        self.get(k).ok_or_else(|| format!("Missing --{k}").into())
    }
    fn has(&self, k: &str) -> bool {
        self.get(k) == Some("true")
    }
    fn number(&self, k: &str) -> R<i32> {
        Ok(self.req(k)?.parse()?)
    }
    fn limit(&self, k: &str, d: u64, max: u64) -> R<u64> {
        let n = self.get(k).map(str::parse).transpose()?.unwrap_or(d);
        if n > max {
            return err("invalid_argument");
        }
        Ok(n)
    }
    fn text(&self, k: &str) -> R<String> {
        if let Some(path) = self.get(&format!("{k}-file")) {
            if self.get(k).is_some() {
                return err("invalid_argument");
            }
            return Ok(fs::read_to_string(path)?
                .trim_start_matches('\u{feff}')
                .into());
        }
        Ok(self.req(k)?.into())
    }
    fn hwnd(&self) -> R<usize> {
        let h = self.req("window")?.parse()?;
        if h == 0 {
            return err("invalid_window");
        }
        Ok(h)
    }
}
struct App {
    cancel: Option<mcp::Signal>,
    client: Option<std::sync::Arc<ipc::Pipe>>,
    root: PathBuf,
    home: PathBuf,
    dir: PathBuf,
    cfg: V,
    continuing_editor: Option<V>,
    confirmed_label: Option<V>,
    end: Option<Instant>,
}
impl App {
    fn new() -> R<Self> {
        let exe = env::current_exe()?;
        let mut root = exe.parent().unwrap().to_path_buf();
        if root.ends_with("bin") {
            root.pop();
        }
        let home = env::var_os("ACU_HOME")
            .map(PathBuf::from)
            .unwrap_or_else(|| root.join(".acu-state"));
        let mut cfg = json!({"agent_name":"Agent","overlay":true,"edge_glow":true,"edge_glow_opacity":0.55,"replace_system_cursor":false,"cursor_icon":null,"accent_color":"#339CFF","title_template":"{name} 正在使用你的电脑","cancel_text":"按 Esc 取消","gpu_ocr":"ask","uia_enabled":true,"uia_max_depth":10,"uia_max_nodes":400});
        cfg["capture_overlay"] = json!(false);
        cfg["permission"] = json!("standard");
        cfg["page_memory"] = json!(true);
        cfg["action_gap_ms"] = json!(pacing::MIN_MS);
        let file = home.join("config.json");
        if file.exists() {
            let c = read(&file)?;
            cfg.as_object_mut()
                .unwrap()
                .extend(c.as_object().ok_or("invalid_config")?.clone());
        }
        Ok(Self {
            client: None,
            cancel: None,
            root,
            dir: home.join("rust-session"),
            home,
            cfg,
            continuing_editor: None,
            confirmed_label: None,
            end: None,
        })
    }
    fn run(&mut self, a: &Args) -> R<V> {
        match a.cmd.as_str() {
            "doctor" => {
                if a.get("window").is_some(){return desktop::input_diagnostics(a.hwnd()?);}
                return Ok(
                    json!({"version":env!("CARGO_PKG_VERSION"),"api_version":1,"supported_api_versions":[1],"lab":lab::status(self),"runtime":"rust","overlay_exe":self.overlay().is_file(),"interactive_desktop":desktop::unlocked(),"on_demand_host":self.home.join("rust-task").exists(),"page_memory":self.cfg["page_memory"],"memory_limit":memory::LIMIT}),
                )
            }
            "windows" | "apps" => return desktop::list(a.cmd == "apps"),
            "gpu-probe" => return gpu::probe(&self.cfg),
            "analyze" => return vision::offline(self, a),
            _ => (),
        }
        fs::create_dir_all(&self.home)?;
        if a.cmd == "host" {
            return self.host(a);
        }
        if a.cmd == "session" && a.op == "stop" && a.get("mcp-owner").is_none() && self.dir.exists()
        {
            let _ = fs::write(self.dir.join("stop"), []);
        }
        let _lock = lock(&self.home.join("rust.lock"))?;
        cache::reset();
        self.check_pause(a)?;
        self.check_permission(a)?;
        if let Some(owner) = a.get("mcp-owner") {
            self.check_owner(owner, a)?;
            if let Some(token) = a.get("request-token") {
                self.cancel = Some(mcp::Signal::open(token)?);
                self.require()?;
            }
        }
        match a.cmd.as_str() {
            "config" => {
                if a.op == "set" {
                    for (k, v) in &a.v {
                        let key = k.replace('-', "_");
                        if key == "permission" {
                            permission::validate(v)?;
                            if self.cfg["permission"] != v.as_str() && self.session_live() {
                                return err("stop_before_permission_change");
                            }
                        }
                        let item = self.cfg.get_mut(&key).ok_or("invalid_option")?;
                        *item = match key.as_str() {
                            "permission" => json!(v),
                            "action_gap_ms" => json!(pacing::parse_gap(v)?),
                            "gpu_ocr" => {
                                match v.as_str() {
                                    "on" => gpu::check(&self.root)?,
                                    "ask" | "off" => (),
                                    _ => return err("invalid_argument"),
                                }
                                json!(v)
                            }
                            "overlay"
                            | "page_memory"
                            | "edge_glow"
                            | "capture_overlay"
                            | "replace_system_cursor" => match v.as_str() {
                                "on" => json!(true),
                                "off" => json!(false),
                                _ => return err("invalid_argument"),
                            },
                            "cursor_icon" if v == "default" => V::Null,
                            "accent_color"
                                if v.len() != 7
                                    || !v.starts_with('#')
                                    || !v[1..].chars().all(|c| c.is_ascii_hexdigit()) =>
                            {
                                return err("invalid_argument")
                            }
                            "title_template" if !v.contains("{name}") => {
                                return err("invalid_argument")
                            }
                            "agent_name" | "title_template" | "cancel_text" | "accent_color"
                            | "cursor_icon" => json!(v),
                            _ => return err("invalid_option"),
                        };
                    }
                    write(&self.home.join("config.json"), &self.cfg)?;
                } else if a.op != "show" {
                    return err("invalid_operation");
                }
                Ok(json!({"config":self.cfg}))
            }
            "session" => self.session(a),
            "batch" => self.batch(a),
            _ => {
                self.before_step(a)?;
                self.execute(a)
            }
        }
    }
    fn batch(&mut self, a: &Args) -> R<V> {
        let rows: Vec<Vec<String>> = if let Some(data) = a.get("steps") {
            if data.len() > 1_048_576 || a.get("file").is_some() {
                return err("invalid_batch");
            }
            serde_json::from_str(data)?
        } else {
            let f = Path::new(a.req("file")?);
            if f.metadata()?.len() > 1048576 {
                return err("invalid_batch");
            }
            serde_json::from_value(read(f)?)?
        };
        if !(1..=24).contains(&rows.len()) {
            return err("invalid_batch");
        }
        let mut steps = rows
            .iter()
            .map(|row| Args::parse(row))
            .collect::<R<Vec<_>>>()?;
        if steps.iter().any(lab::requested) && engine::get(self).is_none() {
            for step in &steps {self.check_permission(step)?;}
            if steps
                .iter()
                .any(|s| s.get("verify-text").is_some() || s.get("verify-ms").is_some() || s.get("verify-color").is_some() || s.get("verify-page").is_some())
            {
                return err("split_lab_batch");
            }
            return lab::batch(self, &steps, &rows);
        }
        for s in &mut steps {
            self.check_permission(s)?;
            self.action_gap(s)?;
            if s.get("verify-color").is_some() || s.get("verify-page").is_some() {
                if s.get("verify-text").is_some() || s.has("dry-run")
                    || !matches!(s.cmd.as_str(), "click" | "scroll" | "hold" | "type" | "key") {
                    return err("invalid_condition");
                }
                let win = desktop::info(s.hwnd()?)?;
                if let Some(page) = s.get("verify-page") {
                    if self.cfg["page_memory"] != true {
                        return err("page_memory_disabled");
                    }
                    memory::known_visual(&self.home, &win, page)?;
                }
                let points = s.get("verify-color").map(vision::color_points).transpose()?.unwrap_or_default();
                let [_, _, w, h] = desktop::capture_rect(&win)?;
                if points.iter().any(|&(x, y, _)| x >= w.max(0) as u32 || y >= h.max(0) as u32) {
                    return err("invalid_condition");
                }
                if s.limit("verify-ms", 1500, 5000)? < 100 {
                    return err("invalid_condition");
                }
            } else if let Some(label) = s.get("verify-text") {
                if label.trim().is_empty() || s.cmd == "key-up" || s.has("dry-run") {
                    return err("invalid_condition");
                }
                s.hwnd()?;
                s.limit("verify-ms", 1500, 5000)?;
            } else if s.get("verify-ms").is_some() {
                return err("invalid_condition");
            }
            if a.has("auto-pointer") && matches!(s.cmd.as_str(), "click" | "scroll" | "click-label")
            {
                s.v.insert("auto-pointer".into(), "true".into());
            }
            if let Some(label) = s.get("if-text") {
                if label.trim().is_empty() || s.cmd == "key-up" {
                    return err("invalid_condition");
                }
                s.hwnd()?;
                s.limit("if-wait-ms", 0, 5000)?;
            }
            if !matches!(
                s.cmd.as_str(),
                "snapshot"
                    | "state"
                    | "expect-text"
                    | "click-label"
                    | "click"
                    | "move"
                    | "drag"
                    | "scroll"
                    | "hold"
                    | "type"
                    | "key"
                    | "key-down"
                    | "key-up"
                    | "select"
                    | "set-value"
                    | "perform"
            ) {
                return err("invalid_batch");
            }
        }
        self.end = Some(Instant::now() + Duration::from_secs(60));
        let mut held = Vec::new();
        let mut skipped = Vec::new();
        let mut last = V::Null;
        let mut verified = Vec::new();
        for (i, s) in steps.iter().enumerate() {
            let mut verifying = false;
            let step = (|| -> R<V> {
                // Check conditions against the settled window, before resolving the target.
                if i > 0 && !skipped.contains(&i) && self.ready_pair(&steps[i - 1], s) {
                    self.require()?;
                    self.continuing_editor = None;
                    self.confirmed_label = None;
                } else {
                    self.before_step(s)?;
                }
                if let Some(label) = s.get("if-text") {
                    let mut probe = Args {
                        cmd: "expect-text".into(),
                        ..Default::default()
                    };
                    probe.v.insert("window".into(), s.req("window")?.into());
                    probe.v.insert("text".into(), label.into());
                    probe
                        .v
                        .insert("wait-ms".into(), s.get("if-wait-ms").unwrap_or("0").into());
                    probe.v.insert("probe".into(), "true".into());
                    if let Err(e) = self.execute(&probe) {
                        if e.to_string() == "text_not_found" {
                            skipped.push(i + 1);
                            return Ok(json!({"skipped":true}));
                        }
                        return Err(e);
                    }
                    self.require()?;
                }
                let k = if matches!(s.cmd.as_str(), "key-down" | "key-up") {
                    let code = action::vk(s.req("key")?)?;
                    Some((code, self.dir.join(format!("held-key-{code:03}")).exists()))
                } else {
                    None
                };
                let mut action = s.clone();
                action.v.remove("verify-color");
                action.v.remove("verify-page");
                let result = self.execute(&action)?;
                if s.get("verify-color").is_some() || s.get("verify-page").is_some() {
                    verifying = true;
                    if result["ok"] == false || !result["pointer"].is_null() {
                        return err("action_unconfirmed");
                    }
                    self.verify_visual(s)?;
                    verified.push(i + 1);
                }
                if let Some((code, exists)) = k {
                    if s.cmd == "key-up" {
                        held.retain(|(v, _)| *v != code);
                    } else if !exists {
                        held.push((code, s.req("key")?.to_owned()));
                    }
                }
                if let Some(label) = s.get("verify-text") {
                    verifying = true;
                    let mut probe = Args {
                        cmd: "expect-text".into(),
                        ..Default::default()
                    };
                    probe.v.insert("window".into(), s.req("window")?.into());
                    probe.v.insert("text".into(), label.into());
                    probe.v.insert(
                        "wait-ms".into(),
                        s.get("verify-ms").unwrap_or("1500").into(),
                    );
                    probe.v.insert("probe".into(), "true".into());
                    self.execute(&probe)?;
                    verified.push(i + 1);
                }
                Ok(result)
            })();
            match step {
                Ok(v) => last = v,
                Err(e) => {
                    let mut failed = Vec::new();
                    for (_, key) in held.into_iter().rev() {
                        let mut up = Args {
                            cmd: "key-up".into(),
                            ..Default::default()
                        };
                        up.v.insert("key".into(), key.clone());
                        if self.act(&up).is_err() {
                            failed.push(key)
                        }
                    }
                    let mut v = error(&*e);
                    v["batch"] = json!({"step":i+1,"completed":i-skipped.len(),"command":s.cmd,"skipped":skipped,"release_failed":failed});
                    v["batch"]["verified"] = json!(verified);
                    if verifying {
                        v["batch"]["phase"] = json!("verify");
                        v["error"]["retryable"] = json!(false);
                    }
                    return Ok(v);
                }
            }
        }
        let mut batch =
            json!({"completed":steps.len()-skipped.len(),"skipped":skipped,"verified":verified});
        if !a.has("compact") {
            batch["final"] = last;
        }
        Ok(json!({"batch":batch}))
    }
    fn preview_options(a: &Args) -> R<Option<(u32, u64)>> {
        if a.get("preview").is_none() && a.get("preview-delay-ms").is_none() {
            return Ok(None);
        }
        if !matches!(a.cmd.as_str(), "click" | "type" | "hold" | "scroll")
            || a.has("prepare-pointer") || a.has("dry-run")
        {
            return err("invalid_preview");
        }
        let width = a.limit("preview", 800, 1920)? as u32;
        if width < 320 {
            return err("invalid_preview");
        }
        Ok(Some((width, a.limit("preview-delay-ms", 0, 3000)?)))
    }
    fn execute(&self, a: &Args) -> R<V> {
        self.require()?;
        if a.get("verify-color").is_some() || a.get("verify-page").is_some() {
            return err("batch_required");
        }
        if let Some((width, delay)) = Self::preview_options(a)? {
            let window = a.hwnd()?;
            let mut step = a.clone();
            step.v.remove("preview");
            step.v.remove("preview-delay-ms");
            step.v.insert("no-refresh".into(), "true".into());
            let action = Instant::now();
            let mut result = self.execute_inner(&step)?;
            result["action_ms"] = json!(action.elapsed().as_millis());
            if result["ok"] != false && result["pointer"].is_null() {
                let start = Instant::now();
                result["preview"] = diagnostics::reply("preview", || self.action_preview(window, width, delay))
                    .unwrap_or_else(|e| error(&*e));
                self.require()?;
                result["preview_ms"] = json!(start.elapsed().as_millis());
            }
            return Ok(result);
        }
        self.execute_inner(a)
    }
    fn execute_inner(&self, a: &Args) -> R<V> {
        if !matches!(a.cmd.as_str(), "snapshot"|"state") && !a.has("prepare-pointer") {
            if let Some(executor) = engine::get(self) {
                if let Some(value) = diagnostics::trace("lab_execute", || engine::dispatch(self,a,executor))? {
                    return Ok(value);
                }
                self.require()?;
                let mut value = diagnostics::reply("main_fallback", || self.local_execute(a))?;
                value["executor"]=json!("main");
                return Ok(value);
            }
        }
        self.local_execute(a)
    }
    fn local_execute(&self,a:&Args)->R<V>{
        match a.cmd.as_str() {
            "state" | "snapshot" => diagnostics::reply("snapshot", || self.observe(a)),
            "launch" => {
                let result = diagnostics::reply("launch", || self.launch(a))?;
                self.mark_action()?;
                Ok(result)
            }
            "click-label" | "expect-text" => self.wait_label(a),
            _ => diagnostics::reply("input", || self.act(a)),
        }
    }
}
fn main() {
    unsafe {
        windows_sys::Win32::UI::HiDpi::SetProcessDpiAwarenessContext(
            windows_sys::Win32::UI::HiDpi::DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2,
        );
        let _ = windows::Win32::System::WinRT::RoInitialize(
            windows::Win32::System::WinRT::RO_INIT_MULTITHREADED,
        );
    }
    let args: Vec<_> = env::args().skip(1).collect();
    if turbo::is_worker() {
        if let Err(e) = turbo::serve(&args) {
            eprintln!("{e}");
            std::process::exit(1);
        }
        return;
    }
    if args == ["mcp"] {
        let result = mcp::serve();
        access::close();
        vision::close();
        gpu::close();
        if let Err(e) = result {
            eprintln!("{e}");
            std::process::exit(1);
        }
        return;
    }
    let mut v = Args::parse(&args)
        .and_then(|a| {
            if a.cmd == "host" && a.op == "serve" {
                if let Some(path) = a.get("installation") {
                    env::set_var("ACU_HOME", path);
                }
            }
            let mut app = App::new()?;
            diagnostics::reply("command", || app.route_checked(&args, &a))
        })
        .unwrap_or_else(|e| error(&*e));
    if v.get("ok").is_none() {
        v["ok"] = json!(true)
    }
    // Release COM objects before Windows begins thread-local teardown.
    access::close();
    vision::close();
    gpu::close();
    println!("{v}");
    if v["ok"] == false {
        std::process::exit(1)
    }
}
