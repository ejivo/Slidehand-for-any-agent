use super::*;
use image::RgbaImage;
use std::hash::{DefaultHasher, Hash, Hasher};
use windows::{Graphics::Imaging::*, Media::Ocr::OcrEngine, Storage::Streams::DataWriter};
pub type Label = (String, [i32; 4]);
thread_local! {static ENGINE:std::cell::RefCell<Option<OcrEngine>>=const{std::cell::RefCell::new(None)};}
pub fn close() {
    ENGINE.with(|s| drop(s.take()));
    FRAME.with(|s| drop(s.take()));
}
fn winrt(img: &RgbaImage) -> R<Vec<Label>> {
    let engine = ENGINE.with(|e| -> R<OcrEngine> {
        if let Some(o) = e.borrow().as_ref() {
            return Ok(o.clone());
        }
        let o = OcrEngine::TryCreateFromUserProfileLanguages()?;
        e.replace(Some(o.clone()));
        Ok(o)
    })?;
    let limit = OcrEngine::MaxImageDimension()?.min(2600);
    let mut source = img;
    let reduced;
    if img.width().max(img.height()) > limit {
        let ratio = limit as f64 / img.width().max(img.height()) as f64;
        reduced = image::imageops::resize(
            img,
            (img.width() as f64 * ratio).max(1.) as u32,
            (img.height() as f64 * ratio).max(1.) as u32,
            image::imageops::FilterType::Triangle,
        );
        source = &reduced;
    }
    let scale = img.width() as f32 / source.width() as f32;
    let gray: Vec<u8> = source
        .chunks_exact(4)
        .map(|p| ((p[0] as u32 * 77 + p[1] as u32 * 150 + p[2] as u32 * 29) >> 8) as u8)
        .collect();
    let writer = DataWriter::new()?;
    writer.WriteBytes(&gray)?;
    let bitmap = SoftwareBitmap::CreateCopyFromBuffer(
        &writer.DetachBuffer()?,
        BitmapPixelFormat::Gray8,
        source.width() as i32,
        source.height() as i32,
    )?;
    let result = engine.RecognizeAsync(&bitmap)?.get()?;
    let mut out = vec![];
    for line in result.Lines()? {
        let mut words = String::new();
        let mut b = [0; 4];
        for word in line.Words()? {
            let t = word.Text()?.to_string();
            let r = word.BoundingRect()?;
            let x = (r.X * scale) as i32;
            let y = (r.Y * scale) as i32;
            if !words.is_empty() && x - b[2] > (r.Height * scale * 1.3).max(16.) as i32 {
                out.push((std::mem::take(&mut words), b))
            }
            if words.is_empty() {
                b = [x, y, x, y]
            } else if words.ends_with(|c: char| c.is_ascii_alphanumeric())
                && t.starts_with(|c: char| c.is_ascii_alphanumeric())
            {
                words.push(' ')
            }
            words.push_str(&t);
            b[1] = b[1].min(y);
            b[2] = b[2].max(((r.X + r.Width) * scale).ceil() as i32);
            b[3] = b[3].max(((r.Y + r.Height) * scale).ceil() as i32);
        }
        if !words.is_empty() {
            out.push((words, b))
        }
    }
    Ok(out)
}
fn button(img: &RgbaImage, [x, y, r, b]: [i32; 4], threshold: i32) -> Option<[i32; 4]> {
    let (w, h) = (img.width() as i32, img.height() as i32);
    let mid = (b + y) / 2;
    let probe = x - ((b - y) / 3).max(4);
    if probe <= 0 || y <= 0 || r >= w || b >= h || b <= y || r <= x {
        return None;
    }
    let pixel = |i: i32, j: i32| img.get_pixel(i as u32, j as u32).0;
    let bg = pixel(probe, mid);
    let same = |i, j| {
        let p = pixel(i, j);
        (0..3).map(|k| p[k].abs_diff(bg[k]) as i32).sum::<i32>() < threshold
    };
    let (mut top, mut bot) = (mid, mid);
    while top > 0 && same(probe, top - 1) && mid - top < 200 {
        top -= 1
    }
    while bot < h - 1 && same(probe, bot + 1) && bot - mid < 200 {
        bot += 1
    }
    if top == 0
        || bot >= h - 1
        || top >= y
        || bot <= b
        || bot - top > (b - y) * 5
        || bot - top < b - y + 4
    {
        return None;
    }
    let scan = (top + y) / 2;
    let (mut left, mut right) = (probe, probe);
    while left > 0 && same(left - 1, scan) {
        left -= 1
    }
    while right < w - 1 && same(right + 1, scan) {
        right += 1
    }
    if left <= 0
        || right >= w - 1
        || right <= r
        || right - left > (r - x) * 7
        || right - left < bot - top
        || right - left > 12 * (bot - top)
        || (x + r - left - right).abs() * 3 > right - left
        || (y + b - top - bot).abs() * 3 > bot - top
    {
        return None;
    }
    if right - left > w / 2 || bot - top > h / 5 {
        return None;
    }
    if threshold < 52 {
        for i in [2, 3, 5, 6] {
            let a = left + (right - left) * i / 8;
            let c = top + (bot - top) * i / 8;
            if same(a, top - 1)
                || same(a, bot + 1)
                || same(left - 1, c)
                || same(right + 1, c)
                || !same(a, top)
                || !same(a, bot)
                || !same(left, c)
                || !same(right, c)
            {
                return None;
            }
        }
    }
    Some([left, top, right + 1, bot + 1])
}
fn item(t: &str, [x, y, r, b]: [i32; 4]) -> V {
    json!({"text":t,"rect":[x,y,r-x,b-y],"center":[(x+r)/2,(y+b)/2]})
}
fn panels(img: &RgbaImage) -> Vec<[i32; 4]> {
    let step = (img.width().max(img.height()) / 800).max(1);
    let (w, h) = (
        (img.width() / step) as usize,
        (img.height() / step) as usize,
    );
    let colors: Vec<_> = (0..h)
        .flat_map(|y| {
            (0..w).map(move |x| {
                let p = img.get_pixel(x as u32 * step, y as u32 * step);
                (p[0] >> 4, p[1] >> 4, p[2] >> 4)
            })
        })
        .collect();
    let mut seen = vec![false; w * h];
    let mut todo = Vec::new();
    let mut result = vec![];
    for i in 0..w * h {
        if seen[i] {
            continue;
        }
        todo.push(i);
        seen[i] = true;
        let (mut x, mut y, mut r, mut b) = (i % w, i / w, i % w, i / w);
        let mut count = 0;
        while let Some(j) = todo.pop() {
            count += 1;
            x = x.min(j % w);
            r = r.max(j % w);
            y = y.min(j / w);
            b = b.max(j / w);
            for n in [j.wrapping_sub(1), j + 1, j.wrapping_sub(w), j + w] {
                if n < w * h && !seen[n] && colors[n] == colors[i] && (n % w).abs_diff(j % w) <= 1 {
                    seen[n] = true;
                    todo.push(n)
                }
            }
        }
        if x > 0
            && y > 0
            && r + 1 < w
            && b + 1 < h
            && r - x >= 8
            && b - y >= 5
            && count * 100 > (r - x + 1) * (b - y + 1) * 52
        {
            result.push([x, y, r + 1, b + 1].map(|v| (v * step as usize) as i32))
        }
    }
    result
}

fn normalized(s: &str) -> String {
    s.split_whitespace().collect::<String>().to_lowercase()
}
fn overlap(a: [i32; 4], b: [i32; 4]) -> i64 {
    let area = |[l, t, r, d]: [i32; 4]| i64::from((r - l).max(0)) * i64::from((d - t).max(0));
    let i = area([
        a[0].max(b[0]),
        a[1].max(b[1]),
        a[2].min(b[2]),
        a[3].min(b[3]),
    ]);
    100 * i / (area(a) + area(b) - i).max(1)
}
fn combine(cpu: Vec<Label>, gpu: Vec<Label>) -> (Vec<Label>, Vec<V>) {
    let mut labels = cpu;
    let mut evidence = vec![json!({"source":"winrt"}); labels.len()];
    let cpu_count = labels.len();
    for (t, b) in gpu {
        let best = labels[..cpu_count]
            .iter()
            .enumerate()
            .filter(|(i, _)| evidence[*i]["source"] == "winrt")
            .map(|(i, (s, r))| (i, overlap(*r, b), normalized(s) == normalized(&t)))
            .filter(|(_, iou, same)| *iou >= if *same { 24 } else { 42 })
            .max_by_key(|(_, iou, same)| *iou + if *same { 100 } else { 0 });
        match best {
            Some((i, _, true)) => evidence[i] = json!({"source":"both"}),
            Some((i, _, false)) => evidence[i] = json!({"source":"conflict","alternative":t}),
            None => {
                labels.push((t, b));
                evidence.push(json!({"source":"directml"}))
            }
        }
    }
    (labels, evidence)
}
struct Frame {
    id: usize,
    img: RgbaImage,
    rows: Vec<Label>,
    age: u8,
}
thread_local! {static FRAME: std::cell::RefCell<Option<Frame>>=const{std::cell::RefCell::new(None)};}
fn strip(old: &Frame, img: &RgbaImage) -> Option<Vec<Label>> {
    if old.img.dimensions() != img.dimensions() || old.age >= 8 || img.height() < 256 {
        return None;
    }
    let stride = img.width() as usize * 4;
    let mut changes = old
        .img
        .as_raw()
        .chunks_exact(stride)
        .zip(img.as_raw().chunks_exact(stride))
        .enumerate()
        .filter_map(|(i, (a, b))| (a != b).then_some(i as i32));
    let first = changes.next()?;
    let last = changes.next_back().unwrap_or(first);
    let mut top = (first - 48).max(0);
    let mut bottom = (last + 49).min(img.height() as i32);
    for _ in 0..4 {
        let before = (top, bottom);
        for (_, [_, t, _, b]) in &old.rows {
            if *t < bottom && *b > top {
                top = top.min((*t - 8).max(0));
                bottom = bottom.max((*b + 8).min(img.height() as i32));
            }
        }
        if before == (top, bottom) {
            break;
        }
    }
    if (bottom - top) * 2 > img.height() as i32
        || old
            .rows
            .iter()
            .any(|(_, [_, t, _, b])| (*t < top && *b > top) || (*t < bottom && *b > bottom))
    {
        return None;
    }
    let crop = image::imageops::crop_imm(img, 0, top as u32, img.width(), (bottom - top) as u32)
        .to_image();
    let mut rows = winrt(&crop).ok()?;
    for (_, r) in &mut rows {
        r[1] += top;
        r[3] += top;
        if (top > 0 && r[1] <= top + 2) || (bottom < img.height() as i32 && r[3] >= bottom - 2) {
            return None;
        }
    }
    rows.extend(
        old.rows
            .iter()
            .filter(|(_, r)| r[3] <= top || r[1] >= bottom)
            .cloned(),
    );
    rows.sort_by_key(|(_, r)| (r[1], r[0]));
    Some(rows)
}
fn incremental(id: usize, img: &RgbaImage, partial: &mut bool) -> R<Vec<Label>> {
    FRAME.with(|slot| {
        let prev = slot.take().filter(|p| p.id == id);
        if img.len() > 64 * 1024 * 1024 {
            return winrt(img);
        }
        let (rows, age) = match prev
            .as_ref()
            .and_then(|old| strip(old, img).map(|rows| (rows, old.age + 1)))
        {
            Some(result) => result,
            None => (winrt(img)?, 0),
        };
        *partial = age > 0;
        slot.replace(Some(Frame {
            id,
            img: img.clone(),
            rows: rows.clone(),
            age,
        }));
        Ok(rows)
    })
}
fn diff(old: &V, current: &mut V) {
    let mut removed = json!({});
    let mut changed = false;
    for key in ["buttons", "controls", "text", "dialogs", "evidence"] {
        let mut before = old[key].as_array().cloned().unwrap_or_default();
        let mut after = current[key].as_array().cloned().unwrap_or_default();
        after.retain(|row| {
            if let Some(pos) = before.iter().position(|r| r == row) {
                before.remove(pos);
                false
            } else {
                true
            }
        });
        changed |= !before.is_empty() || !after.is_empty();
        if !before.is_empty() {
            removed[key] = json!(before)
        }
        if after.is_empty() {
            current.as_object_mut().unwrap().remove(key);
        } else {
            current[key] = json!(after)
        }
    }
    if removed != json!({}) {
        current["removed"] = removed
    }
    current["rows_changed"] = json!(changed);
    current["base_id"] = old["observation_id"].clone();
}
impl App {
    fn delta(&self, id: usize, a: &Args, s: &mut V) -> R<()> {
        let file = self.dir.join(format!("delta-{id}.json"));
        let mode = json!([
            a.has("fast"),
            a.get("find"),
            a.has("no-text"),
            a.has("no-screenshot"),
            a.has("no-vision"),
            s["window"],
            s["screenshot"]["width"],
            s["screenshot"]["height"]
        ]);
        let previous = read(&file).unwrap_or_default();
        let next = json!({"mode":mode,"state":s});
        if previous["mode"] == mode
            && !previous["state"]["observation_id"].is_null()
            && a.get("base-id")
                .is_none_or(|id| previous["state"]["observation_id"] == id)
        {
            diff(&previous["state"], s)
        } else {
            s["baseline"] = json!(true)
        }
        let size = serde_json::to_vec(&next)?.len();
        if cache::trim(&self.dir, &file, size as u64).is_ok() {
            write(&file, &next)?
        } else {
            let _ = fs::remove_file(&file);
        }
        Ok(())
    }
}
fn analyze(app: &App, img: &RgbaImage, compare: bool, local: Option<usize>) -> V {
    let mut partial = false;
    let (cpu, gpu, panels) = std::thread::scope(|s| {
        let p = s.spawn(|| panels(img));
        let (cpu, gpu) = if compare && app.cfg["gpu_ocr"] == "on" {
            let worker = s.spawn(|| {
                unsafe {
                    let _ = windows::Win32::System::WinRT::RoInitialize(
                        windows::Win32::System::WinRT::RO_INIT_MULTITHREADED,
                    );
                }
                winrt(img).ok()
            });
            let gpu = gpu::recognize(&app.root, img)
                .ok()
                .filter(|v| !v.is_empty());
            (worker.join().unwrap_or_default(), gpu)
        } else {
            let cpu = match local {
                Some(id) => incremental(id, img, &mut partial),
                None => winrt(img),
            };
            (cpu.ok(), None)
        };
        (cpu, gpu, p.join().unwrap_or_default())
    });
    let backend = match (cpu.is_some(), gpu.is_some()) {
        (true, true) => "winrt+directml",
        (true, false) => "winrt",
        (false, true) => "directml",
        _ => return json!({"ocr":"unavailable","buttons":[],"text":[],"review_image":true}),
    };
    let mut cpu = cpu.unwrap_or_default();
    if !partial
        && cpu.len() <= 2
        && img.width() <= 1200
        && img.height() <= 800
        && cpu.iter().all(|(_, r)| r[3] < img.height() as i32 / 5)
    {
        let offset = img.height() / 6;
        let body = image::imageops::crop_imm(img, 0, offset, img.width(), img.height() - offset);
        let enlarged = image::imageops::resize(
            &*body,
            img.width() * 2,
            (img.height() - offset) * 2,
            image::imageops::FilterType::Triangle,
        );
        if let Ok(extra) = winrt(&enlarged) {
            for (text, [l, t, r, b]) in extra {
                let rect = [
                    l / 2,
                    t / 2 + offset as i32,
                    (r + 1) / 2,
                    (b + 1) / 2 + offset as i32,
                ];
                if !cpu.iter().any(|(_, other)| overlap(rect, *other) > 0) {
                    cpu.push((text, rect))
                }
            }
        }
    }
    let (mut rows, mut evidence) = combine(cpu, gpu.unwrap_or_default());
    let (mut buttons, mut text, mut dialogs) = (vec![], vec![], vec![]);
    let mut blanks = vec![];
    let mut shapes = vec![];
    let (iw, ih) = (img.width() as i32, img.height() as i32);
    for p @ [x, y, r, b] in panels {
        let (w, h) = (r - x, b - y);
        let inside = rows
            .iter()
            .filter(|(_, t)| t[0] >= x && t[1] >= y && t[2] <= r && t[3] <= b)
            .collect::<Vec<_>>();
        if w > iw / 4
            && w < iw * 4 / 5
            && h > ih / 5
            && h < ih * 4 / 5
            && x < iw / 2
            && r > iw / 2
            && y < ih / 2
            && b > ih / 2
            && inside.len() > 1
            && dialogs.len() < 4
        {
            dialogs.push(item(&inside[0].0, p));
            continue;
        }
        if w < h * 6 / 5 || w > 12 * h || w > iw / 2 || h > ih / 5 || w < 32 || h < 16 {
            continue;
        }
        shapes.push(p);
        if inside.is_empty()
            && blanks.len() < 6
            && h >= 22
            && w >= 45
            && w < 500
            && h < 140
            && !rows
                .iter()
                .any(|(_, t)| t[0] < r && t[1] < b && t[2] > x && t[3] > y)
        {
            blanks.push(p)
        }
    }
    if !blanks.is_empty() {
        let mut sheet =
            RgbaImage::from_pixel(560, blanks.len() as u32 * 176, image::Rgba([255; 4]));
        for (i, &[x, y, r, b]) in blanks.iter().enumerate() {
            let part =
                image::imageops::crop_imm(img, x as u32, y as u32, (r - x) as u32, (b - y) as u32);
            image::imageops::replace(&mut sheet, &*part, 24, 176 * i as i64 + 16)
        }
        if let Ok(extra) = winrt(&sheet) {
            for (t, [l, top, r, b]) in extra {
                let i = top / 176;
                if let Some(&[x, y, right, bottom]) = blanks.get(i as usize) {
                    let xx = x - 24;
                    let yy = y - i * 176 - 16;
                    if l + xx >= x && r + xx <= right && top + yy >= y && b + yy <= bottom {
                        evidence.push(json!({"source":"winrt"}));
                        rows.push((t, [l + xx, top + yy, r + xx, b + yy]))
                    }
                }
            }
        }
    }
    for (i, (t, b)) in rows.iter().enumerate() {
        let annotated = |r| {
            let mut value = item(t, r);
            if compare {
                value
                    .as_object_mut()
                    .unwrap()
                    .extend(evidence[i].as_object().unwrap().clone())
            }
            value
        };
        let area = shapes
            .iter()
            .copied()
            .filter(|&[l, y, r, d]| {
                b[0] >= l
                    && b[1] >= y
                    && b[2] <= r
                    && b[3] <= d
                    && (b[0] + b[2] - l - r).abs() * 3 < r - l
                    && (b[1] + b[3] - y - d).abs() * 2 < d - y
            })
            .min_by_key(|[l, y, r, d]| (r - l) * (d - y));
        let strong = area.or_else(|| button(img, *b, 52));
        if let Some(rect) = strong
            .or_else(|| button(img, *b, 12))
            .filter(|[l, y, r, d]| {
                rows.iter()
                    .filter(|(_, other)| {
                        other[0] >= *l && other[2] <= *r && other[1] >= *y && other[3] <= *d
                    })
                    .take(2)
                    .count()
                    == 1
            })
        {
            let mut candidate = annotated(rect);
            if strong.is_none() {
                candidate["low_contrast"] = json!(true);
                let [x, y, r, d] = rect;
                let crop = image::imageops::crop_imm(
                    img,
                    x as u32,
                    y as u32,
                    (r - x) as u32,
                    (d - y) as u32,
                )
                .to_image();
                let enlarged = image::imageops::resize(
                    &crop,
                    crop.width() * 2,
                    crop.height() * 2,
                    image::imageops::FilterType::Triangle,
                );
                if let Ok(rows) = winrt(&enlarged) {
                    if rows.len() == 1 && normalized(&rows[0].0) != normalized(t) {
                        candidate["alternative"] = json!(rows[0].0);
                        candidate["source"] = json!("conflict");
                    }
                }
            }
            buttons.push(candidate)
        } else {
            text.push(annotated(*b))
        }
    }
    let review = buttons.is_empty()
        || partial
        || buttons.iter().any(|b| b["low_contrast"] == true)
        || evidence.iter().any(|e| e["source"] == "conflict")
        || buttons
            .iter()
            .enumerate()
            .any(|(i, v)| buttons[..i].iter().any(|o| o["text"] == v["text"]));
    let mut result = json!({"ocr":"ok","ocr_backend":backend,"coordinates":"screenshot_pixels","buttons":buttons,"text":text,"dialog_candidates":dialogs,"review_image":review});
    if partial {
        result["partial"] = json!(true)
    }
    result
}
pub fn offline(app: &App, a: &Args) -> R<V> {
    let image = image::open(a.req("file")?)?.into_rgba8();
    let mut times = vec![];
    let mut v = V::Null;
    for _ in 0..a.limit("repeat", 1, 100)?.max(1) {
        let t = Instant::now();
        v = analyze(
            app,
            &image,
            a.has("compare") || a.get("find").is_some(),
            None,
        );
        times.push(t.elapsed().as_millis() as u64)
    }
    Ok(json!({"vision":v,"elapsed_ms":times}))
}
#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn local_strip_replaces_only_changed_rows() {
        unsafe {
            windows::Win32::System::WinRT::RoInitialize(
                windows::Win32::System::WinRT::RO_INIT_MULTITHREADED,
            )
            .unwrap();
        }
        let mut old = Frame {
            id: 1,
            age: 0,
            img: RgbaImage::from_pixel(600, 420, image::Rgba([255; 4])),
            rows: vec![
                ("top".into(), [20, 20, 70, 40]),
                ("old".into(), [50, 200, 80, 220]),
            ],
        };
        let new = old.img.clone();
        for y in 200..220 {
            for x in 50..80 {
                old.img.put_pixel(x, y, image::Rgba([0, 0, 0, 255]));
            }
        }
        assert_eq!(strip(&old, &new).unwrap(), old.rows[..1]);
        old.age = 8;
        assert!(strip(&old, &new).is_none());
        old.age = 0;
        old.img.put_pixel(2, 2, image::Rgba([0, 0, 0, 255]));
        old.img.put_pixel(2, 410, image::Rgba([0, 0, 0, 255]));
        assert!(strip(&old, &new).is_none());
        close();
        unsafe { windows::Win32::System::WinRT::RoUninitialize() };
    }
    #[test]
    fn low_contrast_edges() {
        let mut img = RgbaImage::from_pixel(800, 420, image::Rgba([255; 4]));
        let bounds = [355, 190, 445, 210];
        assert_eq!(button(&img, bounds, 12), None);
        for y in 176..224 {
            for x in 300..500 {
                img.put_pixel(x, y, image::Rgba([245, 245, 245, 255]))
            }
        }
        assert_eq!(button(&img, bounds, 12), Some([300, 176, 500, 224]));
        assert_eq!(button(&img, bounds, 52), None)
    }
    #[test]
    fn diff_preserves_duplicates() {
        let old = json!({"observation_id":"1","text":[["A"],["A"]],"controls":[[1]]});
        let mut new = json!({"text":[["A"],["B"]],"controls":[[1]]});
        diff(&old, &mut new);
        assert_eq!(new["removed"]["text"], json!([["A"]]));
        assert_eq!(new["text"], json!([["B"]]));
        assert!(new.get("controls").is_none());
        assert_eq!(new["base_id"], "1");
    }
    #[test]
    fn control_redaction_and_dialog() {
        let s = json!({"uia":{"elements":[{"index":1,"name":"pin","control_type":"Edit","value":"private","is_password":true,"focused":true}]},"vision":{"dialog_candidates":[{"text":"window","rect":[2,3,4,5]}]}});
        let mut a = Args::default();
        a.v.insert("llm".into(), "true".into());
        let v = view(s, &a);
        assert_eq!(v["controls"][0], json!([1, "Edit", "pin", "focused"]));
        assert_eq!(v["dialogs"][0], json!(["window", 2, 3, 4, 5]));
    }
    fn row(s: &str, x: i32) -> Label {
        (s.into(), [x, 10, x + 80, 32])
    }
    #[test]
    fn separate_places() {
        let (v, e) = combine(
            vec![row("login", 20)],
            vec![row("LOGIN", 22), row("login", 260)],
        );
        assert_eq!(v.len(), 2);
        assert_eq!(e[0]["source"], "both");
        assert_eq!(e[1]["source"], "directml")
    }
    #[test]
    fn different_readings() {
        let (v, e) = combine(vec![row("Save", 10)], vec![row("Safe", 12)]);
        assert_eq!(v.len(), 1);
        assert_eq!(e[0]["source"], "conflict");
        assert_eq!(e[0]["alternative"], "Safe")
    }
    #[test]
    fn missing_gpu() {
        let (v, e) = combine(vec![row("OK", 0)], vec![]);
        assert_eq!(e.len(), v.len());
        assert_eq!(e[0]["source"], "winrt")
    }
    #[test]
    fn filter_first() {
        let mut text = vec![json!({"text":"other","center":[0,0]}); 50];
        text.push(json!({"text":"目标","center":[4,5],"source":"both"}));
        let s = json!({"vision":{"text":text}});
        let mut a = Args::default();
        a.v.insert("find".into(), "目标".into());
        let result = view(s, &a);
        assert_eq!(result["matches"], 1);
        assert_eq!(result["evidence"][0][0], "both")
    }
    #[test]
    fn alternative_query() {
        let s = json!({"vision":{"text":[{"center":[2,3],"text":"A","alternative":"B","source":"conflict"}]}});
        let mut a = Args::default();
        a.v.insert("find".into(), "B".into());
        let result = view(s, &a);
        assert_eq!(result["matches"], 1);
        assert_eq!(result["review_image"], true)
    }
}
fn view(mut s: V, a: &Args) -> V {
    let query = a.get("find").unwrap_or("").trim().to_lowercase();
    if a.has("llm") || a.has("delta") || a.get("find").is_some() {
        let mut out = json!({"window":{"id":s["window"]["id"],"title":s["window"]["title"]},"observation_id":s["observation_id"]});
        if s["vision"]["ocr_backend"] == "winrt+directml" {
            out["compared"] = json!(true)
        }
        if !s["screenshot"].is_null() {
            out["screenshot"] = s["screenshot"].clone();
            out["coordinates"] = json!("screenshot_pixels")
        }
        let v = &s["vision"];
        if !v.is_null() {
            out["ocr"] = v["ocr"].clone()
        }
        let mut count = 0;
        let mut conflict = false;
        for (key, cap) in [("buttons", 16), ("text", 8), ("controls", 24)] {
            let controls = key == "controls";
            let items = if controls {
                &s["uia"]["elements"]
            } else {
                &v[key]
            };
            let mut rows = vec![];
            for p in items.as_array().into_iter().flatten() {
                let t = p[if controls { "name" } else { "text" }]
                    .as_str()
                    .unwrap_or("");
                let alt = p["alternative"].as_str().unwrap_or("");
                if !t.to_lowercase().contains(&query) && !alt.to_lowercase().contains(&query) {
                    continue;
                }
                if p["low_contrast"] == true {
                    conflict = true
                }
                if !controls && !query.is_empty() && !p["source"].is_null() && rows.len() < cap {
                    let entries = out
                        .as_object_mut()
                        .unwrap()
                        .entry("evidence")
                        .or_insert(json!([]));
                    let mut evidence = json!([p["source"], p["center"][0], p["center"][1]]);
                    if !alt.is_empty() {
                        conflict = true;
                        evidence.as_array_mut().unwrap().push(json!(alt));
                    }
                    entries.as_array_mut().unwrap().push(evidence);
                }
                count += 1;
                if rows.len() >= cap {
                    out["truncated"] = json!(true);
                    continue;
                }
                rows.push(if controls {
                    let mut fields = vec![p["index"].clone(), p["control_type"].clone(), json!(t)];
                    let mut flags = vec![];
                    if p["focused"] == true {
                        flags.push("focused")
                    }
                    if p["enabled"] == false {
                        flags.push("disabled")
                    }
                    if p["offscreen"] == true {
                        flags.push("offscreen")
                    }
                    let value = p["value"]
                        .as_str()
                        .filter(|_| p["is_password"] == false)
                        .unwrap_or("");
                    if !flags.is_empty() || !value.is_empty() {
                        fields.push(json!(flags.join(",")))
                    }
                    if !value.is_empty() {
                        fields.push(json!(value.chars().take(100).collect::<String>()))
                    }
                    V::Array(fields)
                } else {
                    json!([t, p["center"][0], p["center"][1]])
                });
            }
            if !rows.is_empty() {
                out[key] = json!(rows)
            }
        }
        if let Some(dialogs) = v["dialog_candidates"].as_array().filter(|d| !d.is_empty()) {
            out["dialogs"] = json!(dialogs
                .iter()
                .map(|d| json!([
                    d["text"],
                    d["rect"][0],
                    d["rect"][1],
                    d["rect"][2],
                    d["rect"][3]
                ]))
                .collect::<Vec<_>>())
        }
        if v["partial"] == true {
            out["partial"] = json!(true)
        }
        if !query.is_empty() {
            out["matches"] = json!(count)
        }
        if conflict
            || (query.is_empty() && v["review_image"] == true)
            || (!query.is_empty() && count != 1)
            || out["truncated"] == true
        {
            out["review_image"] = json!(true)
        }
        return out;
    }
    for (key, max) in [
        ("text", if a.has("compact") { 8 } else { 24 }),
        ("buttons", 16),
    ] {
        if let Some(arr) = s
            .get_mut("vision")
            .and_then(|v| v.get_mut(key))
            .and_then(V::as_array_mut)
        {
            if arr.len() > max {
                arr.truncate(max);
                s["vision"]["truncated"] = json!(true)
            }
        }
    }
    s
}
impl App {
    pub fn path(&self, id: usize) -> PathBuf {
        self.dir.join(format!("observation-{id}.json"))
    }
    fn cached(&self, id: usize) -> PathBuf {
        self.dir.join(format!("window-{id}.json"))
    }
    fn store_capture(&self, image: &RgbaImage, target: &Path) -> std::io::Result<()> {
        use image::{
            codecs::png::{CompressionType, FilterType, PngEncoder},
            ImageEncoder,
        };
        let staged = self.dir.join("capture.png");
        let result = (|| -> R<()> {
            let mut file = std::io::BufWriter::new(fs::File::create(&staged)?);
            PngEncoder::new_with_quality(&mut file, CompressionType::Fast, FilterType::Sub)
                .write_image(
                    image.as_raw(),
                    image.width(),
                    image.height(),
                    image::ExtendedColorType::Rgba8,
                )?;
            std::io::Write::flush(&mut file)?;
            let size = staged.metadata()?.len();
            cache::trim(&self.dir, target, size)?;
            fs::rename(&staged, target)?;
            Ok(())
        })();
        if let Err(error) = result {
            let _ = fs::remove_file(staged);
            return Err(std::io::Error::other(error.to_string()));
        }
        Ok(())
    }
    pub fn scan(&self, id: usize, a: &Args) -> R<V> {
        self.require()?;
        let win = desktop::info(id)?;
        let mut s = json!({"window":win,"observation_id":now().to_string()});
        if !a.has("no-screenshot") {
            if desktop::fg() != id {
                return err("activation_failed");
            }
            let (x, y, img) = desktop::capture(&win)?;
            if desktop::fg() != id || desktop::info(id)?["rect"] != win["rect"] {
                return err("stale_observation");
            }
            let path = self.cached(id).with_extension("png");
            let compare = a.has("compare") || a.get("find").is_some();
            let mut hash = DefaultHasher::new();
            img.as_raw().hash(&mut hash);
            img.dimensions().hash(&mut hash);
            let digest = hash.finish();
            let prev = read(&self.cached(id)).unwrap_or_default();
            let same = prev["digest"] == digest && path.is_file();
            if same {
                cache::trim(&self.dir, &path, path.metadata()?.len())?;
            }
            let ocr = !a.has("no-text") && !a.has("no-vision");
            let gpu_on = self.cfg["gpu_ocr"] == "on";
            let reusable = prev["digest"] == digest
                && prev["vision"]["ocr"] == "ok"
                && prev["compare"] == compare
                && prev["gpu_on"] == gpu_on
                && (!compare || !gpu_on || prev["vision"]["ocr_backend"] == "winrt+directml");
            let vision = std::thread::scope(|scope| -> R<Option<V>> {
                let storage = (!same).then(|| scope.spawn(|| self.store_capture(&img, &path)));
                let result = if !ocr {
                    None
                } else if reusable {
                    Some(prev["vision"].clone())
                } else {
                    Some(analyze(
                        self,
                        &img,
                        compare,
                        (!compare && a.has("local-ocr") && self.client.is_some()).then_some(id),
                    ))
                };
                if let Some(storage) = storage {
                    storage.join().map_err(|_| "capture_failed")??;
                }
                Ok(result)
            })?;
            let mut target = path.clone();
            if let Some(dest) = a.get("save-screenshot") {
                target = env::current_dir()?.join(dest);
                if !target
                    .extension()
                    .is_some_and(|e| e.eq_ignore_ascii_case("png"))
                    || target.starts_with(&self.dir)
                {
                    return err("invalid_screenshot_path");
                }
                fs::create_dir_all(target.parent().unwrap())?;
                fs::copy(&path, &target)?;
            }
            s["screenshot"] = json!({"width":img.width(),"height":img.height(),"origin_x":x,"origin_y":y,"path":target});
            s["digest"] = json!(digest);
            if let Some(mut vision) = vision {
                if vision["partial"] == true {
                    let _ = fs::remove_file(self.cached(id));
                } else if !reusable {
                    let cache =
                        json!({"digest":digest,"compare":compare,"gpu_on":gpu_on,"vision":vision});
                    let dest = self.cached(id);
                    if let Ok(data) = serde_json::to_vec(&cache) {
                        if cache::trim(&self.dir, &dest, data.len() as u64).is_ok() {
                            let _ = write(&dest, &cache);
                        }
                    }
                }
                if self.cfg["uia_enabled"] == true {
                    for p in vision["buttons"]
                        .as_array_mut()
                        .into_iter()
                        .flatten()
                        .filter(|p| p["low_contrast"] == true)
                        .take(6)
                    {
                        if let Some(name) = access::button_name(id, p, &s["screenshot"]) {
                            if normalized(&name) == normalized(p["text"].as_str().unwrap_or("")) {
                                p["uia_confirmed"] = json!(true)
                            } else if p["alternative"].is_null() {
                                p["alternative"] = json!(name);
                                p["source"] = json!("conflict");
                            }
                        }
                    }
                }
                s["vision"] = vision;
            } else if prev["digest"] != digest {
                let dest = self.cached(id);
                let cache = json!({"digest":digest});
                if cache::trim(&self.dir, &dest, cache.to_string().len() as u64).is_ok() {
                    let _ = write(&dest, &cache);
                }
            }
        }
        if !a.has("fast") && !a.has("no-text") && self.cfg["uia_enabled"] == true {
            s["uia"] = access::tree(id, a, &self.cfg)
                .unwrap_or_else(|_| json!({"available":false,"elements":[]}))
        }
        self.require()?;
        if a.has("probe") {
            return Ok(s);
        }
        // Keep action identity independently of evictable PNG and OCR data.
        let mut identity = json!({"window":s["window"],"observation_id":s["observation_id"],"screenshot":s["screenshot"],"digest":s["digest"]});
        if let Some(nodes) = s["uia"]["elements"].as_array() {
            identity["uia"] = json!({"elements":nodes.iter().map(|n|json!({"index":n["index"],"name":n["name"],"runtime_id":n["runtime_id"],"path":n["path"]})).collect::<Vec<_>>()});
        }
        write(&self.path(id), &identity)?;
        Ok(s)
    }
    pub fn observe(&self, a: &Args) -> R<V> {
        let id = if a.get("window").is_some() {
            a.hwnd()?
        } else {
            desktop::fg()
        };
        if a.has("fast") && (a.has("no-screenshot") || a.has("no-text") || a.has("no-vision")) {
            return err("invalid_argument");
        }
        if a.get("find").is_some_and(|s| s.trim().is_empty()) {
            return err("invalid_argument");
        }
        let activation = if a.may_activate() {
            Some(desktop::activate(self, id)?)
        } else {
            None
        };
        let mut state = self.scan(id, a)?;
        if a.has("llm") || a.has("delta") || a.get("find").is_some() {
            if let Some(nodes) = state
                .get_mut("uia")
                .and_then(|u| u["elements"].as_array_mut())
            {
                nodes.sort_by_key(|n| n["focused"] != true);
            }
        }
        let mut s = view(state, a);
        if let Some(method) = activation {
            if desktop::fg() != id {
                return err("activation_failed");
            }
            s["activation"] = json!(method);
        }
        if a.has("delta") {
            self.delta(id, a, &mut s)?;
        }
        if let Some(v) = s.as_object_mut() {
            v.remove("digest");
        }
        Ok(json!({"state":s}))
    }
}
