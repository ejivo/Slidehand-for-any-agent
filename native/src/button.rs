use super::*;

impl Args {
    pub(crate) fn button_expectation(&self) -> R<&str> {
        self.hwnd()?;
        self.limit("wait-ms", 1500, 5000)?;
        let name = self.req("text")?;
        let expected = match (self.get("expect-name"), self.get("expect-ready")) {
            (Some(s), None) | (None, Some(s)) => s,
            _ => return err("invalid_argument"),
        };
        if name.trim().is_empty() || expected.trim().is_empty() || name == expected {
            return err("invalid_argument");
        }
        Ok(expected)
    }
}

type Pair = (Option<Element>, Option<Element>);

pub(super) fn simple_kind(kind: i32) -> bool {
    [
        UIA_ButtonControlTypeId,
        UIA_EditControlTypeId,
        UIA_TextControlTypeId,
        UIA_WindowControlTypeId,
        UIA_MenuItemControlTypeId,
        UIA_MenuBarControlTypeId,
        UIA_TitleBarControlTypeId,
    ]
    .iter()
    .any(|id| id.0 == kind)
}

pub(super) fn locate(id: usize, name: &str, next: Option<&str>) -> R<Pair> {
    let live = BUTTONS.with(|slot| {
        let cache = slot.borrow();
        let c = cache.as_ref().filter(|c| c.window == id)?;
        Some(c.changes.as_ref()?.live_buttons(id, &c.elements))
    });
    match live {
        Some(Ok(elements)) => return unique(elements, name, next, true),
        Some(Err(e)) if e.to_string() != "full_observation_required" => return Err(e),
        _ => (),
    }
    let nodes = walk(id, 60, 400, false)?;
    if nodes.len() >= 400 || nodes.iter().any(|(_, p)| p.len() >= 60) {
        return err("full_observation_required");
    }
    // A cold lookup can seed the next lookup without creating an actionable snapshot.
    let seed = BUTTONS.with(|slot| {
        slot.borrow()
            .as_ref()
            .is_none_or(|c| c.window != id || c.changes.is_none())
    });
    if seed && !nodes.is_empty() && changes::Tracker::supported(id) {
        let mut elements = HashMap::new();
        let mut simple = true;
        for (index, (e, _)) in nodes.iter().enumerate() {
            let kind = unsafe { e.CurrentControlType()? };
            if kind == UIA_ButtonControlTypeId {
                elements.insert(index as i32, e.clone());
            } else if !simple_kind(kind.0) {
                simple = false;
            }
        }
        let result = unique(elements.values().cloned(), name, next, true)?;
        if simple && !elements.is_empty() {
            if let Some(changes) = changes::Tracker::for_lookup(id, &nodes[0].0, &elements) {
                BUTTONS.with(|s| {
                    *s.borrow_mut() = Some(ButtonCache {
                        window: id,
                        stamp: String::new(),
                        elements,
                        changes: Some(changes),
                    })
                });
            }
        }
        return Ok(result);
    }
    unique(nodes.into_iter().map(|(e, _)| e), name, next, false)
}

fn unique(
    nodes: impl IntoIterator<Item = Element>,
    name: &str,
    next: Option<&str>,
    buttons_only: bool,
) -> R<Pair> {
    let (mut first, mut second) = (None, None);
    for e in nodes {
        if !buttons_only && unsafe { e.CurrentControlType()? } != UIA_ButtonControlTypeId {
            continue;
        }
        let label = unsafe { e.CurrentName()? }.to_string();
        let slot = if label == name {
            &mut first
        } else if next == Some(label.as_str()) {
            &mut second
        } else {
            continue;
        };
        if buttons_only && unsafe { e.CurrentControlType()? } != UIA_ButtonControlTypeId {
            return err("stale_observation");
        }
        if slot.replace(e).is_some() {
            return err("ambiguous_label");
        }
    }
    Ok((first, second))
}

fn ready_key(e: &Element, window: &V, name: &str) -> R<Option<V>> {
    unsafe {
        let r = e.CurrentBoundingRectangle()?;
        if !e.CurrentIsEnabled()?.as_bool()
            || e.CurrentIsOffscreen()?.as_bool()
            || r.right <= r.left
            || r.bottom <= r.top
        {
            return Ok(None);
        }
        if e.CurrentIsPassword()?.as_bool()
            || e.CurrentName()?.to_string() != name
            || e.CurrentControlType()? != UIA_ButtonControlTypeId
        {
            return err("stale_observation");
        }
        Ok(Some(json!([
            window["id"],
            window["pid"],
            window["rect"],
            name,
            identity(e)?,
            r.left,
            r.top,
            r.right,
            r.bottom
        ])))
    }
}

// A disabled control can rule out readiness, but only a fresh unique lookup
// can authorize the next action. Periodically rediscover replaced controls.
pub(super) fn probe_next<'a>(
    id: usize,
    window: &'a V,
    name: &'a str,
    mut prior: Option<Element>,
) -> impl FnMut() -> R<Option<V>> + 'a {
    let mut last = Instant::now();
    move || {
        if last.elapsed() < Duration::from_millis(300) {
            if let Some(e) = prior.as_ref() {
                unsafe {
                    if e.CurrentIsEnabled().is_ok_and(|b| !b.as_bool())
                        && e.CurrentName().is_ok_and(|s| s.to_string() == name)
                    {
                        return Ok(None);
                    }
                }
            }
        }
        prior = locate(id, name, None)?.0;
        last = Instant::now();
        match &prior {
            Some(e) => ready_key(e, window, name),
            None => Ok(None),
        }
    }
}

impl App {
    pub(crate) fn submit_and_wait(&self, a: &Args, link: &mut Option<V>) -> R<V> {
        let id = a.hwnd()?;
        let expected = a.req("expect-ready")?;
        if !a.submit_key() || expected.trim().is_empty() || self.cfg["uia_enabled"] == false {
            return err("invalid_argument");
        }
        let limit = Duration::from_millis(a.limit("wait-ms", 5000, 5000)?);
        let window = desktop::info(id)?;
        let guard = || -> R<()> {
            self.require()?;
            if desktop::fg() != id {
                return err("activation_failed");
            }
            let current = desktop::info(id)?;
            if ["pid", "rect", "class_name"]
                .iter()
                .any(|k| current[*k] != window[*k])
            {
                return err("stale_observation");
            }
            Ok(())
        };
        guard()?;
        let prior = locate(id, expected, None)?.0;
        if let Some(e) = &prior {
            if ready_key(e, &window, expected)?.is_some() {
                return err("already_ready");
            }
        }
        guard()?;
        let mut key = a.clone();
        key.v.insert("foreground-only".into(), "true".into());
        key.v.insert("no-refresh".into(), "true".into());
        self.act(&key)?;
        let mut probe = probe_next(id, &window, expected, prior);
        let result = wait_ready(
            window["pid"].as_u64().ok_or("invalid_window")? as u32,
            limit,
            guard,
            || {
                *link = probe()?;
                Ok(link.is_some())
            },
        );
        if let Err(e) = result {
            self.require()?;
            return Err(CommandError {
                code: "outcome_unknown",
                message: format!("Enter was sent. Do not resubmit. Verify the page. ({e})"),
            }
            .into());
        }
        Ok(json!({"verified":true,"name":expected}))
    }
    pub(crate) fn invoke_button(&self, a: &Args, link: &mut Option<V>) -> R<V> {
        let id = a.hwnd()?;
        let name = a.req("text")?;
        let expected = a.button_expectation()?;
        let next = a.get("expect-ready");
        if self.cfg["uia_enabled"] == false {
            return err("uia_unavailable");
        }
        let limit = Duration::from_millis(a.limit("wait-ms", 1500, 5000)?);
        let window = desktop::info(id)?;
        let pid = window["pid"].as_u64().ok_or("invalid_window")? as u32;
        let guard = || -> R<()> {
            self.require()?;
            if desktop::fg() != id {
                return err("activation_failed");
            }
            let current = desktop::info(id)?;
            if ["pid", "rect", "class_name"]
                .iter()
                .any(|&k| current[k] != window[k])
            {
                return err("stale_observation");
            }
            Ok(())
        };
        guard()?;
        let (target, prior) = locate(id, name, next)?;
        if let Some(ref e) = prior {
            if ready_key(e, &window, expected)?.is_some() {
                return err("already_ready");
            }
        }
        unsafe {
            let e = target.ok_or("element_not_found")?;
            if let Some(previous) = link.take() {
                if ready_key(&e, &window, name)? != Some(previous) {
                    return err("stale_observation");
                }
            }
            let key = identity(&e)?;
            let rect = e.CurrentBoundingRectangle()?;
            let pattern =
                e.GetCurrentPatternAs::<IUIAutomationInvokePattern>(UIA_InvokePatternId)?;
            let valid = || -> R<()> {
                if identity(&e)? != key
                    || e.CurrentControlType()? != UIA_ButtonControlTypeId
                    || e.CurrentIsPassword()?.as_bool()
                    || e.CurrentIsOffscreen()?.as_bool()
                {
                    return err("stale_observation");
                }
                Ok(())
            };
            valid()?;
            if !e.CurrentIsEnabled()?.as_bool()
                || rect.right <= rect.left
                || rect.bottom <= rect.top
                || e.CurrentBoundingRectangle()? != rect
                || e.CurrentName()?.to_string() != name
            {
                return err("element_not_targetable");
            }
            guard()?;
            let dispatched = pattern.Invoke();
            if dispatched.is_ok() {
                self.pulse(
                    rect.left.midpoint(rect.right),
                    rect.top.midpoint(rect.bottom),
                );
            }
            let mut probe = probe_next(id, &window, expected, prior);
            let verified = self
                .mark_action()
                .and_then(|_| Ok(dispatched?))
                .and_then(|_| {
                    wait_ready(pid, limit, guard, || {
                        if next.is_some() {
                            *link = probe()?;
                            return Ok(link.is_some());
                        }
                        valid()?;
                        Ok(e.CurrentName()?.to_string() == expected)
                    })
                });
            if let Err(e) = verified {
                self.require()?;
                return Err(CommandError {
                    code: "outcome_unknown",
                    message: format!(
                        "Button may have executed. Do not retry. Verify the result. ({e})"
                    ),
                }
                .into());
            }
        }
        Ok(json!({"verified":true,"name":expected}))
    }
    // A null entry records ambiguity in this observation. Never choose the first duplicate.
    pub(crate) fn button_index(nodes: &[V]) -> V {
        let mut index = serde_json::Map::new();
        for node in nodes {
            if node["control_type"] != "Button" {
                continue;
            }
            if let Some(name) = node["name"].as_str().filter(|s| !s.trim().is_empty()) {
                index
                    .entry(name)
                    .and_modify(|v| *v = V::Null)
                    .or_insert_with(|| json!({"index":node["index"],"rect":node["rect"]}));
            }
        }
        V::Object(index)
    }

    pub(crate) fn expect_button(&self, a: &Args) -> R<V> {
        let id = a.hwnd()?;
        let obs = read(&self.path(id)).map_err(|_| "no_observation")?;
        let stamp = a.req("observation-id")?;
        if stamp.is_empty() || obs["observation_id"] != stamp {
            return err("stale_observation");
        }
        let name = a.req("text")?;
        let target = obs["buttons"]
            .as_object()
            .ok_or("full_observation_required")?
            .get(name)
            .ok_or("element_not_found")?;
        let idx = target["index"].as_i64().ok_or("ambiguous_label")?;
        let guard = || -> R<()> {
            self.require()?;
            if desktop::fg() != id {
                return err("activation_failed");
            }
            let current = desktop::info(id)?;
            if ["pid", "rect", "class_name"]
                .iter()
                .any(|&k| current[k] != obs["window"][k])
            {
                return err("stale_observation");
            }
            Ok(())
        };
        let limit = Duration::from_millis(a.limit("wait-ms", 1500, 5000)?);
        let mut query = Args::default();
        query.v.insert("element".into(), idx.to_string());
        let pid = obs["window"]["pid"].as_u64().ok_or("stale_observation")? as u32;
        wait_ready(pid, limit, guard, || {
            check_button(id, &query, &obs, &target["rect"])
        })?;
        Ok(json!({"ready":true,"element":idx,"observation_id":stamp}))
    }
}

pub(super) fn wait_ready(
    pid: u32,
    limit: Duration,
    guard: impl Fn() -> R<()>,
    mut inspect: impl FnMut() -> R<bool>,
) -> R<()> {
    let start = Instant::now();
    let mut watch = None;
    loop {
        guard()?;
        // A zero budget requests one immediate probe, without polling.
        if !limit.is_zero() && start.elapsed() >= limit {
            return err("button_not_ready");
        }
        if inspect()? {
            guard()?;
            return if limit.is_zero() || start.elapsed() < limit {
                Ok(())
            } else {
                err("button_not_ready")
            };
        }
        let remaining = limit.saturating_sub(start.elapsed());
        if remaining.is_zero() {
            return err("button_not_ready");
        }
        if let Some(w) = &watch {
            let until = Instant::now() + remaining.min(Duration::from_millis(100));
            while let Some(left) = until.checked_duration_since(Instant::now()) {
                if desktop::ChangeWatch::wait_change(w, left.min(Duration::from_millis(35))) {
                    break;
                }
                guard()?;
            }
        } else {
            // Recheck immediately after registration to close the subscription race.
            watch = Some(desktop::ChangeWatch::new(pid));
        }
    }
}

pub(super) fn check_button(id: usize, query: &Args, obs: &V, rect: &V) -> R<bool> {
    let e = match resolve(id, query, obs) {
        Ok(e) => e,
        Err(e) if e.to_string() == "element_not_targetable" => return Ok(false),
        Err(e) if e.downcast_ref::<windows::core::Error>().is_some() => {
            return err("stale_observation")
        }
        Err(e) => return Err(e),
    };
    unsafe {
        let r = e.CurrentBoundingRectangle()?;
        if e.CurrentControlType()? != UIA_ButtonControlTypeId
            || json!([r.left, r.top, r.right - r.left, r.bottom - r.top]) != *rect
        {
            return err("stale_observation");
        }
        Ok(!e.CurrentIsOffscreen()?.as_bool() && r.right > r.left && r.bottom > r.top)
    }
}

#[test]
fn late_readiness_does_not_authorize_next_action() {
    let result = wait_ready(
        0,
        Duration::from_millis(10),
        || Ok(()),
        || {
            ms(25);
            Ok(true)
        },
    );
    assert_eq!(result.unwrap_err().to_string(), "button_not_ready");
    wait_ready(0, Duration::ZERO, || Ok(()), || Ok(true)).unwrap();
    let cancelled = std::cell::Cell::new(false);
    let result = wait_ready(
        0,
        Duration::from_millis(500),
        || {
            if cancelled.get() {
                err("user_cancelled")
            } else {
                Ok(())
            }
        },
        || {
            cancelled.set(true);
            Ok(true)
        },
    );
    assert_eq!(result.unwrap_err().to_string(), "user_cancelled");
}

#[test]
fn wait_without_events_rechecks_and_cancels() {
    let mut calls = 0;
    wait_ready(
        0,
        Duration::from_millis(500),
        || Ok(()),
        || {
            calls += 1;
            Ok(calls == 3)
        },
    )
    .unwrap();
    let err = wait_ready(
        0,
        Duration::from_secs(1),
        || err("user_cancelled"),
        || panic!(),
    )
    .unwrap_err();
    assert_eq!(err.to_string(), "user_cancelled");
    assert_eq!(
        wait_ready(0, Duration::ZERO, || Ok(()), || Ok(false))
            .unwrap_err()
            .to_string(),
        "button_not_ready"
    );
}

#[test]
fn incomplete_or_ambiguous_buttons() {
    let mut state = json!({"uia":{"filtered":false,"truncated":false,"elements":[
        {"index":1,"control_type":"Button","name":"Save"},
        {"index":2,"control_type":"Button","name":"Save"},
        {"index":3,"control_type":"Button","name":"OK"}
    ]}});
    let obs = App::observation_identity(&state);
    assert_eq!(obs["buttons"].get("Save"), Some(&V::Null));
    assert_eq!(obs["buttons"]["OK"]["index"], 3);
    for flag in ["filtered", "truncated"] {
        state["uia"][flag] = json!(true);
        assert!(App::observation_identity(&state).get("buttons").is_none());
        state["uia"][flag] = json!(false);
    }
}
