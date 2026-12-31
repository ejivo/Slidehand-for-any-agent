use super::*;

impl App {
    // A null entry records ambiguity in this observation. Never choose the first duplicate.
    pub(crate) fn button_index(nodes: &[V]) -> V {
        let mut index = serde_json::Map::new();
        for node in nodes {
            if node["control_type"] != "Button" {
                continue;
            }
            if let Some(name) = node["name"].as_str().filter(|s| !s.trim().is_empty()) {
                index
                    .entry(name)
                    .and_modify(|v| *v = V::Null)
                    .or_insert_with(|| json!({"index":node["index"],"rect":node["rect"]}));
            }
        }
        V::Object(index)
    }

    pub(crate) fn expect_button(&self, a: &Args) -> R<V> {
        let id = a.hwnd()?;
        let obs = read(&self.path(id)).map_err(|_| "no_observation")?;
        let stamp = a.req("observation-id")?;
        if stamp.is_empty() || obs["observation_id"] != stamp {
            return err("stale_observation");
        }
        let name = a.req("text")?;
        let target = obs["buttons"]
            .as_object()
            .ok_or("full_observation_required")?
            .get(name)
            .ok_or("element_not_found")?;
        let idx = target["index"].as_i64().ok_or("ambiguous_label")?;
        let guard = || -> R<()> {
            self.require()?;
            if desktop::fg() != id {
                return err("activation_failed");
            }
            let current = desktop::info(id)?;
            if ["pid", "rect", "class_name"]
                .iter()
                .any(|&k| current[k] != obs["window"][k])
            {
                return err("stale_observation");
            }
            Ok(())
        };
        let limit = Duration::from_millis(a.limit("wait-ms", 1500, 5000)?);
        let start = Instant::now();
        let mut query = Args::default();
        query.v.insert("element".into(), idx.to_string());
        loop {
            guard()?;
            match check_button(id, &query, &obs, &target["rect"])? {
                true => {
                    guard()?;
                    return Ok(json!({"ready":true,"element":idx,"observation_id":stamp}));
                }
                false if start.elapsed() >= limit => return err("button_not_ready"),
                false => sleep(
                    limit
                        .saturating_sub(start.elapsed())
                        .min(Duration::from_millis(40)),
                ),
            }
        }
    }
}

pub(super) fn check_button(id: usize, query: &Args, obs: &V, rect: &V) -> R<bool> {
    let e = match resolve(id, query, obs) {
        Ok(e) => e,
        Err(e) if e.to_string() == "element_not_targetable" => return Ok(false),
        Err(e) if e.downcast_ref::<windows::core::Error>().is_some() => {
            return err("stale_observation")
        }
        Err(e) => return Err(e),
    };
    unsafe {
        let r = e.CurrentBoundingRectangle()?;
        if e.CurrentControlType()? != UIA_ButtonControlTypeId
            || json!([r.left, r.top, r.right - r.left, r.bottom - r.top]) != *rect
        {
            return err("stale_observation");
        }
        Ok(!e.CurrentIsOffscreen()?.as_bool() && r.right > r.left && r.bottom > r.top)
    }
}

#[test]
fn incomplete_or_ambiguous_buttons() {
    let mut state = json!({"uia":{"filtered":false,"truncated":false,"elements":[
        {"index":1,"control_type":"Button","name":"Save"},
        {"index":2,"control_type":"Button","name":"Save"},
        {"index":3,"control_type":"Button","name":"OK"}
    ]}});
    let obs = App::observation_identity(&state);
    assert_eq!(obs["buttons"].get("Save"), Some(&V::Null));
    assert_eq!(obs["buttons"]["OK"]["index"], 3);
    for flag in ["filtered", "truncated"] {
        state["uia"][flag] = json!(true);
        assert!(App::observation_identity(&state).get("buttons").is_none());
        state["uia"][flag] = json!(false);
    }
}
