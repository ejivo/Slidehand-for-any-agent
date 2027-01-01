use super::*;
use rusqlite::{params, Connection, OptionalExtension};
use sha2::{Digest, Sha256};

pub const LIMIT: u64 = 800_000_000;

fn fingerprint(data: &str) -> String {
    format!("{:x}", Sha256::digest(data.as_bytes()))[..32].to_owned()
}

// Only structural identities survive a session. Never persist values, titles,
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
