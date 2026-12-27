use super::*;
use std::{
    io::{self, BufRead, Read, Write},
    sync::mpsc,
};

const LIMIT: usize = 1_048_576;
const IDLE: Duration = Duration::from_secs(600);
fn tools() -> V {
    json!({"tools":[
        {"name":"acu_session","description":"Start desktop control for an authorized task. Stop when done. Status does not start control.",
         "inputSchema":{"type":"object","properties":{"action":{"enum":["start","status","stop"],"type":"string"}},"required":["action"],"additionalProperties":false}},
        {"name":"acu_windows","description":"List windows in the current control session.",
         "inputSchema":{"type":"object","properties":{},"additionalProperties":false}},
        {"name":"acu_snapshot","description":"Use OCR rows first. Use find for labels, controls for UI Automation, delta for changes. Request include_image only for visual or unresolved targets. Coordinates are screenshot pixels.",
         "inputSchema":{"type":"object","properties":{"window":{"type":"integer","minimum":1},"activate":{"type":"boolean"},"controls":{"type":"boolean"},"find":{"type":"string","minLength":1},"delta":{"type":"boolean"},"base_id":{"type":"string"},"local_ocr":{"type":"boolean"},"include_image":{"type":"boolean"}},"additionalProperties":false}},
        {"name":"acu_batch","description":"Run 1 to 24 desktop CLI argument arrays in order. Each value is a string. Use snapshot, expect-text, click-label, click, move, scroll, hold, drag, type, key, key-down, key-up, select, perform, set-value. Stops on failure. Returns last result.",
         "inputSchema":{"type":"object","properties":{"steps":{"type":"array","minItems":1,"maxItems":24,"items":{"type":"array","minItems":1,"items":{"type":"string"}}}},"required":["steps"],"additionalProperties":false}}
    ]})
}
fn argv(name: &str, p: &V) -> R<Vec<String>> {
    let fields = p.as_object().ok_or("invalid_arguments")?;
    let mut out = vec![];
    match name {
        "acu_session" if fields.len() == 1 => {
            let action = p["action"].as_str().ok_or("invalid_action")?;
            if !matches!(action, "start" | "status" | "stop") {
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

struct Connection {
    owner: String,
    initialized: bool,
    active: bool,
    last: Instant,
}
impl Connection {
    fn new() -> Self {
        Self {
            owner: format!("{}-{}", std::process::id(), now()),
            initialized: false,
            active: false,
            last: Instant::now(),
        }
    }
    fn call(&mut self, name: &str, params: &V) -> R<V> {
        let mut args = argv(name, params)?;
        if !self.active && name != "acu_session" {
            return err("no_active_session");
        }
        if !self.active && name == "acu_session" && params["action"] == "stop" {
            return Ok(json!({"session":{"active":false}}));
        }
        args.push(format!("--mcp-owner={}", self.owner));
        let a = Args::parse(&args)?;
        let mut app = App::new()?;
        if name == "acu_windows" {
            app.check_owner(&self.owner, &a)?;
            app.require()?;
        }
        let mut value = app.route(&args, &a)?;
        if value["ok"] != false {
            if name == "acu_session" {
                match a.op.as_str() {
                    "start" => {
                        self.active = true;
                        if let Some(m) = value["session"].as_object_mut() {
                            m.remove("mcp_owner");
                        }
                    }
                    "stop" => {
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
                json!({"protocolVersion":protocol,"capabilities":{"tools":{}},"serverInfo":{"name":"slidehand","version":env!("CARGO_PKG_VERSION")}})
            }
            "ping" => json!({}),
            _ if !self.initialized => return fail(-32002, "Initialize first"),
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
    });
    let mut conn = Connection::new();
    let mut output = io::stdout().lock();
    loop {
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
            Err(mpsc::RecvTimeoutError::Timeout) => {
                conn.cleanup();
                continue;
            }
            Err(_) => break,
        };
        let reply = match serde_json::from_slice(&line) {
            Ok(req) => conn.dispatch(req),
            Err(_) => Some(
                json!({"jsonrpc":"2.0","id":null,"error":{"code":-32700,"message":"Parse error"}}),
            ),
        };
        if let Some(reply) = reply {
            writeln!(output, "{reply}")?;
            output.flush()?;
        }
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn no_tools_before_handshake() {
        let mut c = Connection::new();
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
