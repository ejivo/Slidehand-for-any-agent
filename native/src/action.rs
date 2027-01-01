use super::*;
fn send(event: INPUT) -> R<()> {
    send_sequence(&[event])
}
fn extended(v: u16) -> bool {
    matches!(v, 33..=40 | 45 | 46 | 91 | 92 | 163 | 165)
}
fn key_event(v: u16, up: bool, unicode: bool) -> INPUT {
    let flags = if up { KEYEVENTF_KEYUP } else { 0 }
        | if unicode {
            KEYEVENTF_UNICODE
        } else if extended(v) {
            KEYEVENTF_EXTENDEDKEY
        } else {
            0
        };
    let ki = KEYBDINPUT {
        wVk: if unicode { 0 } else { v },
        wScan: if unicode {
            v
        } else {
            unsafe { MapVirtualKeyW(v as u32, MAPVK_VK_TO_VSC) as u16 }
        },
        dwFlags: flags,
        ..Default::default()
    };
    INPUT {
        r#type: INPUT_KEYBOARD,
        Anonymous: INPUT_0 { ki },
    }
}
fn key(v: u16, up: bool, unicode: bool) -> R<()> {
    send(key_event(v, up, unicode))
}
fn send_sequence(events: &[INPUT]) -> R<()> {
    if events.is_empty() {
        return Ok(());
    }
    let size = std::mem::size_of::<INPUT>() as i32;
    let count = unsafe { SendInput(events.len() as u32, events.as_ptr(), size) } as usize;
    if count != events.len() {
        // Release only keys whose down event was accepted before a partial write.
        let mut pending: Vec<KEYBDINPUT> = Vec::new();
        for input in &events[..count] {
            if input.r#type != INPUT_KEYBOARD {
                continue;
            }
            let key = unsafe { input.Anonymous.ki };
            if key.dwFlags & KEYEVENTF_KEYUP == 0 {
                pending.push(key);
            } else if let Some(idx) = pending
                .iter()
                .rposition(|p| p.wVk == key.wVk && p.wScan == key.wScan)
            {
                pending.remove(idx);
            }
        }
        for mut key in pending.into_iter().rev() {
            key.dwFlags |= KEYEVENTF_KEYUP;
            let release = INPUT {
                r#type: INPUT_KEYBOARD,
                Anonymous: INPUT_0 { ki: key },
            };
            unsafe {
                SendInput(1, &release, size);
            }
        }
        return err("input_blocked");
    }
    Ok(())
}
pub(super) fn vk(k: &str) -> R<u16> {
    let k = k.trim().to_ascii_lowercase();
    if k.len() == 1 && k.as_bytes()[0].is_ascii_alphanumeric() {
        return Ok(k.as_bytes()[0].to_ascii_uppercase() as u16);
    }
    if let Some(n) = k
        .strip_prefix('f')
        .and_then(|s| s.parse::<u16>().ok())
        .filter(|n| (1..=24).contains(n))
    {
        return Ok(111 + n);
    }
    Ok(match k.as_str() {
        "ctrl" | "control" => 17,
        "shift" => 16,
        "alt" => 18,
        "win" | "windows" | "meta" => 91,
        "enter" | "return" => 13,
        "tab" => 9,
        "esc" | "escape" => 27,
        "space" => 32,
        "delete" | "del" => 46,
        "backspace" => 8,
        "insert" => 45,
        "home" => 36,
        "end" => 35,
        "pageup" | "pgup" => 33,
        "pagedown" | "pgdn" => 34,
        "left" => 37,
        "right" => 39,
        "up" => 38,
        "down" => 40,
        "minus" | "-" => 189,
        "equal" | "plus" | "=" => 187,
        "," => 188,
        "." => 190,
        "/" => 191,
        ";" => 186,
        "[" => 219,
        "]" => 221,
        "\\" => 220,
        "'" => 222,
        "~" | "\u{60}" => 192,
        _ => return err("unsupported_key"),
    })
}
fn mouse(flags: u32, data: i32) -> R<()> {
    send(INPUT {
        r#type: INPUT_MOUSE,
        Anonymous: INPUT_0 {
            mi: MOUSEINPUT {
                dwFlags: flags,
                mouseData: data as u32,
                ..Default::default()
            },
        },
    })
}
pub(super) fn hit(id: usize, p: (i32, i32)) -> R<()> {
    unsafe {
        if GetAncestor(WindowFromPoint(POINT { x: p.0, y: p.1 }), GA_ROOT) as usize != id {
            return err("point_obstructed");
        }
        Ok(())
    }
}
pub(super) fn cursor() -> R<(i32, i32)> {
    let mut p = POINT::default();
    if unsafe { GetCursorPos(&mut p) } == 0 {
        return err("cursor_unavailable");
    }
    Ok((p.x, p.y))
}
fn move_cursor((x, y): (i32, i32), fallback_error: &mut Option<u32>) -> R<()> {
    if fallback_error.is_none() {
        if unsafe { SetCursorPos(x, y) } != 0 {
            return Ok(());
        }
        *fallback_error = Some(unsafe { GetLastError() });
        if unsafe { SetPhysicalCursorPos(x, y) } != 0 {
            *fallback_error = None;
            return Ok(());
        }
    }
    let [left, top, width, height] = desktop::bounds();
    let scale = |point: i32, origin: i32, size: i32| -> R<i32> {
        let offset = i64::from(point) - i64::from(origin);
        if !(0..i64::from(size)).contains(&offset) {
            return err("invalid_coordinates");
        }
        Ok(((offset * 65536 + 32768) / i64::from(size)) as i32)
    };
    send(INPUT {
        r#type: INPUT_MOUSE,
        Anonymous: INPUT_0 {
            mi: MOUSEINPUT {
                dx: scale(x, left, width)?,
                dy: scale(y, top, height)?,
                dwFlags: MOUSEEVENTF_MOVE | MOUSEEVENTF_VIRTUALDESK | MOUSEEVENTF_ABSOLUTE,
                ..Default::default()
            },
        },
    })?;
    Ok(())
}

struct MotionTimer(HANDLE);

impl MotionTimer {
    fn new() -> Self {
        Self(unsafe {
            CreateWaitableTimerExW(
                null(),
                null(),
                CREATE_WAITABLE_TIMER_HIGH_RESOLUTION,
                0x100002,
            )
        })
    }

    fn sleep(&self, duration: Duration) {
        let due = -(duration.as_nanos().div_ceil(100) as i64).max(1);
        if !self.0.is_null() && unsafe { SetWaitableTimer(self.0, &due, 0, None, null(), 0) } != 0 {
            unsafe {
                WaitForSingleObject(self.0, INFINITE);
            }
        } else {
            sleep(duration);
        }
    }
}

impl Drop for MotionTimer {
    fn drop(&mut self) {
        if !self.0.is_null() {
            unsafe {
                CloseHandle(self.0);
            }
        }
    }
}

fn motion_steps(distance: f64) -> u32 {
    ((85.0 + distance * 0.36) / 4.0).ceil() as u32
}
fn ease(t: f64) -> f64 {
    t * t * (3.0 - 2.0 * t)
}

fn confirm_frame(
    start: (i32, i32),
    expected: (i32, i32),
    mut read: impl FnMut() -> R<(i32, i32)>,
    mut wait: impl FnMut(),
) -> R<()> {
    for attempt in 0..=3 {
        let actual = read()?;
        if actual == expected {
            return Ok(());
        }
        if actual != start {
            return err("cursor_moved");
        }
        if attempt < 3 {
            wait();
        }
    }
    err("input_blocked")
}

#[test]
fn motion_readback() {
    let a = (0, 0);
    let b = (1, 0);
    let mut samples = [a, a, b].into_iter();
    assert!(confirm_frame(a, b, || Ok(samples.next().unwrap()), || {}).is_ok());
    assert_eq!(
        confirm_frame(a, b, || Ok(a), || {})
            .unwrap_err()
            .to_string(),
        "input_blocked"
    );
    assert_eq!(
        confirm_frame(a, b, || Ok((2, 0)), || panic!())
            .unwrap_err()
            .to_string(),
        "cursor_moved"
    );
}

// A late sample may repeat the last confirmed point. Do not write or advance
// until the current point is visible again. A persistent mismatch is a takeover.
fn settled(
    prior: (i32, i32),
    current: (i32, i32),
    mut read: impl FnMut() -> R<(i32, i32)>,
    mut wait: impl FnMut() -> R<()>,
) -> R<()> {
    for i in 0..=3 {
        let point = read()?;
        if point == current {
            return Ok(());
        }
        if point != prior || i == 3 {
            return err("cursor_moved");
        }
        wait()?;
    }
    unreachable!()
}

#[test]
fn late_frame_requires_exact_recovery() {
    let a = (8, 10);
    let b = (10, 10);
    let mut samples = [a, a, b].into_iter();
    settled(a, b, || Ok(samples.next().unwrap()), || Ok(())).unwrap();
    assert_eq!(
        settled(a, b, || Ok(a), || Ok(())).unwrap_err().to_string(),
        "cursor_moved"
    );
    assert_eq!(
        settled(a, b, || Ok((9, 10)), || panic!())
            .unwrap_err()
            .to_string(),
        "cursor_moved"
    );
    assert_eq!(
        settled(a, b, || Ok(a), || err("user_cancelled"))
            .unwrap_err()
            .to_string(),
        "user_cancelled"
    );
}

// Advance at most one sample per tick even after a scheduling stall.
pub(super) fn approach(p: (i32, i32), guard: impl Fn() -> R<()>) -> R<()> {
    let start = cursor()?;
    if start == p {
        return guard();
    }
    let dx = p.0 as f64 - start.0 as f64;
    let dy = p.1 as f64 - start.1 as f64;
    let steps = motion_steps(dx.hypot(dy));
    let timer = MotionTimer::new();
    let mut fallback_error = None;
    let mut prior = start;
    let mut previous = start;
    let wait = || {
        timer.sleep(Duration::from_millis(2));
        guard()
    };
    for i in 1..=steps {
        let tick = Instant::now();
        let t = ease(i as f64 / steps as f64);
        let next = (
            start.0 + (dx * t).round() as i32,
            start.1 + (dy * t).round() as i32,
        );
        if next != previous {
            guard()?;
            settled(prior, previous, cursor, wait)?;
            if let Err(e) = move_cursor(next, &mut fallback_error) {
                if e.to_string() != "input_blocked" {
                    return Err(e);
                }
            }
            if let Err(e) = confirm_frame(previous, next, cursor, || {
                timer.sleep(Duration::from_millis(2))
            }) {
                guard()?;
                if previous != start && e.to_string() == "input_blocked" {
                    return err("motion_stalled");
                }
                return Err(e);
            }
            prior = previous;
            previous = next;
        }
        if i < steps {
            timer.sleep(Duration::from_millis(4).saturating_sub(tick.elapsed()));
        }
    }
    guard()?;
    settled(prior, p, cursor, wait)
}
#[test]
fn approach_has_bounded_steps() {
    for distance in [1., 80., 512., 1920., 3840., 7680.] {
        let n = motion_steps(distance);
        let mut prev = 0.;
        for i in 1..=n {
            let point = (distance * ease(i as f64 / n as f64)).round();
            assert!((0.0..=17.0).contains(&(point - prev)));
            prev = point;
        }
        assert_eq!(prev, distance);
    }
}
fn glide(p: (i32, i32), duration: Option<u64>, guard: &impl Fn() -> R<()>) -> R<()> {
    let (x, y) = cursor()?;
    if (x, y) == p {
        return guard();
    }
    let (dx, dy) = (p.0 - x, p.1 - y);
    let n =
        duration.unwrap_or_else(|| ((dx as f64).hypot(dy as f64) * 0.08).clamp(18., 120.) as u64);
    let start = Instant::now();
    let timer = MotionTimer::new();
    let mut fallback_error = None;
    let mut previous = (x, y);
    loop {
        guard()?;
        let t = (start.elapsed().as_secs_f64() * 1000. / n.max(1) as f64).min(1.);
        let f = t * t * (3. - 2. * t);
        let next = (
            x + (dx as f64 * f).round() as i32,
            y + (dy as f64 * f).round() as i32,
        );
        if next != previous {
            move_cursor(next, &mut fallback_error)?;
            previous = next;
        }
        if t >= 1. {
            break;
        }
        timer.sleep(
            Duration::from_millis(6).min(Duration::from_millis(n).saturating_sub(start.elapsed())),
        );
    }
    // SendInput queues mouse movement. Verify the actual cursor before a click.
    if fallback_error.is_some() {
        let deadline = Instant::now() + Duration::from_millis(25);
        while cursor()? != p && Instant::now() < deadline {
            guard()?;
            timer.sleep(Duration::from_millis(2));
        }
    }
    let actual = cursor()?;
    if actual != p {
        return Err(CommandError {
            code: if fallback_error.is_some() {
                "input_blocked"
            } else {
                "cursor_moved"
            },
            message: format!(
                "Cursor at {actual:?}, expected {p:?}. SetCursorPos error: {fallback_error:?}."
            ),
        }
        .into());
    }
    Ok(())
}
fn wait(n: u64, guard: &impl Fn() -> R<()>) -> R<()> {
    let deadline = Instant::now() + Duration::from_millis(n);
    let timer = MotionTimer::new();
    while let Some(remaining) = deadline.checked_duration_since(Instant::now()) {
        guard()?;
        timer.sleep(remaining.min(Duration::from_millis(8)));
    }
    guard()
}
fn normalize(t: &str) -> String {
    t.split_whitespace()
        .collect::<Vec<_>>()
        .join(" ")
        .to_lowercase()
}
fn coord(obs: &V, x: i32, y: i32) -> R<(i32, i32)> {
    let s = &obs["screenshot"];
    if s.is_null() {
        return err("no_screenshot");
    }
    if x < 0
        || y < 0
        || x as i64 >= s["width"].as_i64().unwrap_or(0)
        || y as i64 >= s["height"].as_i64().unwrap_or(0)
    {
        return err("invalid_coordinates");
    }
    Ok((
        x + s["origin_x"].as_i64().ok_or("no_screenshot")? as i32,
        y + s["origin_y"].as_i64().ok_or("no_screenshot")? as i32,
    ))
}
impl App {
    fn keyboard(&self, a: &Args, id: usize, guard: &impl Fn() -> R<()>) -> R<()> {
        // The overlay briefly holds this lock while checking expired keys.
        let _l = lock_with_retry(&self.dir.join("keyboard.lock"), 3)?;
        let marker = |v| self.dir.join(format!("held-key-{v:03}"));
        guard()?;
        if a.cmd == "type" {
            let interval = a.limit("interval-ms", 0, 2000)?;
            let text = a.text("text")?.replace("\r\n", "\n");
            let mut events = Vec::with_capacity(68);
            for (index, ch) in text.chars().enumerate() {
                if index % 32 == 0 {
                    guard()?;
                }
                let mut units = [0; 2];
                for &mut unit in ch.encode_utf16(&mut units) {
                    let (v, unicode) = match unit {
                        13 | 10 => (13, false),
                        9 => (9, false),
                        _ => (unit, true),
                    };
                    if !unicode && marker(v).exists() {
                        return err("key_held");
                    }
                    events.push(key_event(v, false, unicode));
                    events.push(key_event(v, true, unicode));
                }
                if interval > 0 || events.len() >= 64 {
                    guard()?;
                    send_sequence(&events)?;
                    events.clear();
                }
                if interval > 0 {
                    wait(interval, guard)?
                }
            }
            guard()?;
            return send_sequence(&events);
        }
        let raw = a.req("key")?;
        if a.cmd == "key-down" || a.cmd == "key-up" {
            let v = vk(raw)?;
            let file = marker(v);
            if a.cmd == "key-up" {
                if file.exists() {
                    key(v, true, false)?;
                    fs::remove_file(file)?
                }
            } else if !file.exists() {
                fs::write(&file, format!("{id} {}", extended(v) as u8))?;
                if let Err(e) = key(v, false, false) {
                    let _ = fs::remove_file(file);
                    return Err(e);
                }
            }
            return Ok(());
        }
        let keys = raw.split('+').map(vk).collect::<R<Vec<_>>>()?;
        let mut down = Vec::new();
        if keys.last().is_some_and(|&v| marker(v).exists()) {
            return err("key_held");
        }
        for v in keys {
            if !marker(v).exists() && !down.contains(&v) {
                down.push(v);
            }
        }
        let events: Vec<_> = down
            .iter()
            .map(|&v| key_event(v, false, false))
            .chain(down.iter().rev().map(|&v| key_event(v, true, false)))
            .collect();
        guard()?;
        send_sequence(&events)
    }
    fn compat_input(&self, plan: &V) -> R<()> {
        use std::io::Write;
        use std::process::Stdio;
        self.require()?;
        let mut plan = plan.clone();
        let remaining = self
            .end
            .ok_or("invalid_batch")?
            .saturating_duration_since(Instant::now());
        plan["expires"] = json!((now() / 1_000_000 + remaining.as_millis().min(5000)) as u64);
        plan["owner"] = json!(std::process::id());
        let mut child = Command::new(self.root.join("bin/batch-input.exe"))
            .creation_flags(CREATE_NO_WINDOW)
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .stderr(Stdio::null())
            .spawn()?;
        writeln!(child.stdin.take().ok_or("desktop_input_failed")?, "{plan}")?;
        let output = child.wait_with_output()?;
        let message = String::from_utf8_lossy(&output.stdout);
        if !output.status.success() || message.trim() != "ok" {
            return err(match message.trim() {
                "input_blocked" | "activation_failed" | "point_obstructed"
                | "no_active_session" | "desktop_locked" | "stale_observation"
                | "user_cancelled" | "cursor_moved" => message.trim(),
                _ => {
                    return Err(CommandError {
                        code: "desktop_input_failed",
                        message: format!(
                            "Input helper exited with {} ({})",
                            output.status,
                            message.trim().chars().take(100).collect::<String>()
                        ),
                    }
                    .into())
                }
            });
        }
        Ok(())
    }
    pub fn act(&self, a: &Args) -> R<V> {
        let cmd = a.cmd.as_str();
        if cmd == "key-up" {
            self.keyboard(a, 0, &|| Ok(()))?;
            return Ok(json!({"action":cmd,"key":a.req("key")?}));
        }
        if !matches!(
            cmd,
            "click"
                | "hold"
                | "move"
                | "scroll"
                | "drag"
                | "key"
                | "key-down"
                | "type"
                | "select"
                | "perform"
                | "set-value"
        ) {
            return err("unknown_command");
        }
        let id = a.hwnd()?;
        let obs = read(&self.path(id)).map_err(|_| "no_observation")?;
        if a.get("observation-id")
            .is_some_and(|s| s.trim().is_empty() || obs["observation_id"] != s)
        {
            return err("stale_observation");
        }
        let original = &obs["window"];
        let valid = || -> R<()> {
            let win = desktop::info(id)?;
            if ["pid", "rect", "class_name"]
                .iter()
                .any(|&k| win[k] != original[k])
            {
                return err("stale_observation");
            }
            Ok(())
        };
        valid()?;
        let guard = || -> R<()> {
            self.require()?;
            if desktop::fg() != id {
                return err("activation_failed");
            }
            Ok(())
        };
        if a.may_activate() {
            desktop::activate(self, id)?;
        }
        guard()?;
        if matches!(cmd, "select" | "perform" | "set-value") {
            let result = access::perform(self, id, a, &obs)?;
            self.mark_action()?;
            return Ok(result);
        }
        let mut point = None;
        let keyboard = matches!(cmd, "key" | "key-down" | "type");
        let focus = if keyboard && a.get("element").is_some() {
            if a.get("x").is_some() || a.get("y").is_some() {
                return err("invalid_argument");
            }
            Some(access::focus(id, a, &obs)?)
        } else {
            None
        };
        if !keyboard && a.get("element").is_some() {
            if a.get("x").is_some() || a.get("y").is_some() {
                return err("invalid_argument");
            }
            point = Some(access::center(id, a, &obs)?);
        } else if matches!(cmd, "move" | "scroll" | "hold" | "click") {
            point = Some(coord(&obs, a.number("x")?, a.number("y")?)?)
        } else if cmd == "drag" {
            point = Some(coord(&obs, a.number("from-x")?, a.number("from-y")?)?)
        }
        let mut method = "input";
        if let Some(p) = point {
            let dur = a.limit("duration-ms", if cmd == "drag" { 350 } else { 800 }, 30000)?;
            let end = if cmd == "drag" {
                let e = coord(&obs, a.number("to-x")?, a.number("to-y")?)?;
                hit(id, e)?;
                Some(e)
            } else {
                None
            };
            let (down, up) = match a.get("button").unwrap_or("left") {
                "left" => (MOUSEEVENTF_LEFTDOWN, MOUSEEVENTF_LEFTUP),
                "right" => (MOUSEEVENTF_RIGHTDOWN, MOUSEEVENTF_RIGHTUP),
                "middle" => (MOUSEEVENTF_MIDDLEDOWN, MOUSEEVENTF_MIDDLEUP),
                _ => return err("invalid_argument"),
            };
            let count = a.limit("count", 1, 2)?;
            if count == 0 {
                return err("invalid_argument");
            }
            hit(id, p)?;
            let (dx, dy) = if cmd == "scroll" {
                let wheel = |axis| -> R<i32> {
                    Ok(a.get(axis).map(str::parse::<i32>).transpose()?.unwrap_or(0))
                };
                (wheel("dx")?, wheel("dy")?)
            } else {
                (0, 0)
            };
            let compatible =
                matches!(cmd, "click" | "scroll") && dx.unsigned_abs().max(dy.unsigned_abs()) <= 24;
            let automatic = a.has("auto-pointer") && compatible;
            let prepare_pointer = || -> R<V> {
                guard()?;
                valid()?;
                hit(id, p)?;
                let record = read(&self.dir.join("session.json"))?;
                Ok(json!({
                    "pointer": {
                        "action":cmd,"window":id,"pid":original["pid"],"rect":original["rect"],
                        "x":p.0,"y":p.1,"dx":dx,"dy":dy,
                        "down":down,"up":up,"count":count,"directory":self.dir,
                        "observation_file":self.path(id),"observation_id":obs["observation_id"],
                        "session_id":record["session_id"],"overlay_pid":record["pid"],
                        "previous_action":self.last_action()?,
                        "no_refresh":a.has("no-refresh"),"refresh_llm":a.has("refresh-llm"),
                        "refresh_fast":a.has("refresh-fast"),
                    }
                }))
            };
            if a.has("prepare-pointer") {
                if !compatible || self.end.is_some() {
                    return err("invalid_argument");
                }
                return prepare_pointer();
            }
            let fallback = || -> R<V> {
                let plan = prepare_pointer()?;
                if self.end.is_none() {
                    return Ok(plan);
                }
                self.compat_input(&plan["pointer"])?;
                self.mark_pointer(a, id, Some(p))?;
                Ok(json!({"action":cmd,"window":id,"method":"desktop-input"}))
            };
            if self.end.is_some() && a.get("input") == Some("desktop") {
                if !compatible {
                    return err("invalid_argument");
                }
                return fallback();
            }
            if automatic && desktop::is_settings(original, id) {
                return fallback();
            }
            if self.owner_guard.is_some() {
                let origin = cursor()?;
                if let Err(e) = approach(p, &guard) {
                    if e.to_string() == "input_blocked" && cursor()? == origin && !a.has("dry-run")
                    {
                        guard()?;
                        valid()?;
                        hit(id, p)?;
                        return err("lab_declined_before_input");
                    }
                    return Err(e);
                }
            } else if let Err(error) = glide(p, None, &guard) {
                let unavailable = error.to_string() == "input_blocked"
                    || error
                        .downcast_ref::<CommandError>()
                        .is_some_and(|e| e.code == "input_blocked");
                // Moving the cursor has not sent any click or wheel events.
                if unavailable && automatic {
                    return fallback();
                }
                let can_use_pattern = cmd == "scroll"
                    || (cmd == "click"
                        && a.get("button").unwrap_or("left") == "left"
                        && count == 1
                        && a.get("element").is_none());
                if !unavailable
                    || !can_use_pattern
                    || !access::pointer_action(a, id, p, &|| {
                        guard()?;
                        valid()?;
                        hit(id, p)
                    })?
                {
                    return Err(error);
                }
                method = "uia";
            }
            if method == "input" {
                valid()?;
                guard()?;
                hit(id, p)?;
                if cmd == "scroll" {
                    let horizontal = dx.checked_mul(120).ok_or("invalid_argument")?;
                    let vertical = dy.checked_mul(-120).ok_or("invalid_argument")?;
                    for (flag, delta) in [
                        (MOUSEEVENTF_HWHEEL, horizontal),
                        (MOUSEEVENTF_WHEEL, vertical),
                    ] {
                        if delta != 0 {
                            guard()?;
                            if cursor()? != p {
                                return err("cursor_moved");
                            }
                            mouse(flag, delta)?;
                        }
                    }
                } else if cmd != "move" {
                    for i in 0..count {
                        if i > 0 {
                            ms(60)
                        }
                        guard()?;
                        valid()?;
                        hit(id, p)?;
                        if cursor()? != p {
                            return err("cursor_moved");
                        }
                        mouse(down, 0)?;
                        let check = || {
                            guard()?;
                            hit(id, cursor()?)
                        };
                        let res = if let Some(end) = end {
                            glide(end, Some(dur), &check)
                        } else {
                            wait(if cmd == "hold" { dur } else { 50 }, &check)
                        };
                        let release = mouse(up, 0);
                        res?;
                        release?;
                    }
                }
            }
        }
        let editor = if a.editor_step() {
            access::focused_editor(id).ok()
        } else {
            None
        };
        if self.continuing_editor.is_some() && editor != self.continuing_editor {
            return err("focus_changed");
        }
        if keyboard {
            self.keyboard(a, id, &|| {
                guard()?;
                if let Some(check) = &focus {
                    check()?;
                }
                if let Some(expected) = &self.continuing_editor {
                    if access::focused_editor(id)? != *expected {
                        return err("focus_changed");
                    }
                }
                Ok(())
            })?
        }
        let editor = if cmd == "key"
            && a.get("key")
                .is_some_and(|k| k.eq_ignore_ascii_case("ctrl+l"))
        {
            access::focused_editor(id).ok()
        } else {
            editor
        };
        if let Some(editor) = editor.filter(|_| !a.submit_key()) {
            self.mark_editor(editor)?;
        } else {
            self.mark_pointer(a, id, point)?;
        }
        let mut result = json!({"action":cmd,"window":id,"method":method});
        if self.end.is_none()
            && !a.has("no-refresh")
            && (cmd != "key-down" || a.has("refresh-fast") || a.has("refresh-llm"))
        {
            let mut next = Args::default();
            next.v.insert("window".into(), id.to_string());
            if a.has("refresh-fast") || a.has("refresh-llm") {
                next.v.insert("fast".into(), "true".into());
                next.v.insert(
                    if a.has("refresh-llm") {
                        "llm"
                    } else {
                        "compact"
                    }
                    .into(),
                    "true".into(),
                );
            }
            match self.observe(&next) {
                Ok(s) => {
                    result["state"] = s["state"].clone();
                    if let (Some(before), Ok(after)) =
                        (obs["digest"].as_u64(), read(&self.path(id)))
                    {
                        if let Some(current) = after["digest"].as_u64() {
                            result["screen_changed"] = json!(before != current);
                        }
                    }
                }
                Err(e) => result["refresh_error"] = error(&*e)["error"].clone(),
            }
        }
        Ok(result)
    }
    pub fn wait_label(&self, a: &Args) -> R<V> {
        let id = a.hwnd()?;
        let label = normalize(a.req("text")?);
        if label.is_empty() {
            return err("invalid_argument");
        }
        let start = Instant::now();
        let limit = a.limit("wait-ms", 1500, 5000)?;
        let mut options = Args::default();
        options.v.insert("fast".into(), "true".into());
        options.v.insert("compare".into(), "true".into());
        let mut prior = None;
        let first = desktop::info(id)?;
        let watch = (limit > 0)
            .then(|| desktop::ChangeWatch::new(first["pid"].as_u64().unwrap_or(0) as u32));
        loop {
            let (s, _) = self.scan(id, &options)?;
            if !a.has("probe") {
                write(&self.path(id), &Self::observation_identity(&s))?;
            }
            if s["window"]["pid"] != first["pid"]
                || s["window"]["rect"] != first["rect"]
                || desktop::fg() != id
            {
                return err("stale_observation");
            }
            let v = &s["vision"];
            if v["ocr"] != "ok" {
                return err("ocr_unavailable");
            }
            let mut matches = vec![];
            for k in ["buttons", "text"] {
                for item in v[k].as_array().into_iter().flatten() {
                    if normalize(item["text"].as_str().unwrap_or("")) == label
                        || normalize(item["alternative"].as_str().unwrap_or("")) == label
                    {
                        if item["source"] == "conflict" {
                            return err("ocr_conflict");
                        }
                        matches.push((k, item))
                    }
                }
            }
            if a.cmd == "expect-text" {
                if let Some((_, p)) = matches.first() {
                    return Ok(json!({"matched":p,"observation_id":s["observation_id"]}));
                }
            } else {
                if matches.len() > 1 {
                    return err("ambiguous_label");
                }
                if let Some(("buttons", p)) = matches.first().copied() {
                    if p["low_contrast"] == true && p["uia_confirmed"] != true {
                        return err("ocr_unconfirmed");
                    }
                    if self.cfg["gpu_ocr"] == "on"
                        && (v["ocr_backend"] != "winrt+directml" || p["source"] != "both")
                    {
                        return err("ocr_unconfirmed");
                    }
                    if prior.as_ref() == Some(p) {
                        let [x, y]: [i32; 2] = serde_json::from_value(p["center"].clone())?;
                        hit(id, coord(&s, x, y)?)?;
                        if !a.has("dry-run") {
                            let mut click = Args {
                                cmd: "click".into(),
                                v: HashMap::from([
                                    ("window".into(), id.to_string()),
                                    ("x".into(), x.to_string()),
                                    ("y".into(), y.to_string()),
                                    ("no-refresh".into(), "true".into()),
                                    ("foreground-only".into(), "true".into()),
                                    (
                                        "observation-id".into(),
                                        s["observation_id"].as_str().unwrap().into(),
                                    ),
                                ]),
                                ..Default::default()
                            };
                            if self.end.is_some() && a.has("auto-pointer") {
                                click.v.insert("auto-pointer".into(), "true".into());
                            }
                            self.act(&click)?;
                        }
                        return Ok(
                            json!({"action":"click-label","clicked":!a.has("dry-run"),"matched":p,"observation_id":s["observation_id"]}),
                        );
                    }
                    if prior.is_none() {
                        prior = Some(p.clone());
                        ms(60);
                        continue;
                    }
                }
                if prior.is_some() {
                    return err("unstable_label");
                }
            }
            if start.elapsed() >= Duration::from_millis(limit) {
                return err("text_not_found");
            }
            if let Some(watch) = &watch {
                watch.wait(Duration::from_millis(limit).saturating_sub(start.elapsed()))
            }
        }
    }
}
