use super::*;
use rusqlite::{params, Connection, OptionalExtension};
use sha2::{Digest, Sha256};

pub const LIMIT: u64 = 800_000_000;

fn fingerprint(data: &str) -> String {
    format!("{:x}", Sha256::digest(data.as_bytes()))[..32].to_owned()
}

// Only fingerprints survive a session. Never persist values, titles,
// screenshot paths, coordinates or raw OCR text.
pub(super) fn summary(state: &V) -> Option<(String, String, String)> {
    let exe = state["window"]["exe"].as_str()?.to_lowercase();
    if exe.is_empty()
        || state["uia"]["truncated"] == true
        || state["uia"]["filtered"] == true
        || state["vision"]["partial"] == true
    {
        return None;
    }
    let app = fingerprint(&exe);
    let mut anchors = vec![];
    for n in state["uia"]["elements"].as_array().into_iter().flatten() {
        if n["is_password"] == true || n["offscreen"] == true {
            continue;
        }
        let role = n["control_type"].as_str().unwrap_or("");
        if !matches!(
            role,
            "Button" | "CheckBox" | "RadioButton" | "MenuItem" | "TabItem" | "ComboBox" | "Edit"
        ) {
            continue;
        }
        let name = if role == "Edit" {
            ""
        } else {
            n["name"].as_str().unwrap_or("")
        };
        if !name.is_empty() || role == "Edit" {
            anchors.push((role, fingerprint(&format!("{app}:{name}"))));
        }
    }
    if anchors.is_empty() {
        for n in state["vision"]["buttons"].as_array().into_iter().flatten() {
            if n["low_contrast"] == true || n["source"] == "conflict" {
                continue;
            }
            if let Some(name) = n["text"].as_str().filter(|n| !n.is_empty()) {
                anchors.push(("OCR", fingerprint(&format!("{app}:{name}"))));
            }
        }
    }
    if anchors.is_empty() || anchors.len() > 400 || anchors.iter().all(|a| a.0 == "Edit") {
        return None;
    }
    let shape = serde_json::to_string(&anchors).ok()?;
    let page = fingerprint(&format!(
        "1:{app}:{}:{shape}",
        state["window"]["class_name"]
    ));
    Some((app, page, shape))
}

fn app_key(win: &V) -> Option<String> {
    Some(fingerprint(&win["exe"].as_str().filter(|s| !s.is_empty())?.to_lowercase()))
}

pub(super) fn visual(win: &V, frame: &image::RgbaImage) -> Option<(String, String, String)> {
    let key = app_key(win)?;
    let (w, h) = frame.dimensions();
    if w < 64 || h < 40 {
        return None;
    }
    let mut samples = Vec::with_capacity(640);
    for y in 0..20 {
        for x in 0..32 {
            let p = frame.get_pixel((2*x+1)*w/64, (2*y+1)*h/40);
            samples.push((p[0] & 224) | ((p[1] >> 3) & 28) | (p[2] >> 6));
        }
    }
    if samples.iter().all(|v| *v == samples[0]) {
        return None;
    }
    let page = fingerprint(&format!("visual1:{key}:{}:{w}:{h}:{:x}", win["class_name"], Sha256::digest(samples)));
    Some((key, page, "visual1".into()))
}

pub(super) fn region(spec: &str, w: u32, h: u32) -> R<[u32; 4]> {
    let fields: Vec<_> = spec.split(',').take(5).map(str::parse::<u32>)
        .collect::<Result<_, _>>().map_err(|_| "invalid_region")?;
    let [x, y, rw, rh]: [u32; 4] = fields.try_into().map_err(|_| "invalid_region")?;
    if rw < 12 || rh < 8 || rw > w || rh > h || x > w - rw || y > h - rh {
        return err("invalid_region");
    }
    Ok([x, y, rw, rh])
}

pub(super) fn button(win: &V, frame: &image::RgbaImage, spec: &str) -> R<(String, String, String)> {
    let (w, h) = frame.dimensions();
    let [x, y, rw, rh] = region(spec, w, h)?;
    let key = app_key(win).ok_or("unknown_page")?;
    let mut hash = Sha256::new();
    hash.update(format!("button1:{key}:{}:{w}:{h}:{spec}:", win["class_name"]));
    let mut distinct = false;
    let first = frame.get_pixel(x,y);
    for row in y..y+rh {
        for col in x..x+rw {
            let p = frame.get_pixel(col,row);
            distinct |= (0..3).any(|i| p[i].abs_diff(first[i]) > 24);
            hash.update([p[0] >> 4, p[1] >> 4, p[2] >> 4]);
        }
    }
    if !distinct {
        return err("blank_region");
    }
    Ok((key, format!("{:x}", hash.finalize())[..32].to_owned(), "button1".into()))
}

pub(super) fn known_visual(home: &Path, win: &V, page: &str) -> R<()> {
    let (page, kind) = if let Some((spec, id)) = page.split_once(':') {
        let [_, _, w, h] = desktop::capture_rect(win)?;
        region(spec, w.max(0) as u32, h.max(0) as u32)?;
        (id, "button1")
    } else {
        (page, "visual1")
    };
    let key = app_key(win).ok_or("unknown_page")?;
    let path = home.join("page-memory").join(format!("{key}.sqlite3"));
    let db = Connection::open_with_flags(path, rusqlite::OpenFlags::SQLITE_OPEN_READ_ONLY)
        .map_err(|_| "unknown_page")?;
    db.busy_timeout(Duration::from_millis(15))?;
    if !db.query_row("SELECT EXISTS(SELECT 1 FROM pages WHERE id=?1 AND shape=?2)",
        [page, kind], |r| r.get::<_, bool>(0))? {
        return err("unknown_page");
    }
    Ok(())
}

fn remember(path: &Path, page: &str, shape: &str, previous: Option<&str>, budget: u64) -> R<V> {
    let mut db = Connection::open(path)?;
    db.busy_timeout(Duration::from_millis(15))?;
    let size: u64 = db.query_row("PRAGMA page_size", [], |r| r.get(0))?;
    let pages = budget / size;
    if pages == 0 {
        return err("memory_full");
    }
    let actual: u64 = db.query_row(&format!("PRAGMA max_page_count={pages}"), [], |r| r.get(0))?;
    if actual > pages {
        return err("memory_full");
    }
    let schema: u32 = db.query_row("PRAGMA user_version", [], |r| r.get(0))?;
    if schema == 0 {
        db.execute_batch(
            "BEGIN;
            CREATE TABLE pages(id TEXT PRIMARY KEY,shape TEXT NOT NULL) WITHOUT ROWID;
            CREATE TABLE links(src TEXT,dst TEXT,PRIMARY KEY(src,dst)) WITHOUT ROWID;
            PRAGMA user_version=1; COMMIT;",
        )?;
    } else if schema != 1 {
        return err("unknown_memory_schema");
    }
    let hit = db
        .query_row("SELECT 1 FROM pages WHERE id=?1", [page], |_| Ok(()))
        .optional()?
        .is_some();
    let from = previous.filter(|p| *p != page);
    let mut result = json!({"id":page,"known":hit});
    if !hit || from.is_some() {
        let update = (|| -> rusqlite::Result<()> {
            let tx = db.transaction()?;
            if !hit {
                tx.execute(
                    "INSERT OR IGNORE INTO pages VALUES(?1,?2)",
                    params![page, shape],
                )?;
            }
            if let Some(src) = from {
                tx.execute(
                    "INSERT OR IGNORE INTO links SELECT id,?2 FROM pages WHERE id=?1",
                    params![src, page],
                )?;
            }
            tx.commit()
        })();
        if let Err(e) = update {
            if e.sqlite_error_code() == Some(rusqlite::ErrorCode::DiskFull) {
                result["full"] = json!(true)
            } else {
                return Err(e.into());
            }
        }
    }
    let mut q = db.prepare("SELECT dst FROM links WHERE src=?1 ORDER BY dst LIMIT 5")?;
    let links = q
        .query_map([page], |r| r.get::<_, String>(0))?
        .collect::<rusqlite::Result<Vec<_>>>()?;
    if !links.is_empty() {
        result["seen_next"] = json!(links)
    }
    Ok(result)
}

pub fn observe(
    app: &App,
    id: usize,
    pid: &V,
    (key, page, shape): (String, String, String),
) -> R<V> {
    let root = app.home.join("page-memory");
    fs::create_dir_all(&root)?;
    let cursor = app.dir.join(format!("page-{id}.json"));
    let last = read(&cursor).unwrap_or_default();
    let previous = if last["app"] == key && last["pid"] == *pid {
        last["id"].as_str()
    } else {
        None
    };
    if previous == Some(&page)
        && last["full"] != true
        && root.join(format!("{key}.sqlite3")).is_file()
    {
        return Ok(json!({"id":page,"known":true}));
    }
    let info = remember(
        &root.join(format!("{key}.sqlite3")),
        &page,
        &shape,
        previous,
        LIMIT,
    )?;
    write(
        &cursor,
        &json!({"id":page,"app":key,"pid":pid,"full":info["full"]}),
    )?;
    Ok(info)
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn button_ignores_only_outside_changes() -> R<()> {
        let win = json!({"exe":"demo.exe","class_name":"Canvas"});
        let mut frame = image::RgbaImage::new(80, 60);
        let spec = "10,10,24,16";
        assert!(button(&win, &frame, spec).is_err());
        frame.put_pixel(20, 18, image::Rgba([255; 4]));
        let original = button(&win, &frame, spec)?;
        frame.put_pixel(34, 18, image::Rgba([255; 4]));
        assert_eq!(original, button(&win, &frame, spec)?);
        frame.put_pixel(21, 18, image::Rgba([255; 4]));
        assert_ne!(original, button(&win, &frame, spec)?);
        for bad in ["77,1,24,16", "1,1,0,16", "4294967295,0,12,8", "0,0,12,8,1"] {
            assert!(button(&win, &frame, bad).is_err());
        }
        Ok(())
    }
    #[test]
    fn visual_identity_is_scoped_and_reusable() -> R<()> {
        let win = json!({"exe":"test.exe","class_name":"Canvas"});
        let mut frame = image::RgbaImage::new(64, 40);
        assert!(visual(&win, &frame).is_none());
        frame.put_pixel(1, 1, image::Rgba([255; 4]));
        let (app, page, shape) = visual(&win, &frame).unwrap();
        assert_eq!(shape, "visual1");
        assert_eq!(visual(&win, &frame).unwrap().1, page);
        let other = json!({"exe":"other.exe","class_name":"Canvas"});
        assert_ne!(visual(&other, &frame).unwrap().1, page);
        frame.put_pixel(3, 1, image::Rgba([255; 4]));
        assert_ne!(visual(&win, &frame).unwrap().1, page);
        let home = env::temp_dir().join(format!("slidehand-visual-{}", now()));
        let root = home.join("page-memory");
        fs::create_dir_all(&root)?;
        let db = root.join(format!("{app}.sqlite3"));
        remember(&db, "controls", "[]", None, LIMIT)?;
        remember(&db, &page, &shape, Some("controls"), LIMIT)?;
        known_visual(&home, &win, &page)?;
        assert!(known_visual(&home, &win, "controls").is_err());
        assert!(known_visual(&home, &other, &page).is_err());
        fs::remove_file(db)?;
        fs::remove_dir(root)?;
        fs::remove_dir(home)?;
        Ok(())
    }

    #[test]
    fn persistent_map_and_quota() -> R<()> {
        let path = env::current_exe()?.with_extension(format!("{}.sqlite3", now()));
        let limit = 4096 * 6;
        assert_eq!(remember(&path, "a", "[]", None, limit)?["known"], false);
        remember(&path, "b", "[]", Some("a"), limit)?;
        let back = remember(&path, "a", "[]", Some("b"), limit)?;
        assert_eq!(back["known"], true);
        assert_eq!(back["seen_next"], json!(["b"]));
        assert_eq!(
            remember(&path, "big", &"x".repeat(100000), None, limit)?["full"],
            true
        );
        assert!(path.metadata()?.len() <= limit);
        assert_eq!(remember(&path, "a", "[]", None, limit)?["known"], true);
        fs::remove_file(path)?;
        Ok(())
    }
    #[test]
    fn private_and_scoped() {
        let mut s = json!({"window":{"exe":"a.exe","title":"Secret"},"uia":{"elements":[{"control_type":"Edit","value":"Secret"},{"control_type":"Button","name":"Private"},{"control_type":"Button","name":"Secret","is_password":true}]}});
        let a = summary(&s).unwrap();
        assert!(!a.2.contains("Secret") && !a.2.contains("Private"));
        s["window"]["exe"] = json!("b.exe");
        assert_ne!(a.0, summary(&s).unwrap().0);
        s["uia"]["truncated"] = json!(true);
        assert!(summary(&s).is_none());
    }
}
