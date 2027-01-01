use super::*;
use windows_sys::Win32::System::Performance::{QueryPerformanceCounter, QueryPerformanceFrequency};

pub const MIN_MS: u64 = 1000;
const MAX_MS: u64 = 5000;

pub fn parse_gap(raw: &str) -> R<u64> {
    raw.parse::<u64>()
        .ok()
        .filter(|n| (MIN_MS..=MAX_MS).contains(n))
        .ok_or_else(|| "invalid_argument".into())
}

// Same monotonic clock as Stopwatch.GetTimestamp in the PowerShell input helper.
fn ticks() -> u64 {
    let mut t = 0;
    unsafe { QueryPerformanceCounter(&mut t) };
    t as u64
}

fn remaining_ms(last: u64, current: u64, frequency: u64, gap: u64) -> u64 {
    if last == 0 {
        return 0;
    }
    let elapsed = current.saturating_sub(last).saturating_mul(1000) / frequency;
    gap.saturating_sub(elapsed)
}

impl Args {
    pub fn submit_key(&self) -> bool {
        self.cmd == "key"
            && self.get("key").is_some_and(|k| {
                k.eq_ignore_ascii_case("enter") || k.eq_ignore_ascii_case("return")
            })
    }
    pub fn editor_step(&self) -> bool {
        self.plain_typing()
            || self.submit_key()
            || (self.cmd == "key"
                && matches!(
                    self.get("key").unwrap_or("").to_ascii_lowercase().as_str(),
                    "left" | "right" | "home" | "end" | "backspace" | "delete" | "ctrl+a"
                ))
    }
    pub fn plain_typing(&self) -> bool {
        self.cmd == "type"
            && self
                .get("text")
                .is_some_and(|text| !text.is_empty() && !text.chars().any(char::is_control))
    }
}

impl App {
    pub fn action_gap(&self, a: &Args) -> R<Option<u64>> {
        match a.cmd.as_str() {
            "click-label" if a.has("dry-run") => return Ok(None),
            "click-label" | "launch" | "click" | "hold" | "move" | "scroll" | "drag" | "key"
            | "key-down" | "type" | "select" | "perform" | "set-value" | "invoke-button" => (),
            _ => return Ok(None),
        }
        let floor = self.cfg["action_gap_ms"]
            .as_u64()
            .filter(|n| (MIN_MS..=MAX_MS).contains(n))
            .ok_or("invalid_config")?;
        let requested = a.get("action-gap-ms").map(parse_gap).transpose()?;
        Ok(Some(floor.max(requested.unwrap_or(MIN_MS))))
    }

    // All reads and writes happen under rust.lock, shared across CLI, MCP and the host.
    pub fn last_action(&self) -> R<u64> {
        match fs::read_to_string(self.dir.join("last-action")) {
            Ok(s) => Ok(s.parse()?),
            Err(e) if e.kind() == std::io::ErrorKind::NotFound => Ok(0),
            Err(e) => Err(e.into()),
        }
    }

    pub fn mark_action(&self) -> R<()> {
        write(&self.dir.join("last-action"), &json!(ticks()))
    }

    pub fn mark_pointer(&self, a: &Args, id: usize, point: Option<(i32, i32)>) -> R<()> {
        if let Some((x, y)) =
            point.filter(|_| matches!(a.cmd.as_str(), "click" | "scroll" | "hold"))
        {
            self.pulse(x, y);
        }
        if a.cmd == "click"
            && a.get("button").unwrap_or("left") == "left"
            && a.get("count").unwrap_or("1") == "1"
            && point.is_some()
        {
            if let Ok(editor) = access::editor_at(id, point) {
                return self.mark_editor(editor);
            }
        }
        self.mark_action()
    }

    pub fn mark_editor(&self, editor: V) -> R<()> {
        let stamp = ticks();
        write(&self.dir.join("last-action"), &json!(stamp))?;
        // A later action, including a PowerShell click, invalidates this stamp.
        let _ = write(&self.dir.join("last-editor"), &json!([stamp, editor]));
        Ok(())
    }

    fn same_editor(&self, a: &Args, last: u64) -> Option<V> {
        let id = a.hwnd().ok()?;
        if desktop::fg() != id {
            return None;
        }
        let prev = read(&self.dir.join("last-editor")).unwrap_or(V::Null);
        let focused = if prev[0] == last && prev[1]["window"] == id {
            let current = access::focused_editor(id).ok()?;
            if current != prev[1] {
                return None;
            }
            current
        } else {
            let (tick, window, x, y): (u64, usize, i32, i32) =
                serde_json::from_value(read(&self.dir.join("last-click")).ok()?).ok()?;
            if tick != last || id != window {
                return None;
            }
            access::editor_at(id, Some((x, y))).ok()?
        };
        if a.get("element").is_some() {
            let idx = a.number("element").ok()?;
            let obs = read(&self.path(id)).ok()?;
            let node = obs["uia"]["elements"]
                .as_array()?
                .iter()
                .find(|n| n["index"] == idx)?;
            if node["runtime_id"] != focused["runtime_id"] {
                return None;
            }
        }
        Some(focused)
    }

    pub fn before_step(&mut self, a: &Args, ready_link: bool) -> R<()> {
        self.continuing_editor = None;
        let Some(gap) = self.action_gap(a)? else {
            return Ok(());
        };
        self.require()?;
        if ready_link && a.cmd == "invoke-button" && a.get("action-gap-ms").is_none() {
            return Ok(());
        }
        let mut frequency = 0;
        unsafe { QueryPerformanceFrequency(&mut frequency) };
        let last = self.last_action()?;
        let delay = remaining_ms(last, ticks(), frequency as u64, gap);
        if delay > 0 && a.editor_step() && a.get("action-gap-ms").is_none() {
            self.continuing_editor = self.same_editor(a, last);
            if self.continuing_editor.is_some() {
                return Ok(());
            }
        }
        if let Some(end) = &mut self.end {
            *end += Duration::from_millis(delay);
        }
        let until = Instant::now() + Duration::from_millis(delay);
        while let Some(left) = until.checked_duration_since(Instant::now()) {
            sleep(left.min(Duration::from_millis(40)));
            self.require()?;
        }
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn gap_only_covers_remaining_time() {
        assert_eq!(remaining_ms(0, 10, 1000, 1000), 0);
        assert_eq!(remaining_ms(100, 100, 1000, 5000), 5000);
        assert_eq!(remaining_ms(100, 1355, 2000, 1000), 373);
        assert_eq!(remaining_ms(100, 1100, 1000, 1000), 0);
        assert_eq!(remaining_ms(100, 9000, 1000, 1000), 0);
    }

    #[test]
    fn gap_limits_and_exemptions() {
        let mut app = App::new().unwrap();
        app.cfg["action_gap_ms"] = json!(2000);
        let mut a = Args {
            cmd: "click".into(),
            ..Default::default()
        };
        for (raw, expected) in [("1000", 2000), ("3210", 3210), ("5000", 5000)] {
            a.v.insert("action-gap-ms".into(), raw.into());
            assert_eq!(app.action_gap(&a).unwrap(), Some(expected));
        }
        for raw in ["0", "999", "5001", "-1", "abc"] {
            a.v.insert("action-gap-ms".into(), raw.into());
            assert!(app.action_gap(&a).is_err());
        }
        a.v.insert("dry-run".into(), "true".into());
        for cmd in ["snapshot", "state", "expect-text", "key-up", "click-label"] {
            a.cmd = cmd.into();
            assert_eq!(app.action_gap(&a).unwrap(), None);
        }
        a.cmd = "key".into();
        assert!(app.action_gap(&a).is_err());
    }
}
