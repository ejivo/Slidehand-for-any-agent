use super::*;
use windows_sys::Win32::UI::Accessibility::{SetWinEventHook, UnhookWinEvent, HWINEVENTHOOK};
use windows_sys::Win32::{Graphics::Gdi::*, System::StationsAndDesktops::*};
thread_local! {static DIRTY:std::cell::Cell<bool>=const{std::cell::Cell::new(false)};}
pub struct ChangeWatch(HWINEVENTHOOK);
impl ChangeWatch {
    pub fn new(pid: u32) -> Self {
        unsafe extern "system" fn notify(
            _: HWINEVENTHOOK,
            event: u32,
            _: HWND,
            _: i32,
            _: i32,
            _: u32,
            _: u32,
        ) {
            if matches!(
                event,
                EVENT_OBJECT_SHOW
                    | EVENT_OBJECT_HIDE
                    | EVENT_OBJECT_NAMECHANGE
                    | EVENT_OBJECT_VALUECHANGE
                    | EVENT_OBJECT_STATECHANGE
                    | EVENT_OBJECT_REORDER
            ) {
                DIRTY.with(|v| v.set(true));
            }
        }
        DIRTY.with(|v| v.set(false));
        Self(if pid == 0 {
            null_mut()
        } else {
            unsafe {
                SetWinEventHook(
                    EVENT_OBJECT_SHOW,
                    EVENT_OBJECT_VALUECHANGE,
                    null_mut(),
                    Some(notify),
                    pid,
                    0,
                    WINEVENT_OUTOFCONTEXT,
                )
            }
        })
    }
    pub fn wait(&self, limit: Duration) {
        let until = Instant::now() + limit.min(Duration::from_millis(100));
        while Instant::now() < until {
            let remain = until.saturating_duration_since(Instant::now()).as_millis() as u32;
            if remain == 0 {
                break;
            }
            if self.0.is_null() {
                ms(remain.into());
                break;
            }
            unsafe {
                let mut msg = MSG::default();
                for _ in 0..32 {
                    if PeekMessageW(&mut msg, null_mut(), 0, 0, PM_REMOVE) == 0 {
                        break;
                    }
                    DispatchMessageW(&msg);
                }
                if DIRTY.with(|v| v.replace(false)) {
                    ms(remain.min(16).into());
                    break;
                }
                if MsgWaitForMultipleObjectsEx(0, null(), remain, QS_ALLINPUT, MWMO_INPUTAVAILABLE)
                    != WAIT_OBJECT_0
                {
                    break;
                }
            }
        }
    }
}
impl Drop for ChangeWatch {
    fn drop(&mut self) {
        if !self.0.is_null() {
            unsafe {
                UnhookWinEvent(self.0);
            }
        }
    }
}
pub fn unlocked() -> bool {
    unsafe {
        let h = OpenInputDesktop(0, 0, DESKTOP_READOBJECTS);
        if h.is_null() {
            return false;
        }
        let mut name = [0u16; 64];
        let mut size = 0;
        let ok = GetUserObjectInformationW(h, UOI_NAME, name.as_mut_ptr().cast(), 128, &mut size);
        CloseDesktop(h);
        ok != 0 && string(&name).eq_ignore_ascii_case("default")
    }
}
pub fn fg() -> usize {
    unsafe { GetForegroundWindow() as usize }
}
fn wait_for_foreground(id: usize, timeout: Duration) -> bool {
    let start = Instant::now();
    while fg() != id {
        if start.elapsed() >= timeout {
            return false;
        }
        ms(8);
    }
    true
}
pub fn activate(app: &App, id: usize) -> R<&'static str> {
    unsafe {
        let h = id as HWND;
        let mut pid = 0;
        let thread = GetWindowThreadProcessId(h, &mut pid);
        if thread == 0 || IsWindowVisible(h) == 0 || GetAncestor(h, GA_ROOT) != h {
            return err("invalid_window");
        }
        let guard = || -> R<()> {
            app.require()?;
            let mut actual = 0;
            if GetWindowThreadProcessId(h, &mut actual) != thread
                || actual != pid
                || IsWindowVisible(h) == 0
            {
                return err("stale_observation");
            }
            if IsWindowEnabled(h) == 0 || IsHungAppWindow(h) != 0 {
                return err("activation_failed");
            }
            Ok(())
        };
        guard()?;
        if fg() == id && IsIconic(h) == 0 {
            return Ok("foreground");
        }
        if IsIconic(h) != 0 {
            ShowWindowAsync(h, SW_RESTORE);
            let start = Instant::now();
            while IsIconic(h) != 0 && start.elapsed() < Duration::from_millis(350) {
                ms(10);
            }
            guard()?;
        }
        let mut method = "win32";
        if fg() != id {
            SetForegroundWindow(h);
            if !wait_for_foreground(id, Duration::from_millis(60)) {
                guard()?;
                method = "attached";
                let mut msg = MSG::default();
                PeekMessageW(&mut msg, null_mut(), 0, 0, PM_NOREMOVE);
                let tid = GetCurrentThreadId();
                let mut attached = Vec::new();
                for window in [GetForegroundWindow(), h] {
                    let other = GetWindowThreadProcessId(window, null_mut());
                    if other != 0
                        && other != tid
                        && !attached.contains(&other)
                        && AttachThreadInput(tid, other, 1) != 0
                    {
                        attached.push(other);
                    }
                }
                BringWindowToTop(h);
                SetForegroundWindow(h);
                wait_for_foreground(id, Duration::from_millis(80));
                for t in attached {
                    AttachThreadInput(tid, t, 0);
                }
            }
        }
        if fg() != id {
            return err("activation_failed");
        }
        guard()?;
        Ok(method)
    }
}
pub fn input_diagnostics(id:usize)->R<V>{
    use windows_sys::Win32::Security::*;
    use std::os::windows::io::{OwnedHandle,FromRawHandle,AsRawHandle};
    fn level(pid:u32)->Option<(u32,bool)>{
        unsafe{
            let h=OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION,0,pid);
            if h.is_null(){return None}
            let process=OwnedHandle::from_raw_handle(h);
            let mut token=null_mut();
            if OpenProcessToken(process.as_raw_handle(),TOKEN_QUERY,&mut token)==0{return None}
            let handle=OwnedHandle::from_raw_handle(token);
            let mut data=[0usize;32];
            let mut size=0;
            if GetTokenInformation(handle.as_raw_handle(),TokenIntegrityLevel,data.as_mut_ptr().cast(),std::mem::size_of_val(&data) as u32,&mut size)==0{return None}
            let sid=(*(data.as_ptr() as *const TOKEN_MANDATORY_LABEL)).Label.Sid;
            if IsValidSid(sid)==0{return None}
            let index=(*GetSidSubAuthorityCount(sid)).checked_sub(1)?;
            let rid=*GetSidSubAuthority(sid,index as u32);
            let mut ui=0u32;
            if GetTokenInformation(token,TokenUIAccess,(&mut ui as *mut u32).cast(),4,&mut size)==0{return None}
            Some((rid,ui!=0))
        }
    }
    let target=info(id)?;
    let src=level(std::process::id());
    let dst=level(target["pid"].as_u64().ok_or("invalid_window")? as u32);
    let mut pos=POINT::default();
    let mut physical=POINT::default();
    let mut clip=RECT::default();
    let cursor=unsafe{(GetCursorPos(&mut pos)!=0).then_some([pos.x,pos.y])};
    let device=unsafe{(GetPhysicalCursorPos(&mut physical)!=0).then_some([physical.x,physical.y])};
    let limits=unsafe{(GetClipCursor(&mut clip)!=0).then_some([clip.left,clip.top,clip.right,clip.bottom])};
    Ok(json!({"cursor":cursor,"physical":device,"clip":limits,"desktop":bounds(),"class":target["class_name"],"input_integrity":src.map(|s|s.0),"target_integrity":dst.map(|s|s.0),"ui_access":src.map(|s|s.1),"higher_target":src.zip(dst).map(|(a,b)|a.0<b.0 && !a.1)}))
}
pub fn info(id: usize) -> R<V> {
    unsafe {
        let h = id as HWND;
        let mut r = RECT::default();
        let mut pid = 0;
        if IsWindowVisible(h) == 0
            || GetWindowRect(h, &mut r) == 0
            || GetWindowThreadProcessId(h, &mut pid) == 0
        {
            return err("invalid_window");
        }
        let mut text = [0u16; 1024];
        GetWindowTextW(h, text.as_mut_ptr(), 1024);
        let mut class = [0u16; 256];
        GetClassNameW(h, class.as_mut_ptr(), 256);
        let mut path = [0u16; 1024];
        let mut size = 1024;
        let proc = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, 0, pid);
        if !proc.is_null() {
            QueryFullProcessImageNameW(proc, 0, path.as_mut_ptr(), &mut size);
            CloseHandle(proc);
        }
        let class = string(&class);
        if class == "AgentComputerUseOverlay" {
            return err("invalid_window");
        }
        Ok(
            json!({"id":id,"pid":pid,"title":string(&text),"exe":string(&path),"class_name":class,"foreground":fg()==id,"visible":true,"minimized":IsIconic(h)!=0,"rect":[r.left,r.top,r.right-r.left,r.bottom-r.top]}),
        )
    }
}
pub fn is_settings(window: &V, id: usize) -> bool {
    fn is_settings_process(window: &V) -> bool {
        window["exe"]
            .as_str()
            .and_then(|exe| Path::new(exe).file_name())
            .is_some_and(|name| name.eq_ignore_ascii_case("SystemSettings.exe"))
    }

    if is_settings_process(window) {
        return true;
    }
    if window["class_name"] != "ApplicationFrameWindow" {
        return false;
    }
    unsafe extern "system" fn find_settings(child: HWND, data: LPARAM) -> i32 {
        if info(child as usize).is_ok_and(|window| is_settings_process(&window)) {
            unsafe { *(data as *mut bool) = true };
            return 0;
        }
        1
    }
    let mut found = false;
    unsafe {
        EnumChildWindows(
            id as HWND,
            Some(find_settings),
            (&mut found as *mut bool) as LPARAM,
        );
    }
    found
}
pub fn list(apps: bool) -> R<V> {
    unsafe extern "system" fn enumerate(h: HWND, d: LPARAM) -> i32 {
        if let Ok(w) = info(h as usize) {
            if w["title"] != "" {
                (*(d as *mut Vec<V>)).push(w)
            }
        }
        1
    }
    let mut rows: Vec<V> = vec![];
    unsafe {
        EnumWindows(Some(enumerate), (&mut rows as *mut Vec<V>) as isize);
    }
    if !apps {
        return Ok(json!({"windows":rows}));
    }
    let mut map = HashMap::new();
    for w in rows {
        let e = map
            .entry(w["pid"].as_u64().unwrap())
            .or_insert_with(|| json!({"pid":w["pid"],"exe":w["exe"],"windows":[]}));
        e["windows"].as_array_mut().unwrap().push(w);
    }
    Ok(json!({"apps":map.into_values().collect::<Vec<_>>()}))
}
pub fn bounds() -> [i32; 4] {
    unsafe {
        [
            GetSystemMetrics(SM_XVIRTUALSCREEN),
            GetSystemMetrics(SM_YVIRTUALSCREEN),
            GetSystemMetrics(SM_CXVIRTUALSCREEN),
            GetSystemMetrics(SM_CYVIRTUALSCREEN),
        ]
    }
}
pub(super) fn bitmap(w: i32, h: i32, draw: impl FnOnce(HDC, HDC) -> bool) -> R<Vec<u8>> {
    if w <= 0 || h <= 0 || w as i64 * h as i64 > 64_000_000 {
        return err("invalid_dimensions");
    }
    unsafe {
        let screen = GetDC(null_mut());
        if screen.is_null() {
            return err("capture_failed");
        }
        let dc = CreateCompatibleDC(screen);
        let mut b = BITMAPINFO::default();
        b.bmiHeader = BITMAPINFOHEADER {
            biSize: 40,
            biWidth: w,
            biHeight: -h,
            biPlanes: 1,
            biBitCount: 32,
            ..Default::default()
        };
        let mut ptr = null_mut();
        let dib = CreateDIBSection(screen, &b, DIB_RGB_COLORS, &mut ptr, null_mut(), 0);
        let result = if !dc.is_null() && !dib.is_null() && !ptr.is_null() {
            let old = SelectObject(dc, dib);
            let ok = draw(dc, screen);
            GdiFlush();
            SelectObject(dc, old);
            if ok {
                Ok(std::slice::from_raw_parts(ptr.cast::<u8>(), (w * h * 4) as usize).to_vec())
            } else {
                err("capture_failed")
            }
        } else {
            err("capture_failed")
        };
        DeleteObject(dib);
        DeleteDC(dc);
        ReleaseDC(null_mut(), screen);
        result
    }
}
pub fn capture_rect(win: &V) -> R<[i32; 4]> {
    let [x, y, w, h]: [i32; 4] = serde_json::from_value(win["rect"].clone())?;
    let [l, t, sw, sh] = bounds();
    let left = x.max(l);
    let top = y.max(t);
    let width = (x + w).min(l + sw) - left;
    let height = (y + h).min(t + sh) - top;
    Ok([left, top, width, height])
}
pub fn capture(win: &V) -> R<(i32, i32, image::RgbaImage)> {
    let [left, top, width, height] = capture_rect(win)?;
    let mut pixels = bitmap(width, height, |dc, s| unsafe {
        BitBlt(dc, 0, 0, width, height, s, left, top, SRCCOPY | CAPTUREBLT) != 0
    })?;
    for p in pixels.chunks_exact_mut(4) {
        p.swap(0, 2);
        p[3] = 255
    }
    Ok((
        left,
        top,
        image::RgbaImage::from_raw(width as u32, height as u32, pixels).unwrap(),
    ))
}
fn layer(
    dir: &Path,
    c: &mut Command,
    name: &str,
    x: i32,
    y: i32,
    w: i32,
    h: i32,
    data: &[u8],
) -> R<()> {
    use std::io::Write;
    let path = dir.join(format!("{name}.raw"));
    let mut f = fs::File::create(&path)?;
    f.write_all(b"ACUI")?;
    f.write_all(&w.to_le_bytes())?;
    f.write_all(&h.to_le_bytes())?;
    f.write_all(data)?;
    c.arg(format!("--{name}-raw")).arg(path).args([
        format!("--{name}-x"),
        x.to_string(),
        format!("--{name}-y"),
        y.to_string(),
    ]);
    Ok(())
}
pub fn layers(app: &App, a: &Args, c: &mut Command) -> R<()> {
    let cfg = &app.cfg;
    if cfg["capture_overlay"] == true {
        c.args(["--include-in-capture", "yes"]);
    }
    let (l, t) = (0, 0);
    let (sw, sh) = unsafe { (GetSystemMetrics(SM_CXSCREEN), GetSystemMetrics(SM_CYSCREEN)) };
    let dpi = unsafe { windows_sys::Win32::UI::HiDpi::GetDpiForSystem() } as f32 / 96.;
    let depth = (24. * dpi).round().max(1.) as i32;
    let rgb = u32::from_str_radix(
        cfg["accent_color"]
            .as_str()
            .unwrap_or("")
            .trim_start_matches('#'),
        16,
    )
    .unwrap_or(0x339cff)
    .to_le_bytes();
    let name = a
        .get("agent-name")
        .or(cfg["agent_name"].as_str())
        .unwrap_or("Agent");
    let title = cfg["title_template"]
        .as_str()
        .unwrap_or("{name}")
        .replace("{name}", name);
    let (w, h, data) = crate::banner::render(
        &title,
        cfg["cancel_text"].as_str().unwrap_or("Esc"),
        rgb,
        dpi,
        sw,
    )?;
    layer(
        &app.dir,
        c,
        "banner",
        (sw - w) / 2,
        (-4. * dpi).round() as i32,
        w,
        h,
        &data,
    )?;
    if cfg["edge_glow"] != false && sw > 0 && sh > 0 && sw as i64 * sh as i64 <= 64_000_000 {
        let gain = cfg["edge_glow_opacity"]
            .as_f64()
            .unwrap_or(0.55)
            .clamp(0., 1.);
        let mut pixels = vec![0u8; (sw * sh * 4) as usize];
        for y in 0..sh {
            let dy = y.min(sh - y - 1);
            for x in 0..sw {
                let d = dy.min(x).min(sw - x - 1);
                if d >= depth {
                    continue;
                }
                let alpha = ((depth - d).pow(2) as f64 * 255. * gain / depth.pow(2) as f64) as u16;
                let offset = ((y * sw + x) * 4) as usize;
                for j in 0..3 {
                    pixels[offset + j] = (rgb[j] as u16 * alpha / 255) as u8
                }
                pixels[offset + 3] = alpha as u8;
            }
        }
        layer(&app.dir, c, "glow", l, t, sw, sh, &pixels)?;
    }
    if cfg["permission"] != "low" && cfg["replace_system_cursor"] == true {
        let p = cfg["cursor_icon"]
            .as_str()
            .map(PathBuf::from)
            .unwrap_or_else(|| app.root.join("assets/default-cursor.png"));
        let mut img = image::open(p)?
            .resize(
                (30. * dpi).round() as u32,
                (30. * dpi).round() as u32,
                image::imageops::FilterType::Lanczos3,
            )
            .to_rgba8();
        image::imageops::flip_vertical_in_place(&mut img);
        let (w, h) = img.dimensions();
        let mask = ((w + 31) / 32 * 4 * h) as usize;
        let mut data = vec![0, 0, 2, 0, 1, 0, w as u8, h as u8, 0, 0, 0, 0, 0, 0];
        for n in [
            40 + w * h * 4 + mask as u32,
            22,
            40,
            w,
            h * 2,
            0x200001,
            0,
            w * h * 4,
            0,
            0,
            0,
            0,
        ] {
            data.extend(n.to_le_bytes())
        }
        for pixel in img.pixels() {
            data.extend([pixel[2], pixel[1], pixel[0], pixel[3]])
        }
        data.resize(data.len() + mask, 0);
        let path = app.dir.join("cursor.cur");
        fs::write(&path, data)?;
        c.arg("--cursor-file").arg(path);
    }
    Ok(())
}
