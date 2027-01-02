use super::*;
use windows_sys::Win32::System::Performance::{QueryPerformanceCounter, QueryPerformanceFrequency};

pub const MIN_MS: u64 = 1000;
const MAX_MS: u64 = 5000;
const LABEL_SETTLE_MS: u64 = 100;
const LABEL_RECEIPT: &str = "confirmed-label";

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

fn verified_label(receipt: &V, obs: &V, live: &V, label: &str, last: u64) -> bool {
    last != 0
        && !label.is_empty()
        && receipt["text"] == label
        && receipt["stamp"] == last
        && receipt["center"]
            .as_array()
            .is_some_and(|items| items.len() == 2 && items.iter().all(V::is_i64))
        && receipt["observation_id"]
            .as_str()
            .is_some_and(|s| !s.is_empty())
        && receipt["observation_id"] == obs["observation_id"]
        && receipt["window"] == obs["window"]
        && live["foreground"] == true
        && live["minimized"] == false
        && live["class_name"]
            .as_str()
            .is_some_and(|c| !c.starts_with("Chrome_WidgetWin_"))
        && ["id", "pid", "title", "class_name", "rect"]
            .iter()
            .all(|&k| !live[k].is_null() && obs["window"][k] == live[k])
}

impl Args {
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
            | "key-down" | "type" | "select" | "perform" | "set-value" => (),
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

    pub fn mark_typing(&self, editor: V) -> R<()> {
        let stamp = ticks();
        write(&self.dir.join("last-action"), &json!(stamp))?;
        // A later action, including a PowerShell click, invalidates this stamp.
        let _ = write(&self.dir.join("last-editor"), &json!([stamp, editor]));
        Ok(())
    }

    fn same_editor(&self, a: &Args, last: u64) -> Option<V> {
        let prev = read(&self.dir.join("last-editor")).ok()?;
        let id = a.hwnd().ok()?;
        if prev[0] != last || prev[1]["window"] != id || desktop::fg() != id {
            return None;
        }
        if a.get("element").is_some() {
            let idx = a.number("element").ok()?;
            let obs = read(&self.path(id)).ok()?;
            let node = obs["uia"]["elements"]
                .as_array()?
                .iter()
                .find(|n| n["index"] == idx)?;
            if node["runtime_id"] != prev[1]["runtime_id"] {
                return None;
            }
        }
        let focused = access::focused_editor(id).ok()?;
        (focused == prev[1]).then_some(focused)
    }

    pub fn remember_label(&self, a: &Args, scene: &V, button: &V) {
        if a.has("probe")
            || self.cfg["uia_enabled"] != true
            || self.cfg["action_gap_ms"] != MIN_MS
            || scene["vision"]["partial"] == true
            || !button["center"].is_array()
            || button["text"].as_str() != a.get("text")
        {
            return;
        }
        let Ok(stamp) = self.last_action() else {
            return;
        };
        if stamp == 0 {
            return;
        }
        let receipt = json!({
            "window":scene["window"], "stamp":stamp, "center":button["center"],
            "observation_id":scene["observation_id"], "text":button["text"]
        });
        let _ = write(&self.dir.join(LABEL_RECEIPT), &receipt);
    }

    // Missing or stale evidence keeps the normal gap. A change after opting in must abort.
    fn confirm_label(&self, a: &Args, last: u64) -> Option<V> {
        if self.cfg["uia_enabled"] != true {
            return None;
        }
        let id = a.hwnd().ok()?;
        let label = a.get("text")?;
        let proof = read(&self.dir.join(LABEL_RECEIPT)).ok()?;
        let obs = read(&self.path(id)).ok()?;
        let live = desktop::info(id).ok()?;
        (verified_label(&proof, &obs, &live, label, last)
            && access::button_name(id, &proof, &obs["screenshot"]).as_deref() == Some(label))
        .then_some(proof)
    }

    pub fn check_label(&self, id: usize, scene: &V, button: &V) -> R<()> {
        let Some(proof) = &self.confirmed_label else {
            return Ok(());
        };
        if scene["window"] != proof["window"]
            || scene["vision"]["partial"] == true
            || button["center"] != proof["center"]
            || button["text"] != proof["text"]
            || access::button_name(id, button, &scene["screenshot"]).as_deref()
                != proof["text"].as_str()
        {
            return err("unstable_label");
        }
        Ok(())
    }

    pub fn before_step(&mut self, a: &Args) -> R<()> {
        self.continuing_editor = None;
        self.confirmed_label = None;
        let Some(gap) = self.action_gap(a)? else {
            return Ok(());
        };
        self.require()?;
        let mut frequency = 0;
        unsafe { QueryPerformanceFrequency(&mut frequency) };
        let last = self.last_action()?;
        let mut delay = remaining_ms(last, ticks(), frequency as u64, gap);
        if delay > 0 && gap == MIN_MS && a.cmd == "click-label" && a.get("action-gap-ms").is_none()
        {
            self.confirmed_label = self.confirm_label(a, last);
            if self.confirmed_label.is_some() {
                delay = remaining_ms(last, ticks(), frequency as u64, LABEL_SETTLE_MS);
            }
        }
        if delay > 0 && gap == MIN_MS && a.plain_typing() && a.get("action-gap-ms").is_none() {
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

#[test]
fn ready_label_is_bound_to_one_observation_and_window() {
    let window = json!({"id":9,"pid":29,"class_name":"WPF","foreground":true,"minimized":false,
        "rect":[4,5,800,600],"title":"fixture"});
    let obs = json!({"window":window,"observation_id":"r1"});
    let proof =
        json!({"window":window,"observation_id":"r1","text":"Next","stamp":55,"center":[50,60]});
    assert!(verified_label(&proof, &obs, &window, "Next", 55));
    assert!(!verified_label(&proof, &obs, &window, "Next", 56));
    assert!(!verified_label(&proof, &obs, &window, "Previous", 55));
    let mut stale = obs.clone();
    stale["observation_id"] = json!("r2");
    assert!(!verified_label(&proof, &stale, &window, "Next", 55));
    for (field, value) in [
        ("pid", json!(13)),
        ("foreground", json!(false)),
        ("title", json!("new")),
        ("minimized", json!(true)),
        ("class_name", json!("Chrome_WidgetWin_1")),
    ] {
        let mut changed = window.clone();
        changed[field] = value;
        assert!(!verified_label(&proof, &obs, &changed, "Next", 55));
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
