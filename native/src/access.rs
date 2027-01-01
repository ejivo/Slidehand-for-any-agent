use super::*;
use windows::{
    core::BSTR,
    Win32::{
        System::Com::{CoCreateInstance, CLSCTX_INPROC_SERVER},
        UI::Accessibility::*,
    },
};
type Element = IUIAutomationElement;
struct ButtonCache {
    changes: Option<changes::Tracker>,
    window: usize,
    stamp: String,
    elements: HashMap<i32, Element>,
}
#[path = "button.rs"]
mod button;
#[path = "changes.rs"]
mod changes;
#[path = "web.rs"]
pub(crate) mod web;
#[cfg(test)]
#[path = "uia_lab.rs"]
mod uia_lab;
thread_local! {
    static BUTTONS: std::cell::RefCell<Option<ButtonCache>> = const { std::cell::RefCell::new(None) };
    static API: std::cell::RefCell<Option<IUIAutomation>> = const { std::cell::RefCell::new(None) };
    static TARGET: std::cell::RefCell<Option<(usize,String,i32,Element)>> = const { std::cell::RefCell::new(None) };
}
pub fn close() {
    BUTTONS.with(|s| drop(s.take()));
    TARGET.with(|s| drop(s.take()));
    API.with(|s| drop(s.take()));
}
fn automation() -> R<IUIAutomation> {
    API.with(|slot| unsafe {
        if let Some(api) = slot.borrow().as_ref() {
            return Ok(api.clone());
        }
        let api: IUIAutomation = CoCreateInstance(&CUIAutomation, None, CLSCTX_INPROC_SERVER)?;
        slot.replace(Some(api.clone()));
        Ok(api)
    })
}
fn root(id: usize) -> R<(IUIAutomation, Element)> {
    unsafe {
        let api = automation()?;
        let root = api.ElementFromHandle(windows::Win32::Foundation::HWND(id as HWND))?;
        Ok((api, root))
    }
}
fn identity(e: &Element) -> R<Vec<i32>> {
    use windows::Win32::System::Ole::*;
    unsafe {
        let array = e.GetRuntimeId()?;
        if array.is_null() {
            return err("element_not_found");
        }
        let result = (|| -> R<Vec<i32>> {
            let mut values = vec![];
            for index in SafeArrayGetLBound(array, 1)?..=SafeArrayGetUBound(array, 1)? {
                let mut v = 0i32;
                SafeArrayGetElement(array, &index, (&mut v as *mut i32).cast())?;
                values.push(v)
            }
            if values.is_empty() {
                return err("element_not_found");
            }
            Ok(values)
        })();
        let _ = SafeArrayDestroy(array);
        result
    }
}
fn walk(id: usize, depth: u64, limit: usize, raw: bool) -> R<Vec<(Element, Vec<i32>)>> {
    walk_with(id, depth, limit, raw, None)
}
fn retry_navigation(
    error: windows::core::Error,
    live: impl FnOnce() -> windows::core::Result<Element>,
) -> windows::core::Result<Element> {
    // windows-rs represents a successful call with a null element as Err(S_OK).
    if error.code().is_ok() {
        Err(error)
    } else {
        live()
    }
}
fn native_leaf(e: &Element, id: usize) -> bool {
    unsafe {
        if e.CachedControlType().ok() != Some(UIA_ButtonControlTypeId) {
            return false;
        }
        let Ok(handle) = e.CachedNativeWindowHandle() else {
            return false;
        };
        let h = handle.0 as HWND;
        if h.is_null() || GetParent(h) != id as HWND || !GetWindow(h, GW_CHILD).is_null() {
            return false;
        }
        let mut buf = [0u16; 128];
        if GetClassNameW(h, buf.as_mut_ptr(), 128) == 0 {
            return false;
        }
        let class = string(&buf);
        // WinForms also uses BS_OWNERDRAW for ordinary push buttons.
        let style = GetWindowLongW(h, GWL_STYLE) & 15;
        (class.eq_ignore_ascii_case("button") && style <= 1)
            || (class.starts_with("WindowsForms10.BUTTON.") && matches!(style, 0 | 1 | 11))
    }
}
fn walk_with(
    id: usize,
    depth: u64,
    limit: usize,
    raw: bool,
    request: Option<&IUIAutomationCacheRequest>,
) -> R<Vec<(Element, Vec<i32>)>> {
    let (api, root) = root(id)?;
    unsafe {
        let walker = if raw {
            api.RawViewWalker()?
        } else {
            api.ControlViewWalker()?
        };
        let mut todo = vec![(root, Vec::<i32>::new())];
        let plain = request.is_some() && !raw && changes::Tracker::supported(id);
        let mut out = vec![];
        while let Some((e, path)) = todo.pop() {
            if out.len() >= limit {
                break;
            }
            // Keep at most one pending sibling per level on wide, truncated trees.
            if out.len() + 1 < limit {
                if !path.is_empty() {
                    let next = match request {
                        Some(r) => walker
                            .GetNextSiblingElementBuildCache(&e, r)
                            .or_else(|error| {
                                retry_navigation(error, || walker.GetNextSiblingElement(&e))
                            }),
                        None => walker.GetNextSiblingElement(&e),
                    };
                    if let Ok(next) = next {
                        let mut sibling = path.clone();
                        *sibling.last_mut().unwrap() += 1;
                        todo.push((next, sibling));
                    }
                }
                if path.len() < depth as usize && !(plain && path.len() == 1 && native_leaf(&e, id))
                {
                    let child = match request {
                        Some(r) => walker
                            .GetFirstChildElementBuildCache(&e, r)
                            .or_else(|error| {
                                retry_navigation(error, || walker.GetFirstChildElement(&e))
                            }),
                        None => walker.GetFirstChildElement(&e),
                    };
                    if let Ok(child) = child {
                        let mut sub = path.clone();
                        sub.push(0);
                        todo.push((child, sub));
                    }
                }
            }
            out.push((e, path))
        }
        if out.len() <= 2 && depth > 0 && out.len() < limit {
            unsafe extern "system" fn child(h: HWND, data: LPARAM) -> i32 {
                let handles = &mut *(data as *mut Vec<usize>);
                if IsWindowVisible(h) != 0 {
                    handles.push(h as usize);
                }
                (handles.len() < 400) as i32
            }
            let mut children = Vec::<usize>::new();
            EnumChildWindows(
                id as HWND,
                Some(child),
                (&mut children as *mut Vec<usize>) as LPARAM,
            );
            let mut seen: std::collections::HashSet<_> =
                out.iter().filter_map(|(e, _)| identity(e).ok()).collect();
            for handle in children {
                if out.len() >= limit {
                    break;
                }
                if let Ok(node) =
                    api.ElementFromHandle(windows::Win32::Foundation::HWND(handle as HWND))
                {
                    let Ok(identity_key) = identity(&node) else {
                        continue;
                    };
                    if seen.insert(identity_key) {
                        out.push((node, vec![-1, handle as i32]));
                    }
                }
            }
        }
        Ok(out)
    }
}
pub fn tree(id: usize, a: &Args, cfg: &V, stamp: &str) -> R<V> {
    read_tree(id, a, cfg, stamp, a.get("find").is_none())
}
fn read_tree(id: usize, a: &Args, cfg: &V, stamp: &str, batch: bool) -> R<V> {
    let mut buttons = HashMap::new();
    let max = a.limit(
        "max-nodes",
        cfg["uia_max_nodes"].as_u64().unwrap_or(400),
        8000,
    )? as usize;
    let mut default_depth = cfg["uia_max_depth"].as_u64().unwrap_or(10);
    if default_depth == 10 && a.get("max-depth").is_none() {
        let mut buf = [0u16; 128];
        unsafe {
            GetClassNameW(id as HWND, buf.as_mut_ptr(), 128);
        }
        if string(&buf).starts_with("Chrome_WidgetWin_") {
            default_depth = 30;
        }
    }
    let depth = a.limit("max-depth", default_depth, 60)?;
    let mut items = vec![];
    let request = batch
        .then(|| -> R<_> {
            unsafe {
                let r = automation()?.CreateCacheRequest()?;
                r.SetTreeScope(TreeScope_Element)?;
                for prop in [
                    UIA_NamePropertyId,
                    UIA_ControlTypePropertyId,
                    UIA_NativeWindowHandlePropertyId,
                    UIA_BoundingRectanglePropertyId,
                    UIA_IsEnabledPropertyId,
                    UIA_HasKeyboardFocusPropertyId,
                    UIA_IsOffscreenPropertyId,
                ] {
                    r.AddProperty(prop)?;
                }
                Ok(r)
            }
        })
        .and_then(Result::ok);
    let mut nodes = walk_with(id, depth, max, false, request.as_ref())?;
    let mut raw = false;
    if nodes.len() <= 4 && depth > 0 && nodes.len() < max {
        if let Ok(fallback) = walk(id, depth, max, true) {
            if fallback.len() > nodes.len() {
                nodes = fallback;
                raw = true;
            }
        }
    }
    let truncated = nodes.len() >= max;
    let count = nodes.len();
    let mut complete = !raw && depth >= 2 && nodes.iter().all(|(_, p)| p.len() < depth as usize);
    let query = a.get("find").map(vision::control_label);
    let tracker = (query.is_none() && !truncated && nodes.len() <= 400)
        .then(|| changes::Tracker::start(id))
        .flatten();
    for (i, (e, mut path)) in nodes.into_iter().enumerate() {
        if raw && path.first() != Some(&-1) {
            path.insert(0, -2);
        }
        unsafe {
            let cached = request.is_some() && !raw && !path.is_empty() && path[0] >= 0;
            macro_rules! property {
                ($cached:ident, $live:ident) => {
                    if cached {
                        e.$cached().or_else(|_| e.$live())
                    } else {
                        e.$live()
                    }
                };
            }
            let name = property!(CachedName, CurrentName)
                .unwrap_or_default()
                .to_string();
            if query
                .as_ref()
                .is_some_and(|query| !vision::control_label(&name).contains(query))
            {
                continue;
            }
            let Ok(r) = (property!(CachedBoundingRectangle, CurrentBoundingRectangle)) else {
                continue;
            };
            let password = e.CurrentIsPassword().map(|x| x.as_bool()).unwrap_or(true);
            let kind = property!(CachedControlType, CurrentControlType)
                .map(|v| v.0)
                .unwrap_or_default();
            let role = match kind {
                50000 => "Button",
                50002 => "CheckBox",
                50003 => "ComboBox",
                50004 => "Edit",
                50005 => "Hyperlink",
                50007 => "ListItem",
                50008 => "List",
                50011 => "MenuItem",
                50013 => "RadioButton",
                50019 => "TabItem",
                50020 => "Text",
                50024 => "TreeItem",
                50030 => "Document",
                50032 => "Window",
                50033 => "Pane",
                _ => "Control",
            };
            complete &= button::simple_kind(kind);
            let enabled = property!(CachedIsEnabled, CurrentIsEnabled)
                .unwrap_or_default()
                .as_bool();
            let focused = property!(CachedHasKeyboardFocus, CurrentHasKeyboardFocus)
                .unwrap_or_default()
                .as_bool();
            let offscreen = property!(CachedIsOffscreen, CurrentIsOffscreen)
                .unwrap_or_default()
                .as_bool();
            let mut item = json!({"index":i,"path":path,"runtime_id":identity(&e).ok(),"name":name,"control_type":role,"is_password":password,"rect":[r.left,r.top,r.right-r.left,r.bottom-r.top],"enabled":enabled,"focused":focused,"offscreen":offscreen});
            if !password
                && !matches!(
                    role,
                    "Button" | "Pane" | "Window" | "Text" | "List" | "TabItem"
                )
            {
                if let Ok(p) =
                    e.GetCurrentPatternAs::<IUIAutomationValuePattern>(UIA_ValuePatternId)
                {
                    item["value"] = json!(p
                        .CurrentValue()
                        .unwrap_or_default()
                        .to_string()
                        .chars()
                        .take(400)
                        .collect::<String>())
                }
            }
            if role == "Button" && query.is_none() && !truncated && buttons.len() < 400 {
                buttons.insert(i as i32, e);
            }
            items.push(item)
        }
    }
    let changes = tracker.and_then(|t| t.bind(&items, &buttons, complete && count == items.len()));
    BUTTONS.with(|s| {
        *s.borrow_mut() = Some(ButtonCache {
            changes,
            window: id,
            stamp: stamp.into(),
            elements: buttons,
        })
    });
    Ok(json!({"available":true,"truncated":truncated,"filtered":query.is_some(),"elements":items}))
}
fn resolve(id: usize, a: &Args, obs: &V) -> R<Element> {
    let idx = a.number("element")?;
    let node = obs["uia"]["elements"]
        .as_array()
        .into_iter()
        .flatten()
        .find(|v| v["index"] == idx)
        .ok_or("element_not_found")?;
    let stamp = obs["observation_id"].as_str().ok_or("stale_observation")?;
    let verify = |e: &Element| -> R<()> {
        unsafe {
            if json!(identity(e)?) != node["runtime_id"]
                || e.CurrentName()?.to_string() != node["name"].as_str().unwrap_or("")
            {
                return err("stale_observation");
            }
            if e.CurrentIsPassword()?.as_bool() || !e.CurrentIsEnabled()?.as_bool() {
                return err("element_not_targetable");
            }
        }
        Ok(())
    };
    let cached = TARGET.with(|slot| {
        slot.borrow()
            .as_ref()
            .filter(|(w, s, i, _)| *w == id && s == stamp && *i == idx)
            .map(|t| t.3.clone())
    });
    let cached = cached.or_else(|| {
        BUTTONS.with(|slot| {
            let cache = slot.borrow();
            let c = cache
                .as_ref()
                .filter(|c| c.window == id && c.stamp == stamp)?;
            c.elements.get(&idx).cloned()
        })
    });
    if let Some(e) = cached {
        verify(&e)?;
        return Ok(e);
    }
    let (api, mut e) = root(id)?;
    unsafe {
        let path = serde_json::from_value::<Vec<i32>>(node["path"].clone())?;
        if let [-1, handle] = path.as_slice() {
            let h = *handle as u32 as usize as HWND;
            if IsChild(id as HWND, h) == 0 {
                return err("stale_observation");
            }
            e = api.ElementFromHandle(windows::Win32::Foundation::HWND(h))?;
        } else {
            let (w, path) = if let Some(path) = path.strip_prefix(&[-2]) {
                (api.RawViewWalker()?, path)
            } else {
                (api.ControlViewWalker()?, path.as_slice())
            };
            for &i in path {
                e = w.GetFirstChildElement(&e)?;
                for _ in 0..i {
                    e = w.GetNextSiblingElement(&e)?
                }
            }
        }
        verify(&e)?;
        TARGET.with(|slot| *slot.borrow_mut() = Some((id, stamp.to_owned(), idx, e.clone())));
    }
    Ok(e)
}
pub fn focused_editor(id: usize) -> R<V> {
    editor_at(id, None)
}
pub fn editor_at(id: usize, point: Option<(i32, i32)>) -> R<V> {
    let (api, _) = root(id)?;
    unsafe {
        let e = api.GetFocusedElement()?;
        if let Some((x, y)) = point {
            let hit = api.ElementFromPoint(windows::Win32::Foundation::POINT { x, y })?;
            if identity(&hit)? != identity(&e)? {
                return err("focus_changed");
            }
        }
        if e.CurrentControlType()? != UIA_EditControlTypeId
            || e.CurrentIsOffscreen()?.as_bool()
            || !e.CurrentHasKeyboardFocus()?.as_bool()
            || !e.CurrentIsEnabled()?.as_bool()
            || e.CurrentIsPassword()?.as_bool()
            || desktop::fg() != id
        {
            return err("focus_changed");
        }
        Ok(json!({"window":id, "pid":e.CurrentProcessId()?, "runtime_id":identity(&e)?}))
    }
}
pub fn focus(id: usize, a: &Args, obs: &V) -> R<impl Fn() -> R<()>> {
    let e = resolve(id, a, obs)?;
    unsafe {
        if e.CurrentIsOffscreen()?.as_bool()
            || !e.CurrentIsKeyboardFocusable()?.as_bool()
            || desktop::fg() != id
        {
            return err("element_not_targetable");
        }
        if !e.CurrentHasKeyboardFocus()?.as_bool() {
            e.SetFocus()?;
        }
    }
    let check = move || -> R<()> {
        unsafe {
            if desktop::fg() != id
                || !e.CurrentHasKeyboardFocus()?.as_bool()
                || e.CurrentIsPassword()?.as_bool()
            {
                return err("focus_changed");
            }
        }
        Ok(())
    };
    check()?;
    Ok(check)
}
pub fn button_name(id: usize, p: &V, shot: &V) -> Option<String> {
    (|| -> R<String> {
        let (api, _) = root(id)?;
        let point = windows::Win32::Foundation::POINT {
            x: (shot["origin_x"].as_i64().ok_or("origin")? + p["center"][0].as_i64().ok_or("x")?)
                as i32,
            y: (shot["origin_y"].as_i64().ok_or("origin")? + p["center"][1].as_i64().ok_or("y")?)
                as i32,
        };
        unsafe {
            let e = api.ElementFromPoint(point)?;
            if desktop::fg() != id
                || e.CurrentControlType()? != UIA_ButtonControlTypeId
                || !e.CurrentIsEnabled()?.as_bool()
                || e.CurrentIsOffscreen()?.as_bool()
                || e.CurrentIsPassword()?.as_bool()
            {
                return err("element_not_targetable");
            }
            Ok(e.CurrentName()?.to_string())
        }
    })()
    .ok()
    .filter(|s| !s.trim().is_empty())
}
pub fn center(id: usize, a: &Args, obs: &V) -> R<(i32, i32)> {
    let e = resolve(id, a, obs)?;
    unsafe {
        let r = e.CurrentBoundingRectangle()?;
        if e.CurrentIsOffscreen()?.as_bool() || r.right <= r.left || r.bottom <= r.top {
            return err("element_not_targetable");
        }
        Ok(((r.left + r.right) / 2, (r.top + r.bottom) / 2))
    }
}

pub fn pointer_action(
    a: &Args,
    window: usize,
    point: (i32, i32),
    guard: &impl Fn() -> R<()>,
) -> R<bool> {
    unsafe {
        // The accessibility action has no mouse modifier or multi-click semantics.
        if [VK_SHIFT, VK_CONTROL, VK_MENU, VK_LWIN, VK_RWIN]
            .iter()
            .any(|&key| GetAsyncKeyState(i32::from(key)) < 0)
        {
            return Ok(false);
        }
        let (api, root) = root(window)?;
        let physical = POINT {
            x: point.0,
            y: point.1,
        };
        let child = WindowFromPoint(physical);
        if IsChild(window as HWND, child) != 0 && a.cmd == "click" {
            if let Ok(node) = api.ElementFromHandle(windows::Win32::Foundation::HWND(child)) {
                if activate_pointer_pattern(a, vec![node], guard)? {
                    return Ok(true);
                }
            }
        }
        let walker = api.RawViewWalker()?;
        let Ok(mut hit) = api.ElementFromPoint(windows::Win32::Foundation::POINT {
            x: point.0,
            y: point.1,
        }) else {
            return Ok(false);
        };
        let mut candidates = Vec::new();
        for _ in 0..24 {
            if api.CompareElements(&hit, &root)?.as_bool() {
                return activate_pointer_pattern(a, candidates, guard);
            }
            candidates.push(hit.clone());
            let Ok(parent) = walker.GetParentElement(&hit) else {
                break;
            };
            hit = parent;
        }
        Ok(false)
    }
}

fn activate_pointer_pattern(
    a: &Args,
    candidates: Vec<Element>,
    guard: &impl Fn() -> R<()>,
) -> R<bool> {
    unsafe {
        if a.cmd == "click" {
            for item in candidates {
                if item.CurrentIsPassword()?.as_bool() {
                    return Ok(false);
                }
                if !matches!(item.CurrentControlType()?.0, 50000 | 50005 | 50011) {
                    continue;
                }
                if !item.CurrentIsEnabled()?.as_bool() || item.CurrentIsOffscreen()?.as_bool() {
                    return Ok(false);
                }
                if let Ok(pattern) =
                    item.GetCurrentPatternAs::<IUIAutomationInvokePattern>(UIA_InvokePatternId)
                {
                    guard()?;
                    pattern.Invoke()?;
                    return Ok(true);
                }
                return Ok(false);
            }
        } else if a.cmd == "scroll" {
            let dx = a.get("dx").map(str::parse::<i32>).transpose()?.unwrap_or(0);
            let dy = a.get("dy").map(str::parse::<i32>).transpose()?.unwrap_or(0);
            let steps = dx.unsigned_abs().max(dy.unsigned_abs());
            if !(1..=24).contains(&steps) {
                return Ok(false);
            }
            let amount = |delta: i32, step: u32| {
                if step >= delta.unsigned_abs() {
                    ScrollAmount_NoAmount
                } else if delta > 0 {
                    ScrollAmount_SmallIncrement
                } else {
                    ScrollAmount_SmallDecrement
                }
            };
            for item in candidates {
                if let Ok(pattern) =
                    item.GetCurrentPatternAs::<IUIAutomationScrollPattern>(UIA_ScrollPatternId)
                {
                    if !item.CurrentIsEnabled()?.as_bool()
                        || item.CurrentIsOffscreen()?.as_bool()
                        || (dx != 0 && !pattern.CurrentHorizontallyScrollable()?.as_bool())
                        || (dy != 0 && !pattern.CurrentVerticallyScrollable()?.as_bool())
                    {
                        continue;
                    }
                    for step in 0..steps {
                        guard()?;
                        pattern.Scroll(amount(dx, step), amount(dy, step))?;
                    }
                    return Ok(true);
                }
            }
        }
    }
    Ok(false)
}
pub fn perform(app: &App, id: usize, a: &Args, obs: &V) -> R<V> {
    let guard = || -> R<()> {
        app.require()?;
        if desktop::fg() != id {
            return err("activation_failed");
        }
        Ok(())
    };
    unsafe {
        if a.cmd == "select" {
            let list = walk(id, 30, 2000, false)?;
            let mut targets = vec![];
            let mut parent = None;
            if a.list.is_empty() {
                return err("invalid_argument");
            }
            for (i, name) in a.list.iter().enumerate() {
                if name.trim().is_empty() || a.list[..i].contains(name) {
                    return err("invalid_argument");
                }
                let mut found = vec![];
                for (e, _) in &list {
                    if e.CurrentName().is_ok_and(|s| s.to_string() == *name)
                        && !e.CurrentIsOffscreen()?.as_bool()
                        && e.CurrentIsEnabled()?.as_bool()
                    {
                        if let Ok(item) = e
                            .GetCurrentPatternAs::<IUIAutomationSelectionItemPattern>(
                                UIA_SelectionItemPatternId,
                            )
                        {
                            found.push(item)
                        }
                    }
                }
                if found.len() != 1 {
                    return err("ambiguous_selection");
                }
                let item = found.pop().unwrap();
                let container = identity(&item.CurrentSelectionContainer()?)?;
                if parent.as_ref().is_some_and(|p| p != &container) {
                    return err("different_containers");
                }
                parent = Some(container);
                targets.push(item);
            }
            for (i, item) in targets.iter().enumerate() {
                guard()?;
                if i == 0 {
                    item.Select()?
                } else {
                    item.AddToSelection()?
                }
            }
            for item in &targets {
                if !item.CurrentIsSelected()?.as_bool() {
                    return err("selection_failed");
                }
            }
            return Ok(json!({"action":"select","selected":targets.len(),"window":id}));
        }
        let e = resolve(id, a, obs)?;
        let bounds = e.CurrentBoundingRectangle().ok();
        guard()?;
        if a.cmd == "set-value" {
            let text = BSTR::from(a.text("value")?);
            e.GetCurrentPatternAs::<IUIAutomationValuePattern>(UIA_ValuePatternId)?
                .SetValue(&text)?;
        } else {
            match a.req("action")? {
                "focus" => e.SetFocus()?,
                "invoke" => e
                    .GetCurrentPatternAs::<IUIAutomationInvokePattern>(UIA_InvokePatternId)?
                    .Invoke()?,
                "toggle" => e
                    .GetCurrentPatternAs::<IUIAutomationTogglePattern>(UIA_TogglePatternId)?
                    .Toggle()?,
                "select" => e
                    .GetCurrentPatternAs::<IUIAutomationSelectionItemPattern>(
                        UIA_SelectionItemPatternId,
                    )?
                    .Select()?,
                "expand" => e
                    .GetCurrentPatternAs::<IUIAutomationExpandCollapsePattern>(
                        UIA_ExpandCollapsePatternId,
                    )?
                    .Expand()?,
                "collapse" => e
                    .GetCurrentPatternAs::<IUIAutomationExpandCollapsePattern>(
                        UIA_ExpandCollapsePatternId,
                    )?
                    .Collapse()?,
                "scroll_into_view" => e
                    .GetCurrentPatternAs::<IUIAutomationScrollItemPattern>(UIA_ScrollItemPatternId)?
                    .ScrollIntoView()?,
                _ => return err("invalid_action"),
            }
        }
        if let Some(r) = bounds.filter(|r| r.right > r.left && r.bottom > r.top) {
            app.pulse(r.left.midpoint(r.right), r.top.midpoint(r.bottom));
        }
    }
    Ok(json!({"action":a.cmd,"window":id}))
}
