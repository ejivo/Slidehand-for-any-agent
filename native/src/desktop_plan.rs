//! Desktop plans are data. Only the main package dispatches input.
use super::*;
use std::io::Read;
type Row = Vec<String>;
pub(crate) fn check_permission(session: &V) -> R<()> {
    use windows_sys::Win32::Security::{GetTokenInformation, TokenElevation, TOKEN_ELEVATION, TOKEN_QUERY};
    use windows_sys::Win32::System::Threading::{GetCurrentProcess, OpenProcessToken};
    let mode = session.get("permission").map_or(Some("standard"), V::as_str);
    match mode {
        Some("low") => return err("read_only"),
        Some("turbo" | "standard") => (),
        _ => return err("invalid_permission"),
    }
    let elevated = unsafe {
        let mut token = std::ptr::null_mut();
        if OpenProcessToken(GetCurrentProcess(), TOKEN_QUERY, &mut token) == 0 {return err("token_unavailable");}
        let mut value = TOKEN_ELEVATION::default();
        let mut size = 0;
        let ok = GetTokenInformation(token, TokenElevation, (&mut value as *mut TOKEN_ELEVATION).cast(), std::mem::size_of_val(&value) as u32, &mut size);
        windows_sys::Win32::Foundation::CloseHandle(token);
        if ok == 0 {return err("token_unavailable");}
        value.TokenIsElevated != 0
    };
    if mode == Some("turbo") && !elevated {return err("admin_required");}
    if mode == Some("standard") && elevated {return err("unelevated_required");}
    Ok(())
}
fn blocked(stage: &str) -> V {
    json!({"ok":false,"error":{"code":"input_blocked","stage":stage,
        "message":"Pointer input blocked. Stop and notify the user. Do not replay.",
        "retryable":false}})
}
struct Step {
    rows: Vec<Row>,
    seek: Option<(String, u64)>,
    window: u64,
}
fn fields(v: &V, names: &str) -> R<()> {
    if v.as_object()
        .ok_or("invalid_step")?
        .keys()
        .any(|k| !names.split_whitespace().any(|n| n == k))
    {
        return err("unknown_field");
    }
    Ok(())
}
fn text<'a>(v: &'a V, key: &str) -> R<&'a str> {
    v[key]
        .as_str()
        .filter(|s| !s.trim().is_empty() && s.len() <= 1024 && !s.chars().any(char::is_control))
        .ok_or_else(|| "invalid_text".into())
}
fn num(v: &V, k: &str, min: i64, max: i64) -> R<i64> {
    v[k].as_i64()
        .filter(|n| (min..=max).contains(n))
        .ok_or_else(|| "invalid_number".into())
}
fn row(cmd: &str, w: u64) -> Row {
    vec![cmd.into(), "--window".into(), w.to_string()]
}
fn arg(r: &mut Row, k: &str, val: impl ToString) {
    r.push(format!("--{k}={}", val.to_string()));
}
fn compile(v: &V) -> R<Vec<Step>> {
    fields(v, "window observation_id steps")?;
    let mut w = num(v, "window", 1, i64::MAX)? as u64;
    let mut stamp = if v.get("observation_id").is_some() {
        Some(text(v, "observation_id")?)
    } else {
        None
    };
    let steps = v["steps"]
        .as_array()
        .filter(|s| (1..=24).contains(&s.len()))
        .ok_or("invalid_steps")?;
    let mut plan = vec![];
    let mut count = 0;
    for s in steps {
        let op = text(s, "op")?;
        let mut seek = None;
        let mut rows = vec![];
        let mut r = row(op, w);
        let mut input = true;
        let mut modifier = None;
        let schema = match op {
            "activate" => {
                w = num(s, "window", 1, i64::MAX)? as u64;
                r = row("snapshot", w);
                r.extend(["--activate".into(), "--fast".into(), "--llm".into()]);
                text(s, "expect")?;
                input = false;
                stamp = None;
                "window"
            }
            "wait" | "button" => {
                r = row(
                    if op == "wait" {
                        "expect-text"
                    } else {
                        "click-label"
                    },
                    w,
                );
                arg(&mut r, "text", text(s, "text")?);
                if s.get("wait_ms").is_some() {
                    arg(&mut r, "wait-ms", num(s, "wait_ms", 0, 5000)?);
                }
                input = false;
                stamp = None;
                "text wait_ms"
            }
            "type" => {
                arg(&mut r, "text", text(s, "text")?);
                "text"
            }
            "key" => {
                let key = text(s, "key")?;
                if key.split('+').count() > 5 {
                    return err("invalid_key");
                }
                for part in key.split('+') {
                    action::vk(part)?;
                }
                arg(&mut r, "key", key);
                "key"
            }
            "drag" => {
                for k in ["from_x", "from_y", "to_x", "to_y"] {
                    arg(&mut r, &k.replace('_', "-"), num(s, k, 0, 65535)?);
                }
                arg(&mut r, "duration-ms", num(s, "ms", 50, 5000)?);
                "from_x from_y to_x to_y ms"
            }
            "move" | "click" | "hold" | "scroll" | "seek" => {
                if op == "seek" {
                    seek = Some((text(s, "text")?.to_owned(), num(s, "limit", 1, 10)? as u64));
                    r = row("scroll", w);
                }
                for k in ["x", "y"] {
                    arg(&mut r, k, num(s, k, 0, 65535)?);
                }
                match op {
                    "move" => "x y",
                    "hold" => {
                        arg(&mut r, "duration-ms", num(s, "ms", 50, 5000)?);
                        "x y ms"
                    }
                    "click" => {
                        if s.get("button").is_some() {
                            let b = text(s, "button")?;
                            if !matches!(b, "left" | "right" | "middle") {
                                return err("invalid_button");
                            }
                            arg(&mut r, "button", b);
                        }
                        if s.get("count").is_some() {
                            arg(&mut r, "count", num(s, "count", 1, 2)?);
                        }
                        if s.get("modifier").is_some() {
                            let key = text(s, "modifier")?;
                            if !matches!(key, "ctrl" | "shift") {
                                return err("invalid_modifier");
                            }
                            modifier = Some(key);
                        }
                        "x y button count modifier"
                    }
                    _ => {
                        let dy = num(s, "dy", -24, 24)?;
                        let dx = if s.get("dx").is_some() {
                            num(s, "dx", -24, 24)?
                        } else {
                            0
                        };
                        if dx == 0 && dy == 0 {
                            return err("invalid_scroll");
                        }
                        arg(&mut r, "dy", dy);
                        arg(&mut r, "dx", dx);
                        if op == "seek" {
                            "x y dy dx text limit"
                        } else {
                            "x y dy dx"
                        }
                    }
                }
            }
            _ => return err("unsupported_action"),
        };
        fields(s, &format!("op {schema} expect timeout_ms"))?;
        if input {
            r.push("--foreground-only".into());
            let id = stamp.ok_or("fresh_observation_required")?;
            arg(&mut r, "observation-id", id);
            if matches!(op, "seek" | "drag" | "scroll") || s.get("expect").is_some() {
                stamp = None;
            }
        }
        if let Some(key) = modifier {
            let mut down = row("key-down", w);
            arg(&mut down, "key", key);
            arg(&mut down, "observation-id", text(v, "observation_id")?);
            down.push("--foreground-only".into());
            rows.push(down);
        }
        if s.get("expect").is_some() {
            if modifier.is_some() || seek.is_some() || op == "wait" {
                return err("invalid_verification");
            }
            arg(&mut r, "verify-text", text(s, "expect")?);
            if s.get("timeout_ms").is_some() {
                arg(&mut r, "verify-ms", num(s, "timeout_ms", 0, 5000)?);
            }
        } else if s.get("timeout_ms").is_some() {
            return err("invalid_verification");
        }
        rows.push(r);
        if let Some(key) = modifier {
            let mut up = row("key-up", w);
            arg(&mut up, "key", key);
            rows.push(up);
        }
        count += rows.len();
        if count > 24 {
            return err("plan_too_large");
        }
        plan.push(Step {
            rows,
            seek,
            window: w,
        });
    }
    Ok(plan)
}

struct Host {
    force_ps: bool,
    exe: PathBuf,
    dir: PathBuf,
    session: String,
    start: Instant,
}
impl Host {
    fn connect(a: &Args) -> R<Self> {
        let main = diagnostics::trace("resolve_main", || Ok(PathBuf::from(a.req("main")?).canonicalize()?))?;
        let plugin = read(&main.join("plugin.json"))?;
        let inventory = read(&main.join("package-files.json"))?;
        let version = plugin["version"].as_str().unwrap_or("");
        let parts = version
            .split('.')
            .map(str::parse::<u32>)
            .collect::<Result<Vec<_>, _>>()?;
        if plugin["name"] != "slidehand"
            || inventory["version"] != version
            || parts.len() != 3
            || parts.as_slice() < &[0, 4, 5][..]
        {
            return err("incompatible_main");
        }
        let home = env::var_os("ACU_HOME")
            .map(PathBuf::from)
            .unwrap_or_else(|| main.join(".acu-state"));
        let dir = home.join("rust-session");
        let session = read(&dir.join("session.json")).map_err(|_| "no_active_session")?;
        check_permission(&session)?;
        if !session["mcp_owner"].is_null() {
            return err("session_in_use");
        }
        Ok(Self {
            force_ps: a.get("pointer") == Some("powershell"),
            exe: main.join("cu.exe"),
            dir,
            session: text(&session, "session_id")?.to_owned(),
            start: Instant::now(),
        })
    }
    fn guard(&self) -> R<()> {
        if self.start.elapsed() > Duration::from_secs(60) {
            return err("plan_timeout");
        }
        let session = read(&self.dir.join("session.json")).map_err(|_| "no_active_session")?;
        if session["session_id"] != self.session || !session["mcp_owner"].is_null() {
            return err("session_changed");
        }
        if self.dir.join("cancel").exists() {
            return err("user_cancelled");
        }
        if self.dir.join("stop").exists() {
            return err("no_active_session");
        }
        if [1, 2, 4, 16, 17, 18, 91, 92]
            .iter()
            .any(|&key| unsafe { GetAsyncKeyState(key) < 0 })
        {
            return err("input_busy");
        }
        Ok(())
    }
    fn call(&self, rows: &[Row]) -> R<V> {
        self.guard()?;
        let body = serde_json::to_string(rows)?;
        if body.len() > 14000 {
            return err("plan_too_large");
        }
        let output = Command::new(&self.exe)
            .arg("batch")
            .arg("--auto-pointer")
            .arg(format!("--steps={body}"))
            .creation_flags(CREATE_NO_WINDOW)
            .output()?;
        let result: V = serde_json::from_slice(&output.stdout).map_err(|_| "outcome_unknown")?;
        if result["ok"] == false {
            return Ok(result);
        }
        if !output.status.success()
            || result["ok"] != true
            || result["batch"]["completed"] != rows.len()
        {
            return err("outcome_unknown");
        }
        Ok(result)
    }
    fn direct(&self, row: &Row, prepare: bool) -> R<V> {
        self.guard()?;
        let mut cmd = Command::new(&self.exe);
        if prepare && row[0] == "move" {
            // A zero-delta scroll prepares only a guarded cursor move.
            cmd.args(["scroll", "--dx=0", "--dy=0"]);
        } else {
            cmd.arg(&row[0]);
        }
        let output = cmd
            .args(&row[1..])
            .arg("--no-refresh")
            .arg(if prepare {
                "--prepare-pointer"
            } else {
                "--auto-pointer"
            })
            .creation_flags(CREATE_NO_WINDOW)
            .output()?;
        let reply: V = serde_json::from_slice(&output.stdout).map_err(|_| "outcome_unknown")?;
        if reply["ok"] == false || (output.status.success() && reply["ok"] == true) {
            Ok(reply)
        } else {
            err("outcome_unknown")
        }
    }
    fn approach(&self, p: &V) -> R<()> {
        let _lock = lock(
            &self
                .dir
                .parent()
                .ok_or("no_active_session")?
                .join("rust.lock"),
        )?;
        self.guard()?;
        let id = p["window"].as_u64().ok_or("invalid_window")? as usize;
        let point = (
            num(p, "x", i32::MIN as i64, i32::MAX as i64)? as i32,
            num(p, "y", i32::MIN as i64, i32::MAX as i64)? as i32,
        );
        let obs = read(&self.dir.join(format!("observation-{id}.json")))?;
        if obs["observation_id"] != p["observation_id"] || p["session_id"] != self.session {
            return err("stale_observation");
        }
        let mut app = App::new()?;
        app.dir = self.dir.clone();
        if app.last_action()? != p["previous_action"] {
            return err("stale_observation");
        }
        let check = || -> R<()> {
            app.require()?;
            if desktop::fg() != id {
                return err("activation_failed");
            }
            let win = desktop::info(id)?;
            if win["pid"] != p["pid"] || win["rect"] != p["rect"] {
                return err("stale_observation");
            }
            action::hit(id, point)
        };
        action::approach(point, check)
    }
    fn pointer(&self, row: &Row) -> R<V> {
        use std::{io::Write, process::Stdio};
        if !self.force_ps && self.exe.with_file_name("lab").join("slidehand_lab.dll").is_file() {
            return self.call(std::slice::from_ref(row));
        }
        let prepare = || diagnostics::trace("powershell_start", || Ok(
            Command::new("pwsh.exe")
                .args([
                    "-NoLogo",
                    "-NoProfile",
                    "-NonInteractive",
                    "-Command",
                    include_str!("pointer.ps1"),
                ])
                .creation_flags(CREATE_NO_WINDOW)
                .stdin(Stdio::piped())
                .stdout(Stdio::piped())
                .stderr(Stdio::null())
                .spawn()?
        )).map_err(|_| "powershell_unavailable");
        // No input is submitted until validation succeeds. Early returns close stdin.
        let warm = self.force_ps.then(prepare).transpose()?;
        let interrupted = |stage: &str| {
            let mut result = error(&std::io::Error::other("cursor_moved"));
            result["error"]["stage"] = json!(stage);
            Ok(result)
        };
        let moving = row[0] == "move";
        let mut result = diagnostics::reply("prepare", || self.direct(row, true))?;
        if result["ok"] != true {
            result["error"]["stage"] = json!("prepare");
            return Ok(result);
        }
        let start = action::cursor()?;
        let reached = match diagnostics::trace("approach", || self.approach(&result["pointer"])) {
            Ok(()) => true,
            Err(e) if e.to_string() == "input_blocked" && action::cursor()? == start => false,
            Err(e) if e.to_string() == "input_blocked" => return Ok(blocked("approach")),
            Err(e) if e.to_string() == "cursor_moved" => return interrupted("approach"),
            Err(e) => return Err(e),
        };
        if !self.force_ps && reached {
            result = diagnostics::reply("dispatch", || self.direct(row, false))?;
        }
        if result["ok"] != true {
            result["error"]["stage"] = json!("dispatch");
            return Ok(result);
        }
        if result["pointer"].is_null() {
            if self.force_ps || result["action"] != row[0] {
                return err("outcome_unknown");
            }
            return Ok(json!({"ok":true,"batch":{"completed":1,"final":result}}));
        }
        let p = &result["pointer"];
        let action = if moving { "scroll" } else { "click" };
        if p["session_id"] != self.session
            || p["action"] != action
            || p["window"].as_u64() != row[2].parse().ok()
            || !row.contains(&format!("--observation-id={}", text(p, "observation_id")?))
        {
            return err("invalid_pointer_plan");
        }
        self.guard()?;
        let library = self.exe.with_file_name("bin").join("desktop-input.dll");
        if !library.is_file() {
            return err("missing_pointer_library");
        }
        let origin = if reached {
            json!([p["x"], p["y"]])
        } else {
            json!(start)
        };
        let payload = json!({"plan":p,"library":library,"origin":origin});
        let mut child = match warm {
            Some(child) => child,
            None => prepare()?,
        };
        let sent = writeln!(
            child.stdin.take().ok_or("desktop_input_failed")?,
            "{payload}"
        );
        let output = diagnostics::trace("powershell_wait", || Ok(child.wait_with_output()?))?;
        let response = String::from_utf8_lossy(&output.stdout);
        if sent.is_err() {
            return err("outcome_unknown");
        }
        if !output.status.success() || response.trim() != "ok" {
            return err(match response.trim() {
                "stale_observation" | "user_cancelled" | "no_active_session"
                | "activation_failed" | "point_obstructed" | "desktop_locked" | "busy"
                | "session_changed" => response.trim(),
                "input_blocked" => {
                    return Ok(blocked(if reached {
                        "powershell"
                    } else {
                        "powershell_fallback"
                    }))
                }
                "cursor_moved" => return interrupted("powershell"),
                "origin_changed" => return interrupted("handoff"),
                _ => "outcome_unknown",
            });
        }
        if moving {
            let mut pos = POINT::default();
            if unsafe { GetCursorPos(&mut pos) } == 0 || p["x"] != pos.x || p["y"] != pos.y {
                return interrupted("post_move");
            }
        }
        Ok(
            json!({"ok":true,"batch":{"completed":1,"final":{"action":row[0],"window":p["window"],"method":"powershell"}}}),
        )
    }
    fn preview(&self, window: u64, width: u32) -> R<V> {
        self.guard()?;
        let output = Command::new(&self.exe)
            .args([
                "snapshot",
                "--window",
                &window.to_string(),
                "--no-text",
                "--no-vision",
            ])
            .creation_flags(CREATE_NO_WINDOW)
            .output()?;
        let reply: V = serde_json::from_slice(&output.stdout)?;
        if reply["ok"] != true {
            return Ok(reply);
        }
        let state = &reply["state"];
        let stamp = text(state, "observation_id")?;
        let path = PathBuf::from(text(&state["screenshot"], "path")?);
        let img = image::open(&path)?;
        let thumb = img.thumbnail(width.min(img.width()), img.height());
        let dest = path.with_file_name(format!("preview-{window}.png"));
        self.guard()?;
        let _lock = lock(
            &self
                .dir
                .parent()
                .ok_or("no_active_session")?
                .join("rust.lock"),
        )?;
        let obs = read(&self.dir.join(format!("observation-{window}.json")))?;
        if obs["observation_id"] != stamp || obs["window"]["id"] != window {
            return err("stale_observation");
        }
        thumb.save(&dest)?;
        Ok(
            json!({"ok":true,"path":dest,"observation_id":stamp,"window":window,
            "width":thumb.width(),"height":thumb.height(),"source_width":img.width(),"source_height":img.height()}),
        )
    }
    fn seek(&self, step: &Step, label: &str, limit: u64) -> R<V> {
        let mut probe = row("expect-text", step.window);
        arg(&mut probe, "text", label);
        let mut scroll = step.rows[0].clone();
        let path = self.dir.join(format!("observation-{}.json", step.window));
        let first = read(&path).map_err(|_| "no_observation")?;
        if !scroll.contains(&format!(
            "--observation-id={}",
            text(&first, "observation_id")?
        )) {
            return err("stale_observation");
        }
        for n in 0..=limit {
            let mut check = probe.clone();
            arg(&mut check, "wait-ms", if n == 0 { 0 } else { 400 });
            let mut result = self.call(&[check])?;
            result["scrolls"] = json!(n);
            let current = read(&path).map_err(|_| "no_observation")?;
            if ["rect", "pid", "class_name"]
                .iter()
                .any(|k| current["window"][k] != first["window"][k])
            {
                return err("window_changed");
            }
            if result["ok"] == true || result["error"]["code"] != "text_not_found" || n == limit {
                return Ok(result);
            }
            scroll.retain(|s| !s.starts_with("--observation-id="));
            arg(
                &mut scroll,
                "observation-id",
                text(&current, "observation_id")?,
            );
            let res = self.call(std::slice::from_ref(&scroll))?;
            if res["ok"] != true {
                return Ok(res);
            }
        }
        err("text_not_found")
    }
}
pub fn run(a: &Args) -> R<V> {
    if !matches!(a.op.as_str(), "plan" | "run") {
        return err("invalid_operation");
    }
    let mut buf = Vec::new();
    std::io::stdin().take(16385).read_to_end(&mut buf)?;
    if buf.len() > 16384 {
        return err("plan_too_large");
    }
    let v: V = serde_json::from_slice(&buf)?;
    let plan = compile(&v)?;
    let preview = match a.get("preview") {
        None => None,
        Some(s) => Some(
            s.parse::<u32>()
                .ok()
                .filter(|n| a.op == "run" && (320..=1920).contains(n))
                .ok_or("invalid_preview")?,
        ),
    };
    if !matches!(a.get("pointer"), None | Some("auto" | "powershell"))
        || (a.op == "plan" && a.get("pointer").is_some())
    {
        return err("invalid_pointer_mode");
    }
    let simple = |step: &Step| {
        step.rows.len() == 1
            && matches!(step.rows[0][0].as_str(), "move" | "click")
            && !step.rows[0]
                .iter()
                .any(|arg| arg.starts_with("--verify-text="))
    };
    if a.get("pointer") == Some("powershell") && !plan.iter().all(simple) {
        return err("unsupported_pointer_plan");
    }
    let rows = plan.iter().flat_map(|s| s.rows.iter()).collect::<Vec<_>>();
    if serde_json::to_vec(&rows)?.len() > 14000 {
        return err("plan_too_large");
    }
    if a.op == "plan" {
        if plan.iter().any(|s| s.seek.is_some()) {
            return err("seek_requires_cli");
        }
        return Ok(json!({"tool":"acu_batch","arguments":{"steps":rows,"summary":true}}));
    }
    let host = diagnostics::trace("connect", || Host::connect(a))?;
    if rows
        .iter()
        .flat_map(|row| row.iter())
        .any(|arg| arg.starts_with("--observation-id="))
    {
        let id = plan[0].window;
        let obs =
            read(&host.dir.join(format!("observation-{id}.json"))).map_err(|_| "no_observation")?;
        if obs["observation_id"] != v["observation_id"] || obs["window"]["id"] != id {
            return err("stale_observation");
        }
        for step in v["steps"].as_array().ok_or("invalid_steps")? {
            for (coord, size) in [
                ("x", "width"),
                ("y", "height"),
                ("from_x", "width"),
                ("from_y", "height"),
                ("to_x", "width"),
                ("to_y", "height"),
            ] {
                if let Some(value) = step.get(coord).and_then(V::as_u64) {
                    if value >= obs["screenshot"][size].as_u64().ok_or("no_screenshot")? {
                        return err("invalid_coordinates");
                    }
                }
            }
        }
    }
    // Reject older builds that silently ignore verification flags.
    let mut test = row("snapshot", plan[0].window);
    arg(&mut test, "verify-ms", 0);
    test.push("--no-screenshot".into());
    let probe = diagnostics::trace("probe", || host.call(&[test]))?;
    if probe["ok"] == true {
        return err("incompatible_main");
    }
    if probe["error"]["code"] != "invalid_condition" {
        return Ok(probe);
    }
    let mut completed = 0;
    let mut scrolls = 0;
    let mut last = V::Null;
    while completed < plan.len() {
        let step_start = Instant::now();
        let step = &plan[completed];
        let mut end = completed + 1;
        let outcome = if let Some((label, limit)) = &step.seek {
            host.seek(step, label, *limit)
        } else if simple(step) {
            diagnostics::reply("pointer", || host.pointer(&step.rows[0]))
        } else {
            while end < plan.len() && plan[end].seek.is_none() && !simple(&plan[end]) {
                end += 1
            }
            let block = plan[completed..end]
                .iter()
                .flat_map(|s| s.rows.iter().cloned())
                .collect::<Vec<_>>();
            host.call(&block)
        };
        let mut result = outcome.unwrap_or_else(|e| error(&*e));
        scrolls += result["scrolls"].as_u64().unwrap_or(0);
        if result["ok"] != true {
            result["elapsed_ms"] = json!(host.start.elapsed().as_millis());
            result["block_ms"] = json!(step_start.elapsed().as_millis());
            let mut offset = result["batch"]["step"].as_u64().unwrap_or(1) as usize;
            while completed + 1 < end && offset > plan[completed].rows.len() {
                offset -= plan[completed].rows.len();
                completed += 1;
            }
            result["plan"] = json!({"completed":completed,"step":completed+1,"scrolls":scrolls});
            result["error"]["retryable"] = json!(false);
            return Ok(result);
        }
        last = result["batch"]["final"].take();
        completed = end;
    }
    let mut result = json!({"completed":completed,"scrolls":scrolls,"final":last});
    if let Some(width) = preview {
        let start = Instant::now();
        // Input has already completed. Never turn a failed preview into an input retry.
        result["preview"] = host
            .preview(plan[completed - 1].window, width)
            .unwrap_or_else(|e| error(&*e));
        result["preview_ms"] = json!(start.elapsed().as_millis());
    }
    result["elapsed_ms"] = json!(host.start.elapsed().as_millis());
    Ok(result)
}

#[cfg(test)]
mod tests {
    use super::*;
    fn make(steps: V) -> R<Vec<Step>> {
        compile(&json!({"window":23,"observation_id":"7","steps":steps}))
    }
    #[test]
    fn blocked_pointer_stops_without_replay() {
        let result = blocked("powershell_fallback");
        assert_eq!(result["ok"], false);
        assert_eq!(result["error"]["stage"], "powershell_fallback");
        assert_eq!(result["error"]["retryable"], false);
        assert_eq!(result["error"]["code"], "input_blocked");
    }
    #[test]
    fn reject_stale_or_unbounded_input() {
        for steps in [
            json!([{"op":"seek","x":1,"y":1,"dy":2,"text":"a","limit":11}]),
            json!([{"op":"wait","text":"a"},{"op":"click","x":2,"y":3}]),
            json!([{"op":"scroll","x":1,"y":1,"dy":1},{"op":"type","text":"test"}]),
            json!([{"op":"hold","x":2,"y":3,"ms":5001}]),
            json!([{"op":"activate","window":7}]),
            json!([{"op":"type","text":"hello","file":"x"}]),
        ] {
            assert!(make(steps).is_err());
        }
    }
    #[test]
    fn scoped_modifiers_and_literal_text() {
        let plan = make(
            json!([{"op":"click","modifier":"ctrl","x":0,"y":10},{"op":"type","text":"--file=A"}]),
        )
        .unwrap();
        assert_eq!(
            plan[0]
                .rows
                .iter()
                .map(|r| r[0].as_str())
                .collect::<Vec<_>>(),
            ["key-down", "click", "key-up"]
        );
        assert!(plan[1].rows[0].contains(&"--text=--file=A".into()));
        assert!(plan[1].rows[0].contains(&"--foreground-only".into()));
    }
    #[test]
    fn multi_window_and_verification() {
        let plan=make(json!([{"op":"activate","window":77,"expect":"ready"},{"op":"button","text":"OK","expect":"done"}])).unwrap();
        assert_eq!(plan[1].window, 77);
        assert!(plan[0].rows[0].contains(&"--activate".into()));
        assert!(plan[1].rows[0].contains(&"--verify-text=done".into()));
    }
}
