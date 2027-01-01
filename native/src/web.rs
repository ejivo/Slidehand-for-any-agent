use super::*;
use windows::{
    core::{Interface, GUID},
    Win32::{
        Foundation::POINT,
        System::{Com::IServiceProvider, Variant::VARIANT},
    },
};

fn host_version(v: &str) -> bool {
    let Some(ns) = v
        .split('.')
        .map(|x| x.parse::<u32>().ok())
        .collect::<Option<Vec<_>>>()
    else {
        return false;
    };
    ns.len() == 3 && ns.as_slice() >= &[0, 4, 4][..]
}

fn guard(app: &App, id: usize) -> R<V> {
    app.require()?;
    if desktop::fg() != id {
        return err("activation_failed");
    }
    let w = desktop::info(id)?;
    if !w["class_name"]
        .as_str()
        .is_some_and(|s| s.starts_with("Chrome_WidgetWin_"))
    {
        return err("unsupported_browser");
    }
    Ok(json!([w["pid"], w["rect"], w["title"]]))
}

// Ask the document's accessibility provider whether it exposes IAccessible2.
fn ia2(doc: &Element) -> windows::core::Result<bool> {
    unsafe {
        let legacy = doc.GetCurrentPatternAs::<IUIAutomationLegacyIAccessiblePattern>(
            UIA_LegacyIAccessiblePatternId,
        )?;
        let provider: IServiceProvider = legacy.GetIAccessible()?.cast()?;
        let iid = GUID::from_u128(0xe89f726e_c4f4_4c19_bb19_b647d7fa8478);
        let mut ptr = null_mut();
        (Interface::vtable(&provider).QueryService)(
            provider.as_raw(),
            &IAccessible::IID,
            &iid,
            &mut ptr,
        )
        .ok()?;
        if ptr.is_null() {
            return Ok(false);
        }
        drop(windows::core::IUnknown::from_raw(ptr));
        Ok(true)
    }
}

fn wake(id: usize) -> Vec<IAccessible> {
    unsafe extern "system" fn child(h: HWND, data: LPARAM) -> i32 {
        let mut buf = [0u16; 128];
        GetClassNameW(h, buf.as_mut_ptr(), 128);
        if IsWindowVisible(h) != 0 && string(&buf).starts_with("Chrome_RenderWidgetHostHWND") {
            let mut ptr = null_mut();
            if AccessibleObjectFromWindow(
                windows::Win32::Foundation::HWND(h),
                OBJID_CLIENT as u32,
                &IAccessible::IID,
                &mut ptr,
            )
            .is_ok()
                && !ptr.is_null()
            {
                let a = IAccessible::from_raw(ptr);
                let _ = a.accChildCount();
                (*(data as *mut Vec<IAccessible>)).push(a);
            }
        }
        1
    }
    let mut providers = Vec::new();
    unsafe {
        EnumChildWindows(
            id as HWND,
            Some(child),
            (&mut providers as *mut Vec<IAccessible>) as LPARAM,
        );
    }
    providers
}
fn document(api: &IUIAutomation, window: &Element) -> R<Element> {
    unsafe {
        let cond = api.CreatePropertyCondition(
            UIA_ControlTypePropertyId,
            &VARIANT::from(UIA_DocumentControlTypeId.0),
        )?;
        let docs = window.FindAll(TreeScope_Descendants, &cond)?;
        let mut found = None;
        for i in 0..docs.Length()? {
            let doc = docs.GetElement(i)?;
            if doc.CurrentIsOffscreen()?.as_bool() {
                continue;
            }
            let r = doc.CurrentBoundingRectangle()?;
            if r.right <= r.left || r.bottom <= r.top {
                continue;
            }
            if found.is_some() {
                return err("ambiguous_document");
            }
            found = Some(doc);
        }
        if found.is_none() {
            let r = window.CurrentBoundingRectangle()?;
            let point = POINT {
                x: r.left.midpoint(r.right),
                y: r.top.midpoint(r.bottom),
            };
            let mut node = api.ElementFromPoint(point)?;
            let walker = api.RawViewWalker()?;
            for _ in 0..40 {
                if api.CompareElements(&node, window)?.as_bool() {
                    break;
                }
                if node.CurrentControlType()? == UIA_DocumentControlTypeId {
                    found = Some(node.clone())
                }
                let Ok(parent) = walker.GetParentElement(&node) else {
                    return err("document_unavailable");
                };
                node = parent;
            }
            if !api.CompareElements(&node, window)?.as_bool() {
                return err("document_unavailable");
            }
        }
        found.ok_or_else(|| "document_unavailable".into())
    }
}
fn key(e: &Element) -> R<V> {
    unsafe {
        if e.CurrentIsOffscreen()?.as_bool()
            || e.CurrentIsPassword()?.as_bool()
            || !e.CurrentIsEnabled()?.as_bool()
        {
            return err("element_not_targetable");
        }
        let kind = match e.CurrentControlType()?.0 {
            50000 => "button",
            50005 => "link",
            _ => return err("element_not_targetable"),
        };
        let name = e.CurrentName()?.to_string();
        let r = e.CurrentBoundingRectangle()?;
        if name.trim().is_empty()
            || name.chars().count() > 160
            || r.left >= r.right
            || r.top >= r.bottom
        {
            return err("element_not_targetable");
        }
        Ok(json!([
            kind,
            name,
            identity(e)?,
            r.left.midpoint(r.right),
            r.top.midpoint(r.bottom)
        ]))
    }
}

fn scan(app: &App, id: usize, api: &IUIAutomation, doc: &Element, window: &V) -> R<V> {
    let stamp = now().to_string();
    let mut keys = vec![];
    let mut rows = vec![];
    let doc_id = identity(doc)?;
    let mut partial = false;
    unsafe {
        let role = |kind: i32| {
            api.CreatePropertyCondition(UIA_ControlTypePropertyId, &VARIANT::from(kind))
        };
        let filter = api.CreateOrCondition(&role(50000)?, &role(50005)?)?;
        let all = doc.FindAll(TreeScope_Descendants, &filter)?;
        let count = all.Length()?;
        let rect = doc.CurrentBoundingRectangle()?;
        for i in 0..count {
            if i >= 160 || keys.len() >= 40 {
                partial = true;
                break;
            }
            if i % 8 == 0 {
                app.require()?
            }
            let Ok(k) = key(&all.GetElement(i)?) else {
                continue;
            };
            let x = k[3].as_i64().unwrap() as i32;
            let y = k[4].as_i64().unwrap() as i32;
            if x < rect.left || x >= rect.right || y < rect.top || y >= rect.bottom {
                continue;
            }
            rows.push(json!([keys.len(), k[0], k[1]]));
            keys.push(k);
        }
    }
    let ia2 = ia2(doc).unwrap_or(false);
    if window != &guard(app, id)? || identity(doc)? != doc_id {
        return err("stale_observation");
    }
    if keys.is_empty() {
        return err("no_web_controls");
    }
    write(
        &app.dir.join(format!("web-{id}.json")),
        &json!({"stamp":stamp,"doc":doc_id,"window":window,"keys":keys}),
    )?;
    Ok(
        json!({"source":"uia","ia2_available":ia2,"observation_id":stamp,"controls":rows,"partial":partial}),
    )
}

fn invoke(app: &App, id: usize, a: &Args, api: &IUIAutomation, doc: &Element, w: &V) -> R<V> {
    let path = app.dir.join(format!("web-{id}.json"));
    let prior = read(&path).map_err(|_| "no_observation")?;
    if prior["stamp"] != a.req("observation-id")?
        || prior["window"] != *w
        || prior["doc"] != json!(identity(doc)?)
    {
        return err("stale_observation");
    }
    let k = &prior["keys"][a.req("index")?.parse::<usize>()?];
    if k.is_null() || k[1] != a.req("text")? {
        return err("stale_observation");
    }
    let x = k[3].as_i64().ok_or("invalid_target")? as i32;
    let y = k[4].as_i64().ok_or("invalid_target")? as i32;
    unsafe {
        let walker = api.ControlViewWalker()?;
        let mut e = api.ElementFromPoint(POINT { x, y })?;
        let mut target = None;
        for _ in 0..24 {
            if api.CompareElements(&e, doc)?.as_bool() {
                let hit: Element = target.ok_or("stale_observation")?;
                let action = hit
                    .GetCurrentPatternAs::<IUIAutomationInvokePattern>(UIA_InvokePatternId)
                    .map_err(|_| "invoke_unavailable")?;
                if key(&hit)? != *k || guard(app, id)? != *w {
                    return err("stale_observation");
                }
                if a.has("dry-run") {
                    return Ok(json!({"ready":true,"dispatched":false}));
                }
                fs::remove_file(&path)?;
                app.require()?;
                let result = action.Invoke();
                app.mark_action().map_err(|_| "outcome_unknown")?;
                app.require()?;
                result.map_err(|_| "outcome_unknown")?;
                app.pulse(x, y);
                return Ok(json!({"dispatched":true,"verify":"rescan"}));
            }
            if target.is_none() && json!(identity(&e)?) == k[2] {
                target = Some(e.clone())
            }
            e = walker
                .GetParentElement(&e)
                .map_err(|_| "stale_observation")?;
        }
    }
    err("stale_observation")
}

fn viewport(id: usize) -> R<[i32; 4]> {
    unsafe extern "system" fn child(h: HWND, data: LPARAM) -> i32 {
        let mut buf = [0u16; 128];
        GetClassNameW(h, buf.as_mut_ptr(), 128);
        let mut r = RECT::default();
        if IsWindowVisible(h) != 0
            && string(&buf).starts_with("Chrome_RenderWidgetHostHWND")
            && GetWindowRect(h, &mut r) != 0
            && r.right > r.left
            && r.bottom > r.top
        {
            (*(data as *mut Vec<[i32; 4]>)).push([r.left, r.top, r.right, r.bottom]);
        }
        1
    }
    let mut views = Vec::new();
    unsafe {
        EnumChildWindows(
            id as HWND,
            Some(child),
            (&mut views as *mut Vec<[i32; 4]>) as LPARAM,
        );
    }
    if views.len() != 1 {
        return err("ambiguous_viewport");
    }
    Ok(views[0])
}

fn ocr(app: &mut App, a: &Args, id: usize, w: &V) -> R<V> {
    let path = app.dir.join(format!("web-{id}.json"));
    let prior = if a.op == "click-text" {
        let p = read(&path).map_err(|_| "no_observation")?;
        if p["stamp"] != a.req("observation-id")? || p["window"] != *w || p["ocr"] != true {
            return err("stale_observation");
        }
        Some(p)
    } else {
        None
    };
    let bounds = viewport(id)?;
    let request = Args::parse(&[
        "snapshot".into(),
        format!("--window={id}"),
        "--fast".into(),
        "--compare".into(),
    ])?;
    let (s, image) = app.scan(id, &request)?;
    let image = image.ok_or("no_screenshot")?;
    let x0 = bounds[0] as i64
        - s["screenshot"]["origin_x"]
            .as_i64()
            .ok_or("no_screenshot")?;
    let y0 = bounds[1] as i64
        - s["screenshot"]["origin_y"]
            .as_i64()
            .ok_or("no_screenshot")?;
    let width = (bounds[2] - bounds[0]) as usize;
    let height = (bounds[3] - bounds[1]) as usize;
    if x0 < 0
        || y0 < 0
        || x0 as usize + width > image.width() as usize
        || y0 as usize + height > image.height() as usize
    {
        return err("partial_viewport");
    }
    use std::hash::{DefaultHasher, Hasher};
    let mut hash = DefaultHasher::new();
    for row in image
        .as_raw()
        .chunks_exact(image.width() as usize * 4)
        .skip(y0 as usize)
        .take(height)
    {
        hash.write(&row[x0 as usize * 4..(x0 as usize + width) * 4]);
    }
    let digest = hash.finish();
    if guard(app, id)? != *w || bounds != viewport(id)? {
        return err("stale_observation");
    }
    let v = &s["vision"];
    if v["ocr"] != "ok" || v["partial"] == true {
        return err("ocr_unavailable");
    }
    let mut rows = Vec::new();
    let mut keys = Vec::new();
    let mut seen = HashMap::new();
    for n in ["buttons", "text"]
        .iter()
        .flat_map(|key| v[*key].as_array().into_iter().flatten())
    {
        let Some(label) = n["text"].as_str().filter(|t| !t.trim().is_empty()) else {
            continue;
        };
        let [x, y]: [i32; 2] = serde_json::from_value(n["center"].clone())?;
        let px = x + s["screenshot"]["origin_x"]
            .as_i64()
            .ok_or("no_screenshot")? as i32;
        let py = y + s["screenshot"]["origin_y"]
            .as_i64()
            .ok_or("no_screenshot")? as i32;
        if px < bounds[0] || px >= bounds[2] || py < bounds[1] || py >= bounds[3] {
            continue;
        }
        *seen.entry(label.to_lowercase()).or_insert(0usize) += 1;
        if n["low_contrast"] == true
            || n["source"] == "conflict"
            || (app.cfg["gpu_ocr"] == "on" && n["source"] != "both")
            || label.chars().count() > 160
        {
            continue;
        }
        if keys.len() < 40 {
            rows.push(json!([keys.len(), "text", label]));
            keys.push(json!([label, x, y]));
        }
    }
    if let Some(p) = prior {
        let i = a.req("index")?.parse::<usize>()?;
        let text = a.req("text")?;
        let k = keys.get(i).ok_or("stale_observation")?;
        if k[0] != text || p["keys"][i] != *k || p["bounds"] != json!(bounds) {
            return err("stale_observation");
        }
        if p["digest"] != digest {
            return err("frame_changed");
        }
        if seen.get(&text.to_lowercase()) != Some(&1) {
            return err("ambiguous_label");
        }
        let click = Args::parse(&[
            "click".into(),
            format!("--window={id}"),
            format!("--x={}", k[1]),
            format!("--y={}", k[2]),
            "--no-refresh".into(),
            "--foreground-only".into(),
            format!(
                "--observation-id={}",
                s["observation_id"].as_str().ok_or("no_observation")?
            ),
        ])?;
        if a.has("dry-run") {
            return Ok(json!({"ready":true,"dispatched":false}));
        }
        write(&app.path(id), &App::observation_identity(&s))?;
        fs::remove_file(path)?;
        if guard(app, id)? != *w {
            return err("stale_observation");
        }
        let mut click = click;
        click.v.insert("auto-pointer".into(), "true".into());
        app.end = Some(Instant::now() + Duration::from_secs(10));
        app.act(&click)?;
        return Ok(json!({"dispatched":true,"verify":"rescan","source":"ocr"}));
    }
    if rows.is_empty() {
        return err("no_web_text");
    }
    write(
        &path,
        &json!({"ocr":true,"stamp":s["observation_id"],"window":w,"keys":keys,"bounds":bounds,"digest":digest}),
    )?;
    Ok(json!({"source":"ocr","controls":rows,"observation_id":s["observation_id"]}))
}

pub(crate) fn run(a: &Args) -> R<V> {
    let main = PathBuf::from(a.req("main")?).canonicalize()?;
    let plugin = read(&main.join("plugin.json"))?;
    if plugin["name"] != "slidehand"
        || !host_version(plugin["version"].as_str().unwrap_or(""))
        || !main.join("cu.exe").is_file()
        || read(&main.join("package-files.json"))?["version"] != plugin["version"]
    {
        return err("incompatible_main");
    }
    if env::var_os("ACU_HOME").is_none() {
        env::set_var("ACU_HOME", main.join(".acu-state"))
    }
    let mut app = App::new()?;
    app.root = main;
    if !app.dir.is_dir() {
        return err("no_active_session");
    }
    let _lock = lock(&app.home.join("rust.lock"))?;
    app.check_pause(a)?;
    let session = read(&app.dir.join("session.json"))?;
    desktop_plan::check_permission(&session)?;
    if !session["mcp_owner"].is_null() {
        return err("session_in_use");
    }
    let id = a.hwnd()?;
    if matches!(a.op.as_str(), "invoke" | "click-text") {
        let mut step = a.clone();
        step.cmd = "invoke-button".into();
        app.before_step(&step, false)?;
    } else if a.op != "scan" {
        return err("invalid_operation");
    }
    let w = guard(&app, id)?;
    if a.op == "click-text" {
        return ocr(&mut app, a, id, &w);
    }
    let file = app.dir.join(format!("web-{id}.json"));
    if a.op == "scan" && file.exists() {
        fs::remove_file(file)?
    }
    let result = (|| -> R<V> {
        if app.cfg["uia_enabled"] == false {
            return err("uia_unavailable");
        }
        let (api, win) = root(id)?;
        let _providers = wake(id);
        for p in &_providers {
            unsafe {
                if let Ok(provider) = p.cast::<IServiceProvider>() {
                    let mut ptr = null_mut();
                    let iid = GUID::from_u128(0xe89f726e_c4f4_4c19_bb19_b647d7fa8478);
                    if (Interface::vtable(&provider).QueryService)(
                        provider.as_raw(),
                        &IAccessible::IID,
                        &iid,
                        &mut ptr,
                    )
                    .is_ok()
                        && !ptr.is_null()
                    {
                        drop(windows::core::IUnknown::from_raw(ptr));
                    }
                }
            }
        }
        let doc = match document(&api, &win) {
            Err(e) if a.op == "scan" && e.to_string() == "document_unavailable" => {
                let _ = unsafe { api.GetFocusedElement() };
                let mut retry = None;
                for _ in 0..5 {
                    ms(60);
                    if guard(&app, id)? != w {
                        return err("stale_observation");
                    }
                    match document(&api, &win) {
                        Ok(doc) => {
                            retry = Some(doc);
                            break;
                        }
                        Err(e) if e.to_string() == "document_unavailable" => (),
                        Err(e) => return Err(e),
                    }
                }
                retry.ok_or("document_unavailable")?
            }
            r => r?,
        };
        if a.op == "invoke" {
            invoke(&app, id, a, &api, &doc, &w)
        } else {
            scan(&app, id, &api, &doc, &w)
        }
    })();
    if a.op == "scan" && result.is_err() {
        if guard(&app, id)? != w {
            return err("stale_observation");
        }
        let mut report = ocr(&mut app, a, id, &w)?;
        if guard(&app, id)? != w {
            return err("stale_observation");
        }
        report["source"] = json!("ocr");
        report["reason"] = json!(result.unwrap_err().to_string());
        return Ok(report);
    }
    result
}

#[test]
fn requires_main() {
    assert!(!host_version("0.4.3"));
    assert!(host_version("0.4.4"));
    assert!(host_version("0.4.5"));
    assert!(host_version("0.4.10"));
    assert!(!host_version("0.4.4-dev"));
}
