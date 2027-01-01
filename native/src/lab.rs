use super::*;
use sha2::{Digest, Sha256};

fn version(s: &str) -> Option<[u32; 3]> {
    let parts = s
        .split('.')
        .map(|p| p.parse().ok())
        .collect::<Option<Vec<_>>>()?;
    parts.try_into().ok()
}
fn compatible(m: &V) -> bool {
    m["required_api"] == 1
        && version(m["min_host_version"].as_str().unwrap_or(""))
            .is_some_and(|v| v <= version(env!("CARGO_PKG_VERSION")).unwrap())
}
fn verified(app: &App) -> R<V> {
    let dir = app.root.join("lab");
    let m = read(&dir.join("manifest.json"))?;
    if !compatible(&m) {
        return err("lab_incompatible");
    }
    // Legacy add-ons shipped as replacements. Never let a manifest select the executable.
    let (exe, dll) = match m["version"].as_str() {
        Some("0.1.0") => (
            "DC2D605A59F0D8BA17BB2953847404495081A88EBB6388DB313F2F634555E66A",
            "3FC8F7A3AB13063A769D976ABD25C0460570968D33CC41F109B8EE0E471E61FA",
        ),
        Some("0.1.1") => (
            "8B2733798426C065816140548C71519452C313A44A5512CF6AC6B7888C2311C3",
            "010263F3E06DAFD4D9974BF0AA6BA61467154344E911B3FA9B09284A3E918E31",
        ),
        _ => return err("lab_unknown"),
    };
    for (file, hash) in [("cu.exe", exe), ("bin/desktop-input.dll", dll)] {
        if format!("{:X}", Sha256::digest(fs::read(dir.join(file))?)) != hash {
            return err("lab_integrity");
        }
    }
    Ok(m)
}
pub fn status(app: &App) -> V {
    if let Some(report) = engine::status(app) {return report;}
    if !app.root.join("lab/manifest.json").exists() {
        return V::Null;
    }
    match verified(app) {
        Ok(mut m) => {
            m["ready"] = json!(true);
            m
        }
        Err(e) => json!({"ready":false,"reason":e.to_string()}),
    }
}
pub fn requested(s: &Args) -> bool {
    matches!(
        s.cmd.as_str(),
        "invoke-button" | "expect-button" | "button-delta"
    ) || s.get("expect-ready").is_some()
}
pub fn batch(app: &App, steps: &[Args], rows: &[Vec<String>]) -> R<V> {
    if steps.iter().any(|s| {
        !matches!(
            s.cmd.as_str(),
            "invoke-button" | "expect-button" | "button-delta" | "snapshot" | "state"
        ) && !(s.cmd == "key" && s.get("expect-ready").is_some())
    }) {
        return err("split_lab_batch");
    }
    app.require()?;
    verified(app)?;
    // Share cancellation and observations, but not the host endpoint or the parent's lock.
    let home = app.home.join(format!("lab-call-{}", now()));
    fs::create_dir(&home)?;
    let link = home.join("rust-session");
    let result = (|| -> R<V> {
        junction::create(app.dir.canonicalize()?, &link)?;
        write(&home.join("config.json"), &app.cfg)?;
        app.require()?;
        let out = Command::new(app.root.join("lab/cu.exe"))
            .env("ACU_HOME", &home)
            .args(["batch", "--steps", &serde_json::to_string(rows)?])
            .creation_flags(CREATE_NO_WINDOW)
            .output()?;
        app.require()?;
        Ok(serde_json::from_slice(&out.stdout)?)
    })();
    let _ = junction::delete(&link);
    for name in ["config.json", "rust.lock"] {
        let _ = fs::remove_file(home.join(name));
    }
    let _ = fs::remove_dir(home);
    result
}

#[test]
fn version_gate() {
    let mut m = json!({"min_host_version":"0.4.3","required_api":1});
    assert!(compatible(&m));
    m["required_api"] = json!(2);
    assert!(!compatible(&m));
    assert!(version("0.4.12") > version("0.4.4"));
    assert!(version("bad").is_none());
}
