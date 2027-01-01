use super::*;
use std::collections::{BTreeMap, HashSet};
use windows_sys::Win32::UI::Accessibility::{SetWinEventHook, UnhookWinEvent, HWINEVENTHOOK};

#[derive(Default)]
struct Pending {
    window: usize,
    tracked: HashSet<usize>,
    hook: usize,
    handles: HashSet<usize>,
    invalid: bool,
}
thread_local! {
    static EVENTS: std::cell::RefCell<Pending> = std::cell::RefCell::new(Pending::default());
}

unsafe extern "system" fn notify(
    h: HWINEVENTHOOK,
    event: u32,
    hwnd: HWND,
    obj: i32,
    _: i32,
    _: u32,
    _: u32,
) {
    if obj != 0 && obj != OBJID_CLIENT {
        return;
    }
    EVENTS.with(|slot| {
        let mut q = slot.borrow_mut();
        if q.hook != h as usize {
            return;
        }
        // A destroyed button may no longer pass IsChild. Keep its original handle.
        if hwnd as usize != q.window
            && !q.tracked.contains(&(hwnd as usize))
            && IsChild(q.window as HWND, hwnd) == 0
        {
            return;
        }
        match event {
            EVENT_OBJECT_CREATE | EVENT_OBJECT_DESTROY | EVENT_OBJECT_REORDER => q.invalid = true,
            EVENT_OBJECT_NAMECHANGE
            | EVENT_OBJECT_STATECHANGE
            | EVENT_OBJECT_LOCATIONCHANGE
            | EVENT_OBJECT_SHOW
            | EVENT_OBJECT_HIDE => {
                if q.handles.len() >= 400 {
                    q.invalid = true;
                } else {
                    q.handles.insert(hwnd as usize);
                }
            }
            _ => (),
        }
    });
}

pub(super) struct Tracker {
    flat: bool,
    pid: u32,
    root_key: Option<Vec<i32>>,
    hook: HWINEVENTHOOK,
    handles: HashMap<usize, i32>,
    virtual_ids: Vec<i32>,
    audit: Vec<i32>,
    baseline: HashMap<i32, V>,
    changed: BTreeMap<i32, V>,
    checked: Instant,
}
impl Drop for Tracker {
    fn drop(&mut self) {
        unsafe {
            UnhookWinEvent(self.hook);
        }
    }
}

impl Tracker {
    pub(super) fn start(id: usize) -> Option<Self> {
        let mut pid = 0;
        unsafe {
            GetWindowThreadProcessId(id as HWND, &mut pid);
        }
        if pid == 0 {
            return None;
        }
        let hook = unsafe {
            SetWinEventHook(
                EVENT_OBJECT_CREATE,
                EVENT_OBJECT_NAMECHANGE,
                null_mut(),
                Some(notify),
                pid,
                0,
                WINEVENT_OUTOFCONTEXT,
            )
        };
        if hook.is_null() {
            return None;
        }
        EVENTS.with(|s| {
            *s.borrow_mut() = Pending {
                hook: hook as usize,
                window: id,
                ..Default::default()
            }
        });
        Some(Self {
            flat: false,
            pid,
            root_key: None,
            hook,
            handles: HashMap::new(),
            virtual_ids: Vec::new(),
            audit: Vec::new(),
            baseline: HashMap::new(),
            changed: BTreeMap::new(),
            checked: Instant::now(),
        })
    }
    pub(super) fn supported(id: usize) -> bool {
        let mut class = [0u16; 128];
        unsafe {
            GetClassNameW(id as HWND, class.as_mut_ptr(), 128);
        }
        let parent = string(&class);
        parent.starts_with("WindowsForms10.Window.") || parent == "#32770"
    }

    fn register(&mut self, buttons: &HashMap<i32, Element>) -> Option<()> {
        for (&idx, e) in buttons {
            let hwnd = unsafe { e.CurrentNativeWindowHandle().ok()?.0 as usize };
            if hwnd == 0 {
                self.virtual_ids.push(idx);
            } else if self.handles.insert(hwnd, idx).is_some() {
                return None;
            }
        }
        self.flat = !self.handles.is_empty() && self.virtual_ids.len() <= 4;
        EVENTS.with(|s| s.borrow_mut().tracked.extend(self.handles.keys().copied()));
        Some(())
    }

    pub(super) fn for_lookup(
        id: usize,
        root: &Element,
        buttons: &HashMap<i32, Element>,
    ) -> Option<Self> {
        let mut t = Self::start(id)?;
        t.register(buttons)?;
        t.root_key = Some(identity(root).ok()?);
        t.flat.then_some(t)
    }

    pub(super) fn bind(
        mut self,
        items: &[V],
        buttons: &HashMap<i32, Element>,
        complete: bool,
    ) -> Option<Self> {
        self.register(buttons)?;
        for node in items {
            let idx = node["index"].as_i64()? as i32;
            if !buttons.contains_key(&idx) {
                continue;
            }
            if node["runtime_id"].is_null() {
                return None;
            }
            self.baseline.insert(idx,json!({"runtime_id":node["runtime_id"],"name":node["name"],"enabled":node["enabled"],"offscreen":node["offscreen"],"rect":node["rect"]}));
        }
        self.root_key = serde_json::from_value(items.first()?["runtime_id"].clone()).ok();
        self.flat &= complete && self.root_key.is_some() && items.len() < 400;
        (!self.baseline.is_empty()).then_some(self)
    }
    // Only use direct native children of a known window class.
    pub(super) fn live_buttons(
        &self,
        id: usize,
        buttons: &HashMap<i32, Element>,
    ) -> R<Vec<Element>> {
        if !self.flat || !Self::supported(id) {
            return err("full_observation_required");
        }
        unsafe extern "system" fn child(h: HWND, data: LPARAM) -> i32 {
            let children = &mut *(data as *mut Vec<usize>);
            children.push(h as usize);
            (children.len() < 400) as i32
        }
        let mut children = Vec::new();
        unsafe {
            let mut class = [0u16; 128];
            let mut pid = 0;
            GetWindowThreadProcessId(id as HWND, &mut pid);
            if pid != self.pid || self.root_key.as_ref() != Some(&identity(&root(id)?.1)?) {
                return err("stale_observation");
            }
            EnumChildWindows(
                id as HWND,
                Some(child),
                (&mut children as *mut Vec<usize>) as LPARAM,
            );
            if children.is_empty() || children.len() + self.virtual_ids.len() >= 400 {
                return err("full_observation_required");
            }
            let mut out = Vec::with_capacity(children.len() + self.virtual_ids.len());
            for h in children {
                let hwnd = h as HWND;
                if GetParent(hwnd) != id as HWND
                    || GetClassNameW(hwnd, class.as_mut_ptr(), 128) == 0
                {
                    return err("full_observation_required");
                }
                let kind = string(&class).to_ascii_lowercase();
                let is = |s: &str| {
                    kind == s
                        || kind
                            .strip_prefix("windowsforms10.")
                            .and_then(|v| v.split('.').next())
                            == Some(s)
                };
                if is("edit") || is("static") {
                    continue;
                }
                if !is("button") {
                    return err("full_observation_required");
                }
                if let Some(idx) = self.handles.get(&h) {
                    out.push(buttons[idx].clone());
                } else {
                    let (_, e) = root(h)?;
                    if e.CurrentControlType()? != UIA_ButtonControlTypeId {
                        return err("full_observation_required");
                    }
                    out.push(e);
                }
            }
            out.extend(self.virtual_ids.iter().map(|i| buttons[i].clone()));
            Ok(out)
        }
    }
    fn refresh(&mut self, app: &App, buttons: &HashMap<i32, Element>) -> R<V> {
        // PeekMessage delivers out-of-context WinEvents on the subscribing thread.
        unsafe {
            PeekMessageW(&mut MSG::default(), null_mut(), 0, 0, PM_NOREMOVE);
        }
        let events = EVENTS.with(|s| {
            let mut q = s.borrow_mut();
            if q.invalid || q.hook != self.hook as usize {
                return err("full_observation_required");
            }
            Ok(std::mem::take(&mut q.handles))
        })?;
        let mut dirty = HashSet::new();
        for hwnd in events {
            dirty.insert(*self.handles.get(&hwnd).ok_or("full_observation_required")?);
        }
        let event_count = dirty.len();
        if self.audit.is_empty() && self.checked.elapsed() >= Duration::from_secs(2) {
            self.audit.extend(self.handles.values().copied());
        }
        let chunk = self.audit.len().min(4);
        dirty.extend(self.audit.drain(..chunk));
        if chunk > 0 && self.audit.is_empty() {
            self.checked = Instant::now();
        }
        let virtual_count = self.virtual_ids.len().min(4);
        dirty.extend(self.virtual_ids.iter().take(virtual_count).copied());
        self.virtual_ids.rotate_left(virtual_count);
        for &idx in &dirty {
            app.require()?;
            let base = &self.baseline[&idx];
            let e = &buttons[&idx];
            let row = unsafe {
                let hwnd = e.CurrentNativeWindowHandle()?.0 as usize;
                let handle_ok = if hwnd == 0 {
                    self.virtual_ids.contains(&idx)
                } else {
                    self.handles.get(&hwnd) == Some(&idx)
                };
                if e.CurrentIsPassword()?.as_bool()
                    || e.CurrentControlType()? != UIA_ButtonControlTypeId
                    || !handle_ok
                    || json!(identity(e)?) != base["runtime_id"]
                {
                    return err("stale_observation");
                }
                let r = e.CurrentBoundingRectangle()?;
                json!({"index":idx,"name":e.CurrentName()?.to_string(),"enabled":e.CurrentIsEnabled()?.as_bool(),
                    "offscreen":e.CurrentIsOffscreen()?.as_bool(),"rect":[r.left,r.top,r.right-r.left,r.bottom-r.top]})
            };
            if ["name", "enabled", "offscreen", "rect"]
                .iter()
                .any(|&k| row[k] != base[k])
            {
                self.changed.insert(idx, row);
            } else {
                self.changed.remove(&idx);
            }
        }
        Ok(
            json!({"tracked":self.baseline.len(),"untracked":buttons.len()-self.baseline.len(),
                "pending":self.audit.len(),"polled":virtual_count,"virtual":self.virtual_ids.len(),
                "events":event_count,"checked":dirty.len(),"changed":self.changed.values().collect::<Vec<_>>() }),
        )
    }
}

impl App {
    pub(crate) fn button_delta(&self, a: &Args) -> R<V> {
        let id = a.hwnd()?;
        let stamp = a.req("observation-id")?;
        let obs = read(&self.path(id)).map_err(|_| "no_observation")?;
        let win = desktop::info(id)?;
        if stamp.is_empty()
            || obs["observation_id"] != stamp
            || ["pid", "rect", "class_name"]
                .iter()
                .any(|&k| win[k] != obs["window"][k])
        {
            return err("stale_observation");
        }
        BUTTONS.with(|slot| {
            let mut cache = slot.borrow_mut();
            let c = cache
                .as_mut()
                .filter(|c| c.window == id && c.stamp == stamp)
                .ok_or("full_observation_required")?;
            let mut tracker = c.changes.take().ok_or("full_observation_required")?;
            let result = tracker.refresh(self, &c.elements)?;
            self.require()?;
            c.changes = Some(tracker);
            Ok(result)
        })
    }
}
