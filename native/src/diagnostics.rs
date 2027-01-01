use super::*;
use std::io::Write;
const LIMIT: u64 = 1024 * 1024;

fn save(path: &Path, line: &[u8]) -> std::io::Result<()> {
    if path
        .metadata()
        .is_ok_and(|m| m.len() + line.len() as u64 > LIMIT)
    {
        fs::rename(path, path.with_extension("previous.jsonl"))?;
    }
    fs::OpenOptions::new()
        .create(true)
        .append(true)
        .open(path)?
        .write_all(line)
}

fn record(stage: &'static str, start: Instant, code: &str, os: Option<i32>) {
    let Some(base) = env::var_os("ACU_HOME").map(PathBuf::from).or_else(|| {
        let root = env::args_os()
            .skip_while(|s| s != "--main")
            .nth(1)
            .map(PathBuf::from)
            .or_else(|| env::current_exe().ok()?.parent().map(Path::to_path_buf))?;
        Some(root.join(".acu-state"))
    }) else {
        return;
    };
    let dir = base.join("diagnostics");
    let code = if code.len() <= 48 && code.bytes().all(|b| b.is_ascii_lowercase() || b == b'_') {
        code
    } else {
        "runtime_error"
    };
    let mut line=json!({"ts_ms":SystemTime::now().duration_since(UNIX_EPOCH).unwrap_or_default().as_millis(),
        "pid":std::process::id(),"stage":stage,"ms":start.elapsed().as_millis(),"code":code,"win32":os}).to_string();
    line.push('\n');
    if let Err(e) = fs::create_dir_all(&dir).and_then(|_| save(&dir.join("lab.jsonl"), line.as_bytes())) {
        let _ = writeln!(std::io::stderr(), "diagnostics_write_failed {:?} {}",e.raw_os_error(),line.trim());
    }
}

fn run<T>(stage: &'static str, op: impl FnOnce() -> R<T>, code: impl FnOnce(&T) -> &str) -> R<T> {
    if env::var_os("SLIDEHAND_DIAGNOSTICS").as_deref() != Some(std::ffi::OsStr::new("1")) {
        return op();
    }
    let start = Instant::now();
    let result = op();
    match &result {
        Ok(v) => record(stage, start, code(v), None),
        Err(e) => {
            let os = e
                .downcast_ref::<std::io::Error>()
                .and_then(|e| e.raw_os_error());
            let v = error(&**e);
            record(
                stage,
                start,
                v["error"]["code"].as_str().unwrap_or("runtime_error"),
                os,
            );
        }
    }
    result
}

pub fn trace<T>(stage: &'static str, op: impl FnOnce() -> R<T>) -> R<T> {
    run(stage, op, |_| "ok")
}
pub fn reply(stage: &'static str, op: impl FnOnce() -> R<V>) -> R<V> {
    run(stage, op, |v| v["error"]["code"].as_str().unwrap_or("ok"))
}

#[test]
fn rotates_at_limit() {
    let p = PathBuf::from(env!("CARGO_MANIFEST_DIR"))
        .join("target")
        .join(format!(
            "slidehand-diag-{}-{}.jsonl",
            std::process::id(),
            now()
        ));
    fs::File::create_new(&p).unwrap().set_len(LIMIT).unwrap();
    save(&p, b"{}\n").unwrap();
    assert_eq!(fs::read(&p).unwrap(), b"{}\n");
    fs::remove_file(&p).unwrap();
    fs::remove_file(p.with_extension("previous.jsonl")).unwrap();
}
