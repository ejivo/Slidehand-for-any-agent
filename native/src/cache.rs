use super::*;
pub const LIMIT: u64 = 1_200_000_000;
fn managed(p: &Path) -> bool {
    matches!(p.extension().and_then(|s| s.to_str()), Some("png" | "json"))
        && p.file_stem()
            .and_then(|s| s.to_str())
            .and_then(|s| {
                s.strip_prefix("window-")
                    .or_else(|| s.strip_prefix("preview-").filter(|_| p.extension().is_some_and(|e| e == "png")))
                    .or_else(|| s.strip_prefix("delta-"))
            })
            .is_some_and(|id| {
                let digits = |s: &str| !s.is_empty() && s.bytes().all(|c| c.is_ascii_digit());
                digits(id)
                    || (p
                        .file_stem()
                        .unwrap()
                        .to_string_lossy()
                        .starts_with("delta-")
                        && id.split_once('-').is_some_and(|(win, page)| {
                            digits(win)
                                && page.len() == 32
                                && page.bytes().all(|c| c.is_ascii_hexdigit())
                        }))
            })
}
// Never carry a reservation across rust.lock acquisitions. Count rewrites
// conservatively until a full scan is needed near the limit.
thread_local! { static FREE: std::cell::Cell<Option<u64>> = const {std::cell::Cell::new(None)}; }
pub fn reset() {
    FREE.set(None);
}
pub fn trim(dir: &Path, target: &Path, bytes: u64) -> R<()> {
    if let Some(left) = FREE.take().and_then(|n| n.checked_sub(bytes)) {
        FREE.set(Some(left));
        return Ok(());
    }
    let previous = target.metadata().map(|m| m.len()).unwrap_or(0);
    let used = scan(dir, target, bytes)?;
    FREE.set(Some(
        LIMIT
            .saturating_sub(used)
            .saturating_sub(previous.saturating_sub(bytes)),
    ));
    Ok(())
}
fn scan(dir: &Path, target: &Path, bytes: u64) -> R<u64> {
    if bytes > LIMIT {
        return err("snapshot_limit");
    }
    let mut retained = vec![];
    let mut total = bytes;
    let current_image = target
        .file_stem()
        .and_then(|s| s.to_str())
        .and_then(|s| s.split_once('-'))
        .map(|(_, id)| dir.join(format!("window-{}.png", id.split('-').next().unwrap())));
    for entry in fs::read_dir(dir)? {
        let e = entry?;
        let file = e.path();
        if file == target || !managed(&file) || !e.file_type()?.is_file() {
            continue;
        }
        let info = e.metadata()?;
        total += info.len();
        if current_image
            .as_ref()
            .is_none_or(|image| image.file_stem() != file.file_stem())
        {
            retained.push((info.modified()?, file, info.len()))
        }
    }
    if total <= LIMIT {
        return Ok(total);
    }
    retained.sort();
    for (_, path, n) in retained {
        if total <= LIMIT {
            break;
        }
        match fs::remove_file(path) {
            Ok(()) => total -= n,
            Err(e) if e.kind() == std::io::ErrorKind::NotFound => total -= n,
            Err(_) => continue,
        }
    }
    if total > LIMIT {
        return err("cache_busy");
    }
    Ok(total)
}
#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn reservations_are_scoped_to_one_lock() {
        reset();
        FREE.set(Some(100));
        let dir = Path::new("unused-test-dir");
        trim(dir, &dir.join("window-1.png"), 40).unwrap();
        assert_eq!(FREE.get(), Some(60));
        reset();
        assert_eq!(FREE.get(), None);
    }
    #[test]
    fn managed_names() {
        for name in [
            "session.json",
            "stop",
            "observation-123.json",
            "saved.png",
            "0123456789abcdef0123456789abcdef.sqlite3",
            "window-.png",
            "window-a.json",
        ] {
            assert!(!managed(Path::new(name)))
        }
        for name in [
            "window-123.json",
            "window-456.png",
            "preview-456.png",
            "delta-4-0123456789abcdef0123456789abcdef.json",
        ] {
            assert!(managed(Path::new(name)))
        }
    }
    #[test]
    fn preserve_current_snapshot() -> R<()> {
        let base = PathBuf::from(env!("CARGO_MANIFEST_DIR"))
            .join("target")
            .join(format!("acu-reuse-{}", now()));
        fs::create_dir(&base)?;
        let current = base.join("window-4.png");
        let other = base.join("window-5.png");
        fs::write(&current, b"abc")?;
        let metadata = base.join("window-4.json");
        fs::write(&metadata, b"{}")?;
        fs::write(&other, b"xyz")?;
        trim(&base, &base.join("delta-4.json"), LIMIT - 5)?;
        assert!(current.exists() && metadata.exists() && !other.exists());
        fs::remove_file(metadata)?;
        fs::remove_file(current)?;
        fs::remove_dir(base)?;
        Ok(())
    }
    #[test]
    fn budget() -> R<()> {
        let base = PathBuf::from(env!("CARGO_MANIFEST_DIR"))
            .join("target")
            .join(format!("acu-cache-{}", now()));
        fs::create_dir(&base)?;
        let target = base.join("window-9.png");
        let old = base.join("window-1.json");
        let user = base.join("saved.png");
        fs::write(&old, b"123")?;
        fs::write(&user, b"x")?;
        fs::write(&target, b"abc")?;
        assert!(trim(&base, &target, LIMIT + 1).is_err());
        trim(&base, &target, LIMIT - 3)?;
        assert!(old.exists());
        trim(&base, &target, LIMIT - 2)?;
        assert!(!old.exists() && user.exists() && target.exists());
        fs::remove_file(user)?;
        fs::remove_file(target)?;
        fs::remove_dir(base)?;
        Ok(())
    }
}
