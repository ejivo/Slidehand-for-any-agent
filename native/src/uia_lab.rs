use super::*;

type Row = (String, i32, [i32; 4]);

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
    let result = test_index(&mut app, id);
    app.run(&command(&["session", "stop"])?)?;
    result?;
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
    mutate("disable")?;
    assert!(!inspect()?);
    mutate("enable")?;
    assert!(inspect()?);
    for op in ["rename", "move", "remove"] {
        mutate(op)?;
        let e = inspect().unwrap_err();
        assert_eq!(e.to_string(), "stale_observation");
        println!("{op}: {e}");
    }
    mutate("restore")?;
    Ok(())
}
