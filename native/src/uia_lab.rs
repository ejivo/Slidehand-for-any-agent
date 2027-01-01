use super::*;

type Row = (String, i32, [i32; 4]);

#[test]
#[ignore = "requires isolated tests/web.ps1 window"]
fn web_tree() -> R<()> {
    let id = env::var("SLIDEHAND_WEB_HWND")?.parse()?;
    unsafe { windows::Win32::System::WinRT::RoInitialize(windows::Win32::System::WinRT::RO_INIT_MULTITHREADED)?; }
    let mut args=Args::default();
    let editor=env::var("SLIDEHAND_WEB_ENGINE")?=="Code";
    for round in 0..4 {
        let start=Instant::now();
        let t=tree(id,&args,&json!({}),"web")?;
        let nodes=t["elements"].as_array().unwrap();
        let count=|s:&str|nodes.iter().filter(|n|n["name"].as_str().unwrap_or("").contains(s)).count();
        println!("nodes={} depth={} buttons={} editors={} sample={} elapsed={:?}",nodes.len(),nodes.iter().map(|n|n["path"].as_array().unwrap().len()).max().unwrap_or(0),count("LabOpen"),count("LabAddress"),count("SlidehandWebFixture"),start.elapsed());
        if editor && nodes.iter().any(|n|n["name"].as_str().unwrap_or("").contains("SlidehandWebFixture") && matches!(n["control_type"].as_str(),Some("Edit"|"TabItem"|"Document"))) {return Ok(())}
        if !editor && count("LabOpen")==1 && count("LabAddress")==1 && count("LabDuplicate")==2 {return Ok(())}
        if round==1 {args.v.insert("max-depth".into(),"60".into());}
        if round==3 && nodes.len()<=4 {
            println!("WEB_SPARSE {:?}",nodes.iter().map(|n|&n["control_type"]).collect::<Vec<_>>());
            return Ok(());
        }
        ms(300);
    }
    err("web_controls_missing")
}

fn collect(id: usize, cached: bool) -> R<Vec<Row>> {
    let mut rows = Vec::new();
    unsafe {
        if cached {
            let (api, window) = root(id)?;
            let request = api.CreateCacheRequest()?;
            request.SetTreeScope(TreeScope_Element)?;
            for prop in [
                UIA_NamePropertyId,
                UIA_ControlTypePropertyId,
                UIA_BoundingRectanglePropertyId,
            ] {
                request.AddProperty(prop)?;
            }
            let items = window.FindAllBuildCache(
                TreeScope_Subtree,
                &api.ControlViewCondition()?,
                &request,
            )?;
            let mut nodes = (0..items.Length()?)
                .map(|i| items.GetElement(i))
                .collect::<windows::core::Result<Vec<_>>>()?;
            if nodes.len() <= 2 {
                unsafe extern "system" fn child(h: HWND, data: LPARAM) -> i32 {
                    let handles = &mut *(data as *mut Vec<HWND>);
                    if IsWindowVisible(h) != 0 {
                        handles.push(h);
                    }
                    (handles.len() < 400) as i32
                }
                let mut handles = Vec::<HWND>::new();
                EnumChildWindows(
                    id as HWND,
                    Some(child),
                    (&mut handles as *mut Vec<HWND>) as LPARAM,
                );
                let mut seen = nodes
                    .iter()
                    .map(identity)
                    .collect::<R<std::collections::HashSet<_>>>()?;
                for h in handles {
                    let e = api.ElementFromHandleBuildCache(
                        windows::Win32::Foundation::HWND(h),
                        &request,
                    )?;
                    if seen.insert(identity(&e)?) {
                        nodes.push(e);
                    }
                }
            }
            for e in nodes {
                let r = e.CachedBoundingRectangle()?;
                rows.push((
                    e.CachedName()?.to_string(),
                    e.CachedControlType()?.0,
                    [r.left, r.top, r.right, r.bottom],
                ));
            }
        } else {
            for (e, _) in walk(id, 10, 400, false)? {
                let r = e.CurrentBoundingRectangle()?;
                rows.push((
                    e.CurrentName()?.to_string(),
                    e.CurrentControlType()?.0,
                    [r.left, r.top, r.right, r.bottom],
                ));
            }
        }
    }
    Ok(rows)
}

#[test]
#[ignore = "requires tests/uia-lab.ps1 fixture"]
fn compare_uia() -> R<()> {
    let id = env::var("SLIDEHAND_LAB_HWND")?.parse()?;
    unsafe {
        windows::Win32::System::WinRT::RoInitialize(
            windows::Win32::System::WinRT::RO_INIT_MULTITHREADED,
        )?;
    }
    let mut app = App::new()?;
    app.root = app.home.clone();
    let command =
        |args: &[&str]| Args::parse(&args.iter().map(|s| s.to_string()).collect::<Vec<_>>());
    app.run(&command(&["session", "start", "--no-overlay"])?)?;
    println!(
        "fixture foreground before snapshot: {}",
        desktop::fg() == id
    );
    let result =
        std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| test_index(&mut app, id)));
    app.run(&command(&["session", "stop"])?)?;
    result.unwrap_or_else(|panic| std::panic::resume_unwind(panic))?;
    let args = Args::default();
    let mut timings = [vec![], vec![]];
    for i in 0..10 {
        let mut previous = None;
        for mode in [i % 2, 1 - i % 2] {
            let start = Instant::now();
            let report = read_tree(id, &args, &app.cfg, "fixture", mode == 1)?;
            timings[mode].push(start.elapsed().as_secs_f64() * 1000.);
            if let Some(old) = previous {
                assert!(old == report, "tree mismatch");
            }
            previous = Some(report);
        }
    }
    for (name, mut ms) in ["live", "batch"].into_iter().zip(timings) {
        ms.sort_by(f64::total_cmp);
        println!("{} median={:.2}ms", name, (ms[4] + ms[5]) / 2.);
    }
    let expected = collect(id, false)?;
    assert_eq!(
        expected
            .iter()
            .filter(|r| r.0.starts_with("LabButton"))
            .count(),
        100
    );
    assert_eq!(expected, collect(id, true)?);
    let mut times = [vec![], vec![]];
    for i in 0..20 {
        for mode in [i % 2, 1 - i % 2] {
            let start = Instant::now();
            let rows = collect(id, mode == 1)?;
            times[mode].push(start.elapsed().as_secs_f64() * 1000.0);
            assert_eq!(expected, rows);
        }
    }
    for (name, mut samples) in ["walk", "cache"].into_iter().zip(times) {
        samples.sort_by(f64::total_cmp);
        println!(
            "{} nodes={} median={:.2}ms p95={:.2}ms",
            name,
            expected.len(),
            (samples[9] + samples[10]) / 2.,
            samples[18]
        );
    }
    close();
    unsafe { windows::Win32::System::WinRT::RoUninitialize() };
    Ok(())
}

fn test_index(app: &mut App, id: usize) -> R<()> {
    let mut shot = Args {
        cmd: "snapshot".into(),
        ..Default::default()
    };
    shot.v.insert("window".into(), id.to_string());
    shot.v.insert("no-screenshot".into(), "true".into());
    let s = app.run(&shot)?;
    println!("fixture foreground after snapshot: {}", desktop::fg() == id);
    let stamp = s["state"]["observation_id"]
        .as_str()
        .ok_or("missing observation")?;
    let mut probe = Args {
        cmd: "expect-button".into(),
        ..Default::default()
    };
    probe.v.insert("window".into(), id.to_string());
    probe.v.insert("observation-id".into(), stamp.into());
    probe.v.insert("text".into(), "LabButton99".into());
    probe.v.insert("wait-ms".into(), "0".into());
    let obs = read(&app.path(id))?;
    let entry = &obs["buttons"]["LabButton99"];
    let mut target = Args::default();
    target
        .v
        .insert("element".into(), entry["index"].to_string());
    let inspect = || button::check_button(id, &target, &obs, &entry["rect"]);
    if desktop::fg() != id {
        assert_eq!(
            app.run(&probe).unwrap_err().to_string(),
            "activation_failed"
        );
        println!("background guard passed");
    } else {
        assert_eq!(app.run(&probe)?["ready"], true);
    }
    let mutate = |op: &str| -> R<()> {
        let file = env::var_os("ACU_HOME")
            .map(PathBuf::from)
            .unwrap()
            .join("request");
        fs::write(&file, op)?;
        for _ in 0..100 {
            if !file.exists() {
                return Ok(());
            }
            ms(20);
        }
        err("fixture_timeout")
    };
    let mut samples = vec![];
    for _ in 0..21 {
        let start = Instant::now();
        assert!(inspect()?);
        samples.push(start.elapsed().as_secs_f64() * 1000.);
    }
    let cold = samples.remove(0);
    samples.sort_by(f64::total_cmp);
    println!(
        "UIA recheck first={cold:.2}ms median={:.2}ms p95={:.2}ms",
        (samples[9] + samples[10]) / 2.,
        samples[18]
    );
    let mut switches = Vec::new();
    for i in 0..100 {
        let start = Instant::now();
        let node = &obs["buttons"][format!("LabButton{i}")];
        let mut q = Args::default();
        q.v.insert("element".into(), node["index"].to_string());
        assert!(button::check_button(id, &q, &obs, &node["rect"])?);
        switches.push(start.elapsed().as_secs_f64() * 1000.);
    }
    switches.sort_by(f64::total_cmp);
    println!(
        "100 different targets median={:.2}ms p95={:.2}ms",
        (switches[49] + switches[50]) / 2.,
        switches[94]
    );
    let mut lookups = Vec::new();
    for i in 0..20 {
        let name = format!("LabButton{}", (i * 17) % 100);
        let start = Instant::now();
        let (found, missing) = button::locate(id, &name, Some("Missing"))?;
        lookups.push(start.elapsed().as_secs_f64() * 1000.);
        assert!(missing.is_none());
        let expected = obs["uia"]["elements"]
            .as_array()
            .unwrap()
            .iter()
            .find(|n| n["name"] == name)
            .unwrap();
        assert_eq!(json!(identity(&found.unwrap())?), expected["runtime_id"]);
    }
    lookups.sort_by(f64::total_cmp);
    println!(
        "locate median={:.2}ms p95={:.2}ms",
        (lookups[9] + lookups[10]) / 2.,
        lookups[18]
    );
    let mut delta = probe.clone();
    delta.cmd = "button-delta".into();
    let refresh = |app: &mut App| -> R<V> {
        let start = Instant::now();
        let result = app.run(&delta)?;
        println!(
            "delta {:.2}ms {result}",
            start.elapsed().as_secs_f64() * 1000.
        );
        Ok(result)
    };
    let mut stale = delta.clone();
    stale.v.insert("observation-id".into(), "expired".into());
    assert_eq!(
        app.run(&stale).unwrap_err().to_string(),
        "stale_observation"
    );
    let first = refresh(app)?;
    assert_eq!(first["changed"], json!([]));
    let previous = if first["pending"] != 0 {
        first["checked"].as_u64().unwrap() - first["polled"].as_u64().unwrap()
    } else {
        0
    };
    ms(2050);
    let mut audit = refresh(app)?;
    let total = audit["tracked"].as_u64().unwrap();
    let mut checked = audit["virtual"].as_u64().unwrap() + previous;
    assert_eq!(audit["untracked"], 0);
    loop {
        assert_eq!(audit["changed"], json!([]));
        checked += audit["checked"].as_u64().unwrap() - audit["polled"].as_u64().unwrap();
        assert_eq!(checked + audit["pending"].as_u64().unwrap(), total);
        if audit["pending"] == 0 {
            break;
        }
        audit = app.run(&delta)?;
    }
    mutate("disable")?;
    let disabled = refresh(app)?;
    assert_eq!(disabled["events"], 1);
    assert_eq!(disabled["changed"][0]["enabled"], false);
    let repeat = refresh(app)?;
    assert_eq!(repeat["events"], 0);
    assert_eq!(repeat["changed"], disabled["changed"]);
    let label = "LabButton99";
    let prior = button::locate(id, label, None)?.0;
    assert!(prior.is_some());
    let mut probe = button::probe_next(id, &obs["window"], label, prior);
    let start = Instant::now();
    for _ in 0..20 {
        assert!(probe()?.is_none());
    }
    let targeted = start.elapsed();
    let start = Instant::now();
    for _ in 0..20 {
        let mut scan = button::probe_next(id, &obs["window"], label, None);
        assert!(scan()?.is_none());
    }
    println!(
        "disabled x20 targeted={targeted:?} scan={:?}",
        start.elapsed()
    );
    assert!(!inspect()?);
    mutate("later")?;
    let mut checks = 0;
    let start = Instant::now();
    button::wait_ready(
        obs["window"]["pid"].as_u64().unwrap() as u32,
        Duration::from_secs(2),
        || app.require(),
        || {
            checks += 1;
            inspect()
        },
    )?;
    println!(
        "delayed button ready in {}ms, checks={checks}",
        start.elapsed().as_millis()
    );
    assert!(inspect()?);
    assert_eq!(refresh(app)?["changed"], json!([]));
    assert!(probe()?.is_some());
    let check_live = || -> R<()> {
        BUTTONS.with(|s| {
            let cache = s.borrow();
            let c = cache.as_ref().unwrap();
            c.changes.as_ref().unwrap().live_buttons(id, &c.elements)?;
            Ok(())
        })
    };
    for op in ["rename", "move", "remove"] {
        mutate(op)?;
        if op == "remove" {
            check_live()?;
            assert!(button::locate(id, "LabButton99", None)?.0.is_none());
        } else {
            let v = refresh(app)?;
            assert_eq!(v["events"], 1);
            if op == "rename" {
                assert_eq!(v["changed"][0]["name"], "Changed");
            } else {
                assert_ne!(v["changed"][0]["rect"], entry["rect"]);
            }
        }
        let e = inspect().unwrap_err();
        assert_eq!(e.to_string(), "stale_observation");
        println!("{op}: {e}");
    }
    mutate("restore")?;
    check_live()?;
    assert!(button::locate(id, "LabButton99", None)?.0.is_some());
    mutate("duplicate")?;
    check_live()?;
    assert!(
        matches!(button::locate(id,"LabButton98",None),Err(e) if e.to_string()=="ambiguous_label")
    );
    mutate("reset")?;
    check_live()?;
    assert!(button::locate(id, "LabButton99", None)?.0.is_some());
    assert_eq!(
        app.run(&delta).unwrap_err().to_string(),
        "full_observation_required"
    );
    BUTTONS.with(|s| drop(s.take()));
    let cold = button::locate(id, "LabButton99", None)?.0.unwrap();
    check_live()?;
    let warm = button::locate(id, "LabButton99", None)?.0.unwrap();
    assert_eq!(identity(&cold)?, identity(&warm)?);
    mutate("nest")?;
    assert_eq!(
        check_live().unwrap_err().to_string(),
        "full_observation_required"
    );
    assert!(
        matches!(button::locate(id,"LabButton99",None),Err(e) if e.to_string()=="ambiguous_label")
    );
    let full = walk(id, 10, 400, false)?;
    for limit in [1, 3, 12] {
        let partial = walk(id, 10, limit, false)?;
        assert_eq!(partial.len(), limit);
        for ((node, path), (expected, prefix)) in partial.iter().zip(&full) {
            assert_eq!(path, prefix);
            assert_eq!(identity(node)?, identity(expected)?);
        }
    }
    mutate("unnest")?;
    check_live()?;
    assert_eq!(
        collect(id, false)?
            .iter()
            .filter(|r| r.0.starts_with("LabButton"))
            .count(),
        100
    );
    Ok(())
}
