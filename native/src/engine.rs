use super::*;
use sha2::{Digest, Sha256};
use std::{os::windows::fs::OpenOptionsExt, sync::OnceLock};
use windows_sys::Win32::System::LibraryLoader::*;

// A custom build can pin one specific binary instead of the bundled release set.
const TRUSTED_ENGINES: &[&str] = &[
    // DLL shipped in the public lab-v0.2.3 archive.
    "082E47B162575BD9DBF4EA671CBD2D28920B6473C0A733E1E284D486B7C15B91",
    "21AFA6526D057F0FAD9BE7AA8A2D22EEB6BC256ABA6910FC3168D904ED86013E",
    "47E1E07830668BA31C43867D8B2F86D7D5B6D386F6664DCE8E1B51F3B93797DE",
];
fn trusted_engine(digest: &str) -> bool {
    match option_env!("SLIDEHAND_LAB_BUILD_SHA256") {
        Some(value) => digest == value,
        None => TRUSTED_ENGINES.contains(&digest),
    }
}
type Entry = unsafe extern "C" fn(
    *const u8,
    usize,
    usize,
    extern "C" fn(usize) -> bool,
    extern "C" fn(usize, *const u8, usize),
) -> i32;
static ENGINE: OnceLock<Option<Entry>> = OnceLock::new();
fn file(app: &App) -> PathBuf {
    app.root.join("lab/slidehand_lab.dll")
}

fn load(app: &App) -> Option<Entry> {
    let path = file(app).canonicalize().ok()?;
    if !path.starts_with(app.root.canonicalize().ok()?) {
        return None;
    }
    // Disallow replacement between the digest check and Windows loading the image.
    let mut f = fs::OpenOptions::new()
        .read(true)
        .share_mode(1)
        .open(&path)
        .ok()?;
    let mut digest = Sha256::new();
    std::io::copy(&mut f, &mut digest).ok()?;
    if !trusted_engine(&format!("{:X}", digest.finalize())) {
        return None;
    }
    let name = wide(path.to_str()?);
    unsafe {
        let module = LoadLibraryExW(name.as_ptr(), null_mut(), LOAD_LIBRARY_SEARCH_SYSTEM32);
        if module.is_null() {
            return None;
        }
        let entry = GetProcAddress(module, c"slidehand_execute_v1".as_ptr().cast())?;
        // Keep the verified module resident for the lifetime of this process.
        Some(std::mem::transmute::<
            unsafe extern "system" fn() -> isize,
            Entry,
        >(entry))
    }
}

pub fn get(app: &App) -> Option<Entry> {
    *ENGINE.get_or_init(|| load(app))
}
pub fn status(app: &App) -> Option<V> {
    if !file(app).is_file() {
        return None;
    }
    Some(if get(app).is_some() {
        json!({"ready":true,"executor":"lab","api":1})
    } else {
        json!({"ready":false,"executor":"main","reason":"lab_unverified_or_unavailable"})
    })
}

struct Exchange<'a> {
    app: &'a App,
    reply: Option<V>,
    duplicate: bool,
}
extern "C" fn check(ctx: usize) -> bool {
    let x = unsafe { &*(ctx as *const Exchange) };
    x.app.require().is_ok()
}
extern "C" fn emit(ctx: usize, ptr: *const u8, n: usize) {
    let x = unsafe { &mut *(ctx as *mut Exchange) };
    if x.reply.is_some() || n > 32 * 1024 * 1024 {
        x.duplicate = true;
        return;
    }
    x.reply = serde_json::from_slice(unsafe { std::slice::from_raw_parts(ptr, n) }).ok();
}

fn decode(status: i32, reply: Option<V>, duplicate: bool) -> R<Option<V>> {
    if duplicate {
        return err("outcome_unknown");
    }
    match (status, reply) {
        (0, None) => Ok(None),
        (1, Some(mut v)) if v["result"].is_object() && v.get("error").is_none() => {
            let mut result = v["result"].take();
            result["executor"] = json!("lab");
            Ok(Some(result))
        }
        (1, Some(v)) if v["ok"] == false => {
            err(v["error"]["code"].as_str().unwrap_or("outcome_unknown"))
        }
        _ => err("outcome_unknown"),
    }
}

pub fn dispatch(app: &App, a: &Args, entry: Entry) -> R<Option<V>> {
    let data = serde_json::to_vec(&json!({"cmd":a.cmd,"op":a.op,"options":a.v,"list":a.list,
        "editor":app.continuing_editor,"batch":app.end.is_some()}))?;
    let mut ctx = Exchange {
        app,
        reply: None,
        duplicate: false,
    };
    // Synchronous ABI: callbacks cannot outlive this stack frame or the main rust.lock.
    let status = unsafe {
        entry(
            data.as_ptr(),
            data.len(),
            (&mut ctx as *mut Exchange) as usize,
            check,
            emit,
        )
    };
    app.require()?;
    decode(status, ctx.reply, ctx.duplicate)
}

#[test]
fn competing_executor_is_busy() {
    let dir = PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("target").join(format!("lock-{}",now()));
    fs::create_dir(&dir).unwrap();
    let path = dir.join("rust.lock");
    let owner = lock(&path).unwrap();
    std::thread::scope(|scope| {
        let other=scope.spawn(||lock(&path).unwrap_err().to_string());
        assert_eq!(other.join().unwrap(),"busy");
    });
    drop(owner);
    drop(lock(&path).unwrap());
    fs::remove_file(path).unwrap();
    fs::remove_dir(dir).unwrap();
}

#[test]
fn only_clean_decline_can_fall_back() {
    assert!(decode(0, None, false).unwrap().is_none());
    for (status, reply, dup) in [
        (0, Some(json!({})), false),
        (1, None, false),
        (-1, None, false),
        (1, Some(json!({"result":{}})), true),
        (
            1,
            Some(json!({"ok":false,"error":{"code":"input_blocked"}})),
            false,
        ),
    ] {
        assert!(decode(status, reply, dup).is_err());
    }
    assert_eq!(
        decode(1, Some(json!({"result":{"action":"click"}})), false)
            .unwrap()
            .unwrap()["executor"],
        "lab"
    );
}
