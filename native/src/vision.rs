use super::*;
use image::RgbaImage;

type ColorPoint = (u32, u32, [u8; 3]);

pub(super) fn color_points(spec: &str) -> R<Vec<ColorPoint>> {
    let mut points = Vec::new();
    for entry in spec.split(';') {
        let mut fields = entry.split(',');
        let x = fields.next().ok_or("invalid_condition")?.parse::<u32>().map_err(|_| "invalid_condition")?;
        let y = fields.next().ok_or("invalid_condition")?.parse::<u32>().map_err(|_| "invalid_condition")?;
        let hex = fields.next().ok_or("invalid_condition")?;
        if points.len() >= 8 || fields.next().is_some() || hex.len() != 6
            || !hex.bytes().all(|c| c.is_ascii_hexdigit())
            || points.iter().any(|&(px, py, _)| (px, py) == (x, y)) {
            return err("invalid_condition");
        }
        let [_, r, g, b] = u32::from_str_radix(hex, 16)?.to_be_bytes();
        points.push((x, y, [r, g, b]));
    }
    Ok(points)
}

fn colors_match(frame: &RgbaImage, points: &[ColorPoint]) -> R<bool> {
    let mut matched = true;
    for &(x, y, rgb) in points {
        let pixel = frame.get_pixel_checked(x, y).ok_or("invalid_condition")?;
        matched &= (0..3).all(|i| pixel[i].abs_diff(rgb[i]) <= 16);
    }
    Ok(matched)
}

#[derive(Default)]
struct ColorCheck {
    previous: bool,
}

impl ColorCheck {
    fn sample(&mut self, frame: &RgbaImage, points: &[ColorPoint]) -> R<bool> {
        let current = colors_match(frame, points)?;
        let ready = self.previous && current;
        self.previous = current;
        Ok(ready)
    }
}

impl App {
    pub(super) fn verify_visual(&self, args: &Args) -> R<()> {
        let id = args.hwnd()?;
        let timeout = args.limit("verify-ms", 1500, 5000)?;
        let points = args.get("verify-color").map(color_points).transpose()?.unwrap_or_default();
        let target = args.get("verify-page");
        let old = read(&self.path(id))?;
        let deadline = Instant::now() + Duration::from_millis(timeout);
        let mut check = ColorCheck::default();
        while Instant::now() < deadline {
            self.require()?;
            let win = desktop::info(id)?;
            if desktop::fg() != id || ["pid", "class_name", "rect"].iter()
                .any(|k| win[k] != old["window"][k]) {
                return err("stale_observation");
            }
            let (_, _, frame) = desktop::capture(&win)?;
            self.require()?;
            if desktop::fg() != id || desktop::info(id)?["rect"] != win["rect"] {
                return err("stale_observation");
            }
            let matched = match target {
                Some(page) => match page.split_once(':') {
                    Some((spec, id)) => memory::button(&win, &frame, spec).is_ok_and(|v| v.1 == id),
                    None => memory::visual(&win, &frame).is_some_and(|v| v.1 == page),
                },
                None => true,
            };
            if !matched {
                check.previous = false;
            } else if check.sample(&frame, &points)? && Instant::now() <= deadline {
                return Ok(());
            }
            drop(frame);
            ms(40);
        }
        err(if target.is_some() { "page_timeout" } else { "color_timeout" })
    }
}

#[test]
fn browser_read_requires_stable_document_and_text() {
    let key = vec![1, 2];
    let mut body = vec!["forecast".to_owned(), "2027 local conditions".to_owned(), "sunny".to_owned()];
    let old = Some((key.clone(), body.clone()));
    assert!(App::page_ready(&old, &key, &body));
    assert!(!App::page_ready(&None, &key, &body));
    assert!(!App::page_ready(&old, &[3], &body));
    body[2] = "rain".to_owned();
    assert!(!App::page_ready(&old, &key, &body));
    let loading = vec!["loading".to_owned()];
    assert!(!App::page_ready(&Some((key.clone(), loading.clone())), &key, &loading));
}

#[test]
fn transient_match_does_not_release_batch() {
    let points = color_points("0,0,ff0000").unwrap();
    let mut check = ColorCheck::default();
    let frames = [255, 0, 255, 255].map(|r| {
        let frame = RgbaImage::from_pixel(1, 1, image::Rgba([r, 0, 0, 255]));
        check.sample(&frame, &points).unwrap()
    });
    assert_eq!(frames, [false, false, false, true]);
}

#[test]
fn color_checks_require_all_points_in_bounds() {
    let p = color_points("0,0,ff0010;1,0,000000").unwrap();
    let mut frame = RgbaImage::new(2, 1);
    assert!(!colors_match(&frame, &p).unwrap());
    frame.put_pixel(0, 0, image::Rgba([255, 0, 0, 255]));
    assert!(colors_match(&frame, &p).unwrap());
    frame.put_pixel(1, 0, image::Rgba([0, 17, 0, 255]));
    assert!(!colors_match(&frame, &p).unwrap());
    assert!(colors_match(&RgbaImage::new(1, 1), &p).is_err());
    for bad in ["", "0,0,gggggg", "0,0,ffffff;0,0,ffffff", "-1,2,ffffff"] {
        assert!(color_points(bad).is_err());
    }
}

fn preview_stable(a: &RgbaImage, b: &RgbaImage) -> bool {
    let changed = a.pixels().zip(b.pixels()).filter(|(x, y)| {
        (0..3).any(|i| x[i].abs_diff(y[i]) > 18)
    }).count();
    changed * 100 <= a.as_raw().len() / 4
}

#[test]
fn preview_ignores_small_animation_but_rejects_transition() {
    let a = RgbaImage::new(48, 30);
    let mut b = a.clone();
    b.put_pixel(1, 2, image::Rgba([255;4]));
    assert!(preview_stable(&a, &b));
    for x in 0..48 { b.put_pixel(x, 1, image::Rgba([255;4])); }
    assert!(!preview_stable(&a, &b));
}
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
    recognize_with(img, &engine)
}
fn recognize_with(img: &RgbaImage, engine: &OcrEngine) -> R<Vec<Label>> {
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
    let scale_y = img.height() as f32 / source.height() as f32;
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
            let y = (r.Y * scale_y) as i32;
            if !words.is_empty() && x - b[2] > (r.Height * scale_y * 1.3).max(16.) as i32 {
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
            b[3] = b[3].max(((r.Y + r.Height) * scale_y).ceil() as i32);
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
    let changes = old
        .img
        .as_raw()
        .chunks_exact(stride)
        .zip(img.as_raw().chunks_exact(stride))
        .enumerate()
        .filter_map(|(i, (a, b))| (a != b).then_some(i as i32));
    let height = img.height() as i32;
    let mut bands: Vec<(i32, i32)> = Vec::new();
    for y in changes {
        let top = (y - 48).max(0);
        let bottom = (y + 49).min(height);
        if let Some(last) = bands.last_mut().filter(|last| top <= last.1) {
            last.1 = bottom;
            if (bottom - last.0) * 2 > height {
                return None;
            }
        } else {
            if bands.len() == 3 {
                return None;
            }
            bands.push((top, bottom));
        }
    }
    if bands.is_empty() {
        return Some(old.rows.clone());
    }
    for (top, bottom) in &mut bands {
        for _ in 0..4 {
            let before = (*top, *bottom);
            for (_, [_, t, _, b]) in &old.rows {
                if *t < *bottom && *b > *top {
                    *top = (*top).min((*t - 8).max(0));
                    *bottom = (*bottom).max((*b + 8).min(height));
                }
            }
            if before == (*top, *bottom) {
                break;
            }
        }
        if old
            .rows
            .iter()
            .any(|(_, [_, t, _, b])| (*t < *top && *b > *top) || (*t < *bottom && *b > *bottom))
        {
            return None;
        }
    }
    if bands.windows(2).any(|b| b[0].1 >= b[1].0)
        || bands.iter().map(|(t, b)| b - t).sum::<i32>() * 2 > height
    {
        return None;
    }
    let mut rows: Vec<_> = old
        .rows
        .iter()
        .filter(|(_, r)| bands.iter().all(|&(t, b)| r[3] <= t || r[1] >= b))
        .cloned()
        .collect();
    for (top, bottom) in bands {
        let crop =
            image::imageops::crop_imm(img, 0, top as u32, img.width(), (bottom - top) as u32)
                .to_image();
        for (label, mut r) in winrt(&crop).ok()? {
            r[1] += top;
            r[3] += top;
            if (top > 0 && r[1] <= top + 2) || (bottom < height && r[3] >= bottom - 2) {
                return None;
            }
            rows.push((label, r));
        }
    }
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
        let global = self.dir.join(format!("delta-{id}.json"));
        let page_file = s["page"]["id"]
            .as_str()
            .map(|p| self.dir.join(format!("delta-{id}-{p}.json")));
        let file = page_file
            .as_ref()
            .filter(|_| a.get("base-id").is_none())
            .unwrap_or(&global);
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
        let mut previous = read(file).unwrap_or_default();
        if a.get("base-id")
            .is_some_and(|base| previous["state"]["observation_id"] != base)
        {
            if let Some(path) = &page_file {
                previous = read(path).unwrap_or_default();
            }
        }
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
        let data = serde_json::to_vec(&next)?;
        for path in page_file.iter().chain([&global]) {
            if cache::trim(&self.dir, path, data.len() as u64).is_ok() {
                write_bytes(path, &data)?
            } else {
                let _ = fs::remove_file(path);
            }
        }
        Ok(())
    }
}
// Isolated labels on a flat background benefit from a consistent glyph height.
fn label_strip(img: &RgbaImage) -> Option<Vec<Label>> {
    let (w, h) = img.dimensions();
    if w < 24 || h < 8 || w > 1600 || h > 900 {
        return None;
    }
    let gray = image::imageops::grayscale(img);
    let bg = gray[(0, 0)][0];
    let (mut left, mut top, mut right, mut bottom) = (w, h, 0, 0);
    let mut peak = 0;
    for (x, y, p) in gray.enumerate_pixels() {
        let diff = p[0].abs_diff(bg);
        if diff < 5 {
            continue;
        }
        peak = peak.max(diff);
        left = left.min(x);
        right = right.max(x + 1);
        top = top.min(y);
        bottom = bottom.max(y + 1);
        if bottom - top > 36 {
            return None;
        }
    }
    if peak < 16 || right <= left || bottom <= top + 4 || right - left < bottom - top {
        return None;
    }
    let scale = (44 / (bottom - top)).clamp(1, 5).min(2400 / (right - left));
    let pad = 20;
    let crop = image::imageops::crop_imm(&gray, left, top, right - left, bottom - top);
    let mut strip = image::imageops::resize(
        &*crop,
        (right - left) * scale,
        (bottom - top) * scale,
        image::imageops::FilterType::CatmullRom,
    );
    for p in strip.iter_mut() {
        *p = 255 - (p.abs_diff(bg).min(peak) as u16 * 255 / peak as u16) as u8;
    }
    let mut canvas = image::GrayImage::from_pixel(
        strip.width() + 2 * pad,
        strip.height() + 2 * pad,
        image::Luma([255]),
    );
    image::imageops::replace(&mut canvas, &strip, pad.into(), pad.into());
    let rows = winrt(&image::DynamicImage::ImageLuma8(canvas).into_rgba8()).ok()?;
    if rows.is_empty() {
        return None;
    }
    let n = scale as i32;
    let map = |p: i32, offset: u32, max: u32| {
        ((p - pad as i32).div_euclid(n) + offset as i32).clamp(0, max as i32)
    };
    let mut result = vec![];
    for (t, [x, y, r, b]) in rows {
        let rect = [
            map(x, left, w),
            map(y, top, h),
            map(r + n - 1, left, w),
            map(b + n - 1, top, h),
        ];
        if rect[0] >= rect[2] || rect[1] >= rect[3] {
            return None;
        }
        result.push((t, rect));
    }
    Some(result)
}

// Retry only sparse scenes. Map the enlarged boxes back before merging evidence.
fn recover_small_text(img: &RgbaImage, rows: &mut Vec<Label>) {
    let (w, h) = img.dimensions();
    if rows.len() > 2
        || w > 1300
        || h > 1300
        || w * h > 1_100_000
        || rows
            .iter()
            .any(|(_, b)| b[3] - b[1] >= 16 && b[3] > h as i32 / 5)
    {
        return;
    }
    let mut gray = image::imageops::grayscale(img);
    let (lo, hi) = gray
        .iter()
        .fold((255u8, 0u8), |(lo, hi), &p| (lo.min(p), hi.max(p)));
    if hi - lo < 8 {
        return;
    }
    let dark = gray.iter().map(|&p| p as u64).sum::<u64>() * 2
        < (hi as u64 + lo as u64) * w as u64 * h as u64;
    for p in gray.iter_mut() {
        let value = if dark { hi - *p } else { *p - lo };
        *p = (value as u16 * 255 / (hi - lo) as u16) as u8;
    }
    let scale = (2600 / w.max(h)).min(3);
    let large = image::imageops::resize(
        &gray,
        w * scale,
        h * scale,
        image::imageops::FilterType::CatmullRom,
    );
    let large = image::DynamicImage::ImageLuma8(large).into_rgba8();
    if let Ok(extra) = winrt(&large) {
        let n = scale as i32;
        for (text, [l, t, r, b]) in extra {
            let rect = [l / n, t / n, (r + n - 1) / n, (b + n - 1) / n];
            if text.chars().any(char::is_alphanumeric)
                && !rows.iter().any(|(_, other)| overlap(rect, *other) > 0)
            {
                rows.push((text, rect));
            }
        }
        rows.sort_by_key(|(_, b)| (b[1], b[0]));
    }
}
fn review_button_crops(img: &RgbaImage, jobs: &[(usize, [i32; 4])], buttons: &mut [V]) {
    const GAP: u32 = 16;
    let limit = OcrEngine::MaxImageDimension().unwrap_or(2600).min(2600);
    let mut pending = jobs;
    while !pending.is_empty() {
        let mut height = GAP;
        let mut width = 0;
        let count = pending
            .iter()
            .take_while(|(_, [x, y, r, b])| {
                let tile_width = 2 * (r - x) as u32;
                let tile_height = 2 * (b - y) as u32;
                if tile_width + 2 * GAP > limit || height + tile_height + GAP > limit {
                    return false;
                }
                width = width.max(tile_width);
                height += tile_height + GAP;
                true
            })
            .count();
        let (group, rest) = pending.split_at(count.max(1));
        pending = rest;
        let enlarge = |[x, y, r, b]: [i32; 4]| {
            let crop =
                image::imageops::crop_imm(img, x as u32, y as u32, (r - x) as u32, (b - y) as u32);
            image::imageops::resize(
                &*crop,
                2 * (r - x) as u32,
                2 * (b - y) as u32,
                image::imageops::FilterType::Triangle,
            )
        };
        let matches_label = |candidate: &V, text: &str| {
            normalized(text) == normalized(candidate["text"].as_str().unwrap_or(""))
        };
        let review_single = |candidate: &mut V, rect| {
            if let Ok(rows) = winrt(&enlarge(rect)) {
                if let [(text, _)] = rows.as_slice() {
                    if !matches_label(candidate, text) {
                        candidate["alternative"] = json!(text);
                        candidate["source"] = json!("conflict");
                    }
                }
            }
        };
        if let [(index, rect)] = group {
            review_single(&mut buttons[*index], *rect);
            continue;
        }
        let mut sheet = RgbaImage::from_pixel(width + 2 * GAP, height, image::Rgba([255; 4]));
        let mut tiles = Vec::with_capacity(group.len());
        let mut top = GAP;
        for &(_, rect) in group {
            let tile = enlarge(rect);
            tiles.push([
                GAP as i32,
                top as i32,
                (GAP + tile.width()) as i32,
                (top + tile.height()) as i32,
            ]);
            image::imageops::replace(&mut sheet, &tile, GAP.into(), top.into());
            top += tile.height() + GAP;
        }
        let rows = winrt(&sheet).unwrap_or_default();
        for (&(index, rect), [left, top, right, bottom]) in group.iter().zip(tiles) {
            let mut tile_rows = rows
                .iter()
                .filter(|(_, [l, t, r, b])| *l >= left && *t >= top && *r <= right && *b <= bottom);
            let agrees = tile_rows.next().is_some_and(|(text, _)| {
                matches_label(&buttons[index], text) && tile_rows.next().is_none()
            });
            if !agrees {
                review_single(&mut buttons[index], rect);
            }
        }
    }
}

fn keep_full_label(original: &str, crop: &str, english: bool) -> bool {
    if original.chars().all(char::is_alphanumeric)
        && crop
            .chars()
            .any(|c| !c.is_alphanumeric() && !c.is_whitespace())
    {
        return true;
    }
    english
        && (!crop.chars().all(|c| c.is_ascii_alphabetic() || c == ' ')
            || (!original.is_ascii() && !original.chars().any(|c| c.is_ascii_alphabetic()))
            || (original.chars().all(|c| c.is_ascii_alphabetic())
                && !crop.eq_ignore_ascii_case(original)))
}

#[test]
fn grid_crop_does_not_degrade_clean_labels() {
    assert!(keep_full_label("江西竹", "、工西竹", false));
    assert!(keep_full_label("Close", "210se", true));
    assert!(keep_full_label("保存", "Save", true));
    assert!(!keep_full_label("So戊", "Sort", true));
    assert!(!keep_full_label("pause", "Pause", true));
}

fn dark_grid_labels(img: &RgbaImage, shapes: &[[i32; 4]], rows: &mut Vec<Label>) {
    let mut boxes = Vec::new();
    for &[x, y, r, b] in shapes {
        let (w, h) = (r - x, b - y);
        if !(60..=440).contains(&w) || !(28..=116).contains(&h) || w < 2 * h {
            continue;
        }
        let pixel = |i: i32, j: i32| img.get_pixel(i as u32, j as u32);
        let bg = pixel(x + w / 10, y + h / 4);
        if bg[0].max(bg[1]).max(bg[2]) > 132 {
            continue;
        }
        let mut bounds = [r, b, x, y];
        let mut ink = 0;
        let mut flat = 0;
        for j in y + 4..b - 5 {
            for i in x + 4..r - 4 {
                let c = pixel(i, j);
                if (0..3).all(|k| c[k].abs_diff(bg[k]) < 16) {
                    flat += 1;
                }
                if c[0].min(c[1]).min(c[2]) >= 150 {
                    ink += 1;
                    bounds = [
                        bounds[0].min(i),
                        bounds[1].min(j),
                        bounds[2].max(i + 1),
                        bounds[3].max(j + 1),
                    ];
                }
            }
        }
        let [l, t, r2, b2] = bounds;
        if flat * 10 >= (w - 8) * (h - 9) * 7
            && ink >= 25
            && b2 - t >= 8
            && b2 - t < h * 2 / 3
            && (l + r2 - x - r).abs() < w / 5
            && (t + b2 - y - b).abs() < h / 4
        {
            boxes.push(([x, y, r, b], bounds));
        }
        if boxes.len() == 48 {
            break;
        }
    }
    let all = boxes.clone();
    boxes.retain(|([x, y, r, b], _)| {
        all.iter()
            .filter(|([l, t, u, v], _)| {
                ((r - x) - (u - l)).abs() <= 5 && ((b - y) - (v - t)).abs() <= 5
            })
            .count()
            >= 3
    });
    if boxes.is_empty() {
        return;
    }
    let english = boxes
        .iter()
        .filter(|([x, y, r, b], _)| {
            rows.iter().any(|(s, rect)| {
                rect[0] >= *x
                    && rect[1] >= *y
                    && rect[2] <= *r
                    && rect[3] <= *b
                    && s.chars().filter(char::is_ascii_alphabetic).count() >= 2
            })
        })
        .count()
        * 2
        > boxes.len();
    let width = boxes
        .iter()
        .map(|(_, [l, t, r, b])| ((r - l + 4) * 38 / (b - t + 4) + 50) as u32)
        .max()
        .unwrap_or(900)
        .min(900);
    const STRIDE: u32 = 72;
    let mut sheet =
        RgbaImage::from_pixel(width, boxes.len() as u32 * STRIDE, image::Rgba([255; 4]));
    for (k, (_, [l, t, r, b])) in boxes.iter().copied().enumerate() {
        let mut crop = image::imageops::crop_imm(
            img,
            (l - 2) as u32,
            (t - 2) as u32,
            (r - l + 4) as u32,
            (b - t + 4) as u32,
        )
        .to_image();
        for p in crop.pixels_mut() {
            let v = 255 - p[0].min(p[1]).min(p[2]);
            *p = image::Rgba([v, v, v, 255]);
        }
        let scale = (38.0 / crop.height() as f32).min((width - 40) as f32 / crop.width() as f32);
        let part = image::imageops::resize(
            &crop,
            (crop.width() as f32 * scale) as u32,
            (crop.height() as f32 * scale) as u32,
            image::imageops::FilterType::Triangle,
        );
        image::imageops::replace(&mut sheet, &part, 20, STRIDE as i64 * k as i64 + 18);
    }
    let engine = if english {
        windows::Globalization::Language::CreateLanguage(&"en-US".into())
            .and_then(|lang| OcrEngine::TryCreateFromLanguage(&lang))
            .ok()
    } else {
        None
    };
    let Ok(labels) = engine
        .as_ref()
        .map_or_else(|| winrt(&sheet), |e| recognize_with(&sheet, e))
    else {
        return;
    };
    for (i, ([x, y, r, b], bounds)) in boxes.into_iter().enumerate() {
        let mut found = labels.iter().filter(|(_, rect)| {
            rect[1] / STRIDE as i32 == i as i32 && rect[3] / STRIDE as i32 == i as i32
        });
        let Some((word, _)) = found.next() else {
            continue;
        };
        if found.next().is_some() || !word.chars().any(char::is_alphanumeric) {
            continue;
        }
        let inside = |rect: [i32; 4]| rect[0] >= x && rect[1] >= y && rect[2] <= r && rect[3] <= b;
        if rows
            .iter()
            .any(|(s, a)| inside(*a) && keep_full_label(s, word, engine.is_some()))
        {
            continue;
        }
        if rows.iter().filter(|(_, a)| inside(*a)).count() > 1 {
            continue;
        }
        rows.retain(|(_, a)| !inside(*a));
        rows.push((word.clone(), bounds));
    }
}

fn analyze(app: &App, img: &RgbaImage, compare: bool, local: Option<usize>) -> V {
    let mut partial = false;
    let mut strip_used = false;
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
                None => match label_strip(img) {
                    Some(rows) => {
                        strip_used = true;
                        Ok(rows)
                    }
                    None => winrt(img),
                },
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
    if !partial && !strip_used {
        recover_small_text(img, &mut cpu);
    }
    if !partial && !strip_used {
        dark_grid_labels(img, &panels, &mut cpu);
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
    let mut review_jobs = Vec::new();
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
                review_jobs.push((buttons.len(), rect));
            }
            buttons.push(candidate)
        } else {
            text.push(annotated(*b))
        }
    }
    if !review_jobs.is_empty() {
        review_button_crops(img, &review_jobs, &mut buttons);
    }
    let review = (buttons.is_empty() && text.is_empty())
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
    if a.has("llm") {
        let state = view(
            json!({"vision":v,"screenshot":{"path":a.req("file")?,
            "width":image.width(),"height":image.height()}}),
            a,
        );
        return Ok(json!({"state":state,"elapsed_ms":times}));
    }
    Ok(json!({"vision":v,"elapsed_ms":times}))
}
#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn report_keeps_dimensions_and_visual_opt_in() {
        let s = json!({"vision":{"ocr":"ok","text":[{"text":"Ready","center":[20,30]}]},
                       "screenshot":{"path":"frame.png","width":100,"height":80}});
        let mut a = Args::default();
        a.v.insert("llm".into(), "true".into());
        let r = view(s.clone(), &a);
        assert_eq!(r["next"], "report");
        assert_eq!(r["screenshot"]["width"], 100);
        assert!(r["screenshot"]["path"].is_null());
        a.v.insert("include-image".into(), "true".into());
        assert_eq!(view(s.clone(), &a)["screenshot"]["path"], "frame.png");
        assert_eq!(view(s, &Args::default())["screenshot"]["path"], "frame.png");
    }
    #[test]
    fn report_respects_uncertainty() {
        let mut a = Args::default();
        a.v.insert("llm".into(), "true".into());
        let row = json!({"text":"Open","center":[20,30]});
        let empty = view(
            json!({"vision":{"ocr":"unavailable","review_image":true}}),
            &a,
        );
        assert_eq!(empty["next"], "image");
        let dense = view(json!({"vision":{"text":vec![row.clone();9]}}), &a);
        assert_eq!(dense["next"], "find");
        a.v.insert("find".into(), "Open".into());
        a.v.insert("fast".into(), "true".into());
        let dup = view(json!({"vision":{"buttons":[row,row]}}), &a);
        assert_eq!(dup["next"], "controls");
        let conflict = view(
            json!({"vision":{"buttons":[{"text":"Open","source":"conflict"}]}}),
            &a,
        );
        assert_eq!(conflict["next"], "image");
        assert_eq!(conflict["review_image"], true);
    }
    #[test]
    fn report_uses_controls_already_returned_when_ocr_has_no_rows() {
        let s = json!({
            "vision":{"ocr":"unavailable","review_image":true},
            "uia":{"elements":[{"index":1,"name":"Save","control_type":"Button"}]},
            "screenshot":{"path":"frame.png","width":100,"height":80}
        });
        let mut a = Args::default();
        a.v.insert("llm".into(), "true".into());
        let report = view(s.clone(), &a);
        assert_eq!(report["next"], "report");
        assert!(report["review_image"].is_null());
        a.v.insert("find".into(), "Save".into());
        assert_eq!(view(s.clone(), &a)["next"], "report");
        a.v.insert("find".into(), "Cancel".into());
        assert_eq!(view(s, &a)["next"], "image");
    }
    #[test]
    fn label_search_pairs_only_the_same_enabled_control() {
        let button = json!({"text":"Save changes","center":[70,20],"low_contrast":true});
        let control = json!({"index":2,"name":"Save  changes","runtime_id":[1,2],
            "control_type":"Button","enabled":true,"offscreen":false,"is_password":false,
            "rect":[-270,100,80,40]});
        let state = |buttons: Vec<V>, controls: Vec<V>| {
            json!({
                "vision":{"ocr":"ok","buttons":buttons,"review_image":true},
                "uia":{"elements":controls},
                "screenshot":{"origin_x":-300,"origin_y":100,"path":"frame.png"}
            })
        };
        let mut a = Args::default();
        a.v.insert("find".into(), "SAVE changes".into());
        let single = state(vec![button.clone()], vec![control.clone()]);
        let result = view(single.clone(), &a);
        assert_eq!(result["matches"], 1);
        assert_eq!(result["matched_control"], 2);
        assert_eq!(result["controls"], json!([[2, "Button", "Save  changes"]]));
        assert!(result["buttons"].is_null());
        assert!(result["text"].is_null());
        assert!(result["evidence"].is_null());
        assert_eq!(result["next"], "report");
        assert!(result["review_image"].is_null());
        assert!(result["screenshot"]["path"].is_null());

        let mut truncated = single.clone();
        truncated["uia"]["truncated"] = json!(true);
        assert!(view(truncated, &a)["matched_control"].is_null());

        let mut duplicate = control.clone();
        duplicate["index"] = json!(3);
        let overlap = view(
            state(
                vec![button.clone()],
                vec![control.clone(), duplicate.clone()],
            ),
            &a,
        );
        assert_eq!(overlap["matches"], 3);
        assert!(overlap["matched_control"].is_null());
        duplicate["rect"][0] = json!(-130);
        let mut other_button = button.clone();
        other_button["center"][0] = json!(200);
        let separated = view(
            state(vec![button, other_button], vec![control, duplicate]),
            &a,
        );
        assert_eq!(separated["matches"], 2);
        assert_eq!(separated["buttons"].as_array().unwrap().len(), 2);
        assert_eq!(separated["review_image"], true);
        assert!(separated["matched_control"].is_null());

        for (key, value) in [
            ("enabled", json!(false)),
            ("offscreen", json!(true)),
            ("is_password", json!(true)),
        ] {
            let mut state = single.clone();
            state["uia"]["elements"][0][key] = value;
            assert!(view(state, &a)["matched_control"].is_null());
        }
        let mut conflict = single;
        conflict["vision"]["buttons"][0]["alternative"] = json!("Sate changes");
        let result = view(conflict, &a);
        assert!(result["matched_control"].is_null());
        assert_eq!(result["buttons"][0][0], "Save changes");
        assert_eq!(result["review_image"], true);
    }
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
        assert_eq!(strip(&old, &old.img).unwrap(), old.rows);
        old.age = 8;
        assert!(strip(&old, &old.img).is_none());
        assert!(strip(&old, &new).is_none());
        old.age = 0;
        old.img = new.clone();
        old.img.put_pixel(2, 2, image::Rgba([0, 0, 0, 255]));
        old.img.put_pixel(2, 410, image::Rgba([0, 0, 0, 255]));
        assert_eq!(strip(&old, &new).unwrap(), old.rows[1..]);
        old.img.put_pixel(2, 150, image::Rgba([0, 0, 0, 255]));
        old.img.put_pixel(2, 240, image::Rgba([0, 0, 0, 255]));
        assert!(strip(&old, &new).is_none());
        close();
        unsafe { windows::Win32::System::WinRT::RoUninitialize() };
    }
    #[test]
    fn cached_ocr_requires_a_complete_frame_from_the_requested_engines() {
        let mut cache = json!({"digest":42,"compare":false,"gpu_on":false,
            "vision":{"ocr":"ok","ocr_backend":"winrt"}});
        assert!(cached_ocr_matches(&cache, 42, false, false));
        assert!(!cached_ocr_matches(&cache, 43, false, false));
        assert!(!cached_ocr_matches(&cache, 42, true, true));
        cache["vision"]["partial"] = json!(true);
        assert!(!cached_ocr_matches(&cache, 42, false, false));
        cache["vision"]["partial"] = json!(false);
        cache["compare"] = json!(true);
        cache["gpu_on"] = json!(true);
        assert!(!cached_ocr_matches(&cache, 42, true, true));
        cache["vision"]["ocr_backend"] = json!("winrt+directml");
        assert!(cached_ocr_matches(&cache, 42, true, true));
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
fn matching_controls<'a>(ocr_rows: &[&'a V], controls: &[&V], screenshot: &V) -> Vec<(&'a V, i64)> {
    let Some(origin_x) = screenshot["origin_x"].as_i64() else {
        return Vec::new();
    };
    let Some(origin_y) = screenshot["origin_y"].as_i64() else {
        return Vec::new();
    };
    let mut by_name: HashMap<String, Vec<(i64, [i64; 4])>> = HashMap::new();
    for control in controls {
        if control["enabled"] != true
            || control["offscreen"] != false
            || control["is_password"] != false
            || control["runtime_id"].is_null()
            || !matches!(
                control["control_type"].as_str(),
                Some(
                    "Button"
                        | "CheckBox"
                        | "ComboBox"
                        | "Hyperlink"
                        | "ListItem"
                        | "MenuItem"
                        | "RadioButton"
                        | "TabItem"
                        | "TreeItem"
                )
            )
        {
            continue;
        }
        let (Some(name), Some(index), Some(rect)) = (
            control["name"].as_str(),
            control["index"].as_i64(),
            control["rect"].as_array(),
        ) else {
            continue;
        };
        let [left, top, width, height] = rect.as_slice() else {
            continue;
        };
        let (Some(left), Some(top), Some(width), Some(height)) =
            (left.as_i64(), top.as_i64(), width.as_i64(), height.as_i64())
        else {
            continue;
        };
        by_name
            .entry(control_label(name))
            .or_default()
            .push((index, [left, top, left + width, top + height]));
    }
    let mut matches = HashMap::new();
    for row in ocr_rows {
        let Some(label) = row["text"].as_str().filter(|s| !s.trim().is_empty()) else {
            continue;
        };
        let label = control_label(label);
        let Some(x) = row["center"][0].as_i64() else {
            continue;
        };
        let Some(y) = row["center"][1].as_i64() else {
            continue;
        };
        let x = x + origin_x;
        let y = y + origin_y;
        let Some(named) = by_name.get(&label) else {
            continue;
        };
        let mut candidates = named
            .iter()
            .filter_map(|&(index, [left, top, right, bottom])| {
                (x >= left && x < right && y >= top && y < bottom).then_some(index)
            })
            .peekable();
        let Some(first) = candidates.next() else {
            continue;
        };
        let unique = candidates.peek().is_none();
        for index in std::iter::once(first).chain(candidates) {
            // A second candidate on either side makes the pairing ambiguous.
            matches
                .entry(index)
                .and_modify(|matched| *matched = None)
                .or_insert(unique.then_some(*row));
        }
    }
    matches
        .into_iter()
        .filter_map(|(index, row)| row.map(|row| (row, index)))
        .collect()
}

pub(super) fn control_label(text: &str) -> String {
    text.split_whitespace()
        .collect::<Vec<_>>()
        .join(" ")
        .to_lowercase()
}

fn compact_report(a: &Args) -> bool {
    a.has("llm") || a.has("delta") || a.get("find").is_some()
}

fn view(mut s: V, a: &Args) -> V {
    let query = control_label(a.get("find").unwrap_or(""));
    if compact_report(a) {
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
        if s["uia"]["truncated"] == true {
            out["truncated"] = json!(true);
        }
        let mut count = 0;
        let mut conflict = false;
        let mut low_contrast = 0;
        let mut ocr_rows = Vec::new();
        let mut control_rows = Vec::new();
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
                if !query.is_empty()
                    && !control_label(t).contains(&query)
                    && !control_label(alt).contains(&query)
                {
                    continue;
                }
                if p["source"] == "conflict" || !alt.is_empty() {
                    conflict = true
                }
                if p["low_contrast"] == true {
                    low_contrast += 1;
                }
                if !query.is_empty() {
                    if controls {
                        control_rows.push(p);
                    } else {
                        ocr_rows.push(p);
                    }
                }
                if !controls && !query.is_empty() && !p["source"].is_null() && rows.len() < cap {
                    let entries = out
                        .as_object_mut()
                        .unwrap()
                        .entry("evidence")
                        .or_insert(json!([]));
                    let mut evidence = json!([p["source"], p["center"][0], p["center"][1]]);
                    if !alt.is_empty() {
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
            let paired = matching_controls(&ocr_rows, &control_rows, &s["screenshot"]);
            count -= paired.len();
            for (row, _) in &paired {
                if row["low_contrast"] == true {
                    low_contrast -= 1;
                }
            }
            if let [(_, index)] = paired.as_slice() {
                if count == 1 && !conflict && out["truncated"] != true && v["partial"] != true {
                    out["matched_control"] = json!(index);
                    let fields = out.as_object_mut().unwrap();
                    for key in ["buttons", "text", "evidence"] {
                        fields.remove(key);
                    }
                }
            }
            out["matches"] = json!(count)
        }
        conflict |= low_contrast > 0;
        let ambiguous = conflict
            || v["partial"] == true
            || (query.is_empty() && v["review_image"] == true)
            || (!query.is_empty() && count != 1);
        let has_ocr_rows = !out["text"].is_null() || !out["buttons"].is_null();
        let usable_controls =
            !has_ocr_rows && !out["controls"].is_null() && (query.is_empty() || count == 1);
        if (ambiguous && !usable_controls) || out["truncated"] == true {
            out["review_image"] = json!(true)
        }
        out["next"] = json!(if usable_controls {
            "report"
        } else if conflict || count == 0 && query.is_empty() {
            "image"
        } else if out["truncated"] == true {
            "find"
        } else if ambiguous && a.has("fast") {
            "controls"
        } else if ambiguous {
            "image"
        } else {
            "report"
        });
        if !a.has("include-image") && !a.has("save-screenshot") && out["next"] != "image" {
            if let Some(meta) = out.get_mut("screenshot").and_then(V::as_object_mut) {
                meta.remove("path");
            }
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

fn cached_ocr_matches(cache: &V, digest: u64, compare_engines: bool, gpu_on: bool) -> bool {
    cache["digest"] == digest
        && cache["vision"]["ocr"] == "ok"
        && cache["vision"]["partial"] != true
        && cache["compare"] == compare_engines
        && cache["gpu_on"] == gpu_on
        && (!compare_engines || cache["vision"]["ocr_backend"] == "winrt+directml")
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
    fn save_observation_image(
        &self,
        id: usize,
        a: &Args,
        image: &RgbaImage,
        digest: &V,
    ) -> R<PathBuf> {
        let metadata = self.cached(id);
        let path = metadata.with_extension("png");
        let export = if let Some(dest) = a.get("save-screenshot") {
            let target = env::current_dir()?.join(dest);
            if !target
                .extension()
                .is_some_and(|e| e.eq_ignore_ascii_case("png"))
                || target.starts_with(&self.dir)
            {
                return err("invalid_screenshot_path");
            }
            Some(target)
        } else {
            None
        };

        let mut cached = read(&metadata)
            .ok()
            .filter(V::is_object)
            .unwrap_or_else(|| json!({}));
        if cached["png_digest"] != *digest || !path.is_file() {
            // Invalidate the previous binding before replacing the image.
            if !cached["png_digest"].is_null() {
                cached["png_digest"] = V::Null;
                write(&metadata, &cached)?;
            }
            self.store_capture(image, &path)?;
            cached["png_digest"] = digest.clone();
            let data = serde_json::to_vec(&cached)?;
            if cache::trim(&self.dir, &metadata, data.len() as u64).is_ok() {
                let _ = write_bytes(&metadata, &data);
            }
        }
        if let Some(target) = export {
            fs::create_dir_all(target.parent().unwrap())?;
            fs::copy(&path, &target)?;
            return Ok(target);
        }
        Ok(path)
    }

    pub fn scan(&self, id: usize, a: &Args) -> R<(V, Option<RgbaImage>)> {
        self.scan_frame(id, a, false)
    }
    fn scan_frame(&self, id: usize, a: &Args, preview: bool) -> R<(V, Option<RgbaImage>)> {
        self.require()?;
        let win = desktop::info(id)?;
        let mut s = json!({"window":win,"observation_id":now().to_string()});
        let mut image = None;
        if !a.has("no-screenshot") {
            if desktop::fg() != id {
                return err("activation_failed");
            }
            let (x, y, img) = desktop::capture(&win)?;
            if desktop::fg() != id || desktop::info(id)?["rect"] != win["rect"] {
                return err("stale_observation");
            }
            let compare = a.has("compare") || a.get("find").is_some();
            let mut hash = DefaultHasher::new();
            img.as_raw().hash(&mut hash);
            img.dimensions().hash(&mut hash);
            let digest = hash.finish();
            s["screenshot"] =
                json!({"width":img.width(),"height":img.height(),"origin_x":x,"origin_y":y});
            s["digest"] = json!(digest);
            if preview {
                self.require()?;
                return Ok((s, Some(img)));
            }
            let prev = read(&self.cached(id)).unwrap_or_default();
            let ocr = !a.has("no-text") && !a.has("no-vision");
            let gpu_on = self.cfg["gpu_ocr"] == "on";
            let compare_engines = compare && gpu_on;
            let reusable = cached_ocr_matches(&prev, digest, compare_engines, gpu_on);
            let vision = if !ocr {
                None
            } else if reusable {
                Some(prev["vision"].clone())
            } else {
                Some(analyze(
                    self,
                    &img,
                    compare_engines,
                    (!compare && a.has("local-ocr")).then_some(id),
                ))
            };
            if let Some(mut vision) = vision {
                if vision["partial"] != true && !reusable {
                    let cache = json!({"digest":digest,"png_digest":prev["png_digest"],
                        "compare":compare_engines,"gpu_on":gpu_on,"vision":vision});
                    let dest = self.cached(id);
                    if let Ok(data) = serde_json::to_vec(&cache) {
                        if cache::trim(&self.dir, &dest, data.len() as u64).is_ok() {
                            let _ = write_bytes(&dest, &data);
                        }
                    }
                }
                // WinRT-only searches share the OCR cache with the overview.
                // Add the source to the response without changing the cached rows.
                if compare && !compare_engines {
                    for section in ["buttons", "text"] {
                        for row in vision[section].as_array_mut().into_iter().flatten() {
                            row.as_object_mut()
                                .unwrap()
                                .entry("source")
                                .or_insert(json!("winrt"));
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
                let cache = json!({"digest":digest,"png_digest":prev["png_digest"]});
                if cache::trim(&self.dir, &dest, cache.to_string().len() as u64).is_ok() {
                    let _ = write(&dest, &cache);
                }
            }
            image = Some(img);
        }
        if !a.has("fast") && !a.has("no-text") && self.cfg["uia_enabled"] == true {
            s["uia"] = access::tree(id, a, &self.cfg)
                .unwrap_or_else(|_| json!({"available":false,"elements":[]}))
        }
        self.require()?;
        Ok((s, image))
    }

    pub(super) fn observation_identity(s: &V) -> V {
        // Keep action identity independently of evictable PNG and OCR data.
        let mut identity = json!({"window":s["window"],"observation_id":s["observation_id"],"screenshot":s["screenshot"],"digest":s["digest"]});
        if let Some(nodes) = s["uia"]["elements"].as_array() {
            identity["uia"] = json!({"elements":nodes.iter().map(|n|json!({"index":n["index"],"name":n["name"],"runtime_id":n["runtime_id"],"path":n["path"]})).collect::<Vec<_>>()});
        }
        identity
    }
    pub(super) fn action_preview(&self, id: usize, width: u32, delay: u64) -> R<V> {
        let old = read(&self.path(id))?;
        let mut remaining = delay;
        while remaining > 0 {
            self.require()?;
            if desktop::fg() != id {
                return err("activation_failed");
            }
            let slice = remaining.min(15);
            ms(slice);
            remaining -= slice;
        }
        let opts = Args::default();
        let start = Instant::now();
        let mut last = None;
        let (state, image, stable) = loop {
            for _ in 0..2 {
                self.require()?;
                ms(15);
            }
            let (s, frame) = self.scan_frame(id, &opts, true)?;
            if ["pid", "rect", "class_name"].iter().any(|k| s["window"][k] != old["window"][k]) {
                return err("stale_observation");
            }
            let img = frame.ok_or("no_screenshot")?;
            let sample = image::imageops::resize(&img, 48, 30, image::imageops::FilterType::Nearest);
            let stable = last.as_ref().is_some_and(|prev| preview_stable(prev, &sample));
            let elapsed = start.elapsed().as_millis();
            if (stable && (s["digest"] != old["digest"] || elapsed >= 180)) || elapsed >= 550 {
                break (s, img, stable);
            }
            last = Some(sample);
        };
        let w = width.min(image.width());
        let h = ((image.height() as f64 * w as f64 / image.width() as f64).round() as u32).max(1);
        let thumb = image::imageops::thumbnail(&image, w, h);
        let path = self.dir.join(format!("preview-{id}.png"));
        self.require()?;
        self.store_capture(&thumb, &path)?;
        self.require()?;
        write(&self.path(id), &Self::observation_identity(&state))?;
        let mut result = json!({"ok":true,"path":path,"window":id,"width":w,"height":h,
            "source_width":image.width(),"source_height":image.height(),
            "observation_id":state["observation_id"],"stable":stable,
            "changed":state["digest"]!=old["digest"]});
        if stable && self.cfg["page_memory"] == true {
            if let Some(candidate) = memory::visual(&state["window"], &image) {
                result["page"] = memory::observe(self, id, &state["window"]["pid"], candidate)
                    .unwrap_or_else(|_| json!({"unavailable":true}));
                result["page"]["kind"] = json!("visual");
            }
        }
        Ok(result)
    }
    fn page_ready(previous: &Option<(Vec<i32>, Vec<String>)>, key: &[i32], lines: &[String]) -> bool {
        previous.as_ref().is_some_and(|(last, text)| last == key && text == lines)
            && lines.len() >= 3
            && lines.iter().map(|s| s.chars().count()).sum::<usize>() >= 32
    }
    fn browser_read(&self, id: usize, a: &Args) -> R<Option<V>> {
        if !a.has("fast") || !a.has("llm") || self.cfg["uia_enabled"] != true
            || ["find", "probe", "compare", "page-region", "delta", "base-id",
                "include-image", "save-screenshot", "local-ocr"].iter().any(|k| a.get(k).is_some())
        {
            return Ok(None);
        }
        let win = desktop::info(id)?;
        let exe = win["exe"].as_str().unwrap_or("").rsplit(['/', '\\']).next().unwrap_or("");
        if !matches!(exe.to_ascii_lowercase().as_str(), "msedge.exe" | "chrome.exe" | "brave.exe" | "firefox.exe") {
            return Ok(None);
        }
        let start = Instant::now();
        let mut previous = None;
        loop {
            self.require()?;
            if desktop::fg() != id {
                return err("activation_failed");
            }
            let data = access::document_text(id);
            self.require()?;
            let after = desktop::info(id)?;
            if desktop::fg() != id || ["pid", "rect", "title", "class_name"].iter().any(|k| win[k] != after[k]) {
                return err("stale_observation");
            }
            if let Ok((key, lines, truncated)) = data {
                if Self::page_ready(&previous, &key, &lines) {
                    let [x,y,w,h] = desktop::capture_rect(&win)?;
                    let state = json!({"window":win,"observation_id":now().to_string(),
                        "screenshot":{"width":w,"height":h,"origin_x":x,"origin_y":y},
                        "source":"uia_document","next":"text","text":lines,
                        "truncated":truncated,"read_ms":start.elapsed().as_millis()});
                    write(&self.path(id), &Self::observation_identity(&state))?;
                    return Ok(Some(json!({"state":state})));
                }
                previous = Some((key, lines));
            } else {
                previous = None;
            }
            if start.elapsed() >= Duration::from_millis(950) {
                return Ok(None);
            }
            for _ in 0..5 {
                self.require()?;
                ms(15);
            }
        }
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
            Some(diagnostics::trace("focus", || desktop::activate(self, id))?)
        } else {
            None
        };
        if let Some(report) = self.browser_read(id,a)? {
            return Ok(report);
        }
        let (mut state, image) = self.scan(id, a)?;
        let page = if let Some(spec) = a.get("page-region") {
            if self.cfg["page_memory"] != true {
                return err("page_memory_disabled");
            }
            if a.has("probe") || a.get("find").is_some() {
                return err("invalid_argument");
            }
            Some(memory::button(&state["window"], image.as_ref().ok_or("no_screenshot")?, spec)?)
        } else if self.cfg["page_memory"] == true && !a.has("probe") && a.get("find").is_none()
        {
            memory::summary(&state).or_else(|| {
                if a.has("no-text") {
                    memory::visual(&state["window"], image.as_ref()?)
                } else {
                    None
                }
            })
        } else {
            None
        };
        if compact_report(a) {
            if let Some(nodes) = state
                .get_mut("uia")
                .and_then(|u| u["elements"].as_array_mut())
            {
                nodes.sort_by_key(|n| n["focused"] != true);
            }
        }
        let mut identity = Self::observation_identity(&state);
        if self.root.join("lab/manifest.json").is_file()
            && state["uia"]["truncated"] == false
            && a.get("find").is_none()
        {
            let mut buttons = serde_json::Map::new();
            for n in state["uia"]["elements"]
                .as_array()
                .into_iter()
                .flatten()
                .filter(|n| n["control_type"] == "Button")
            {
                if let Some(name) = n["name"].as_str().filter(|s| !s.trim().is_empty()) {
                    buttons
                        .entry(name)
                        .and_modify(|v| *v = V::Null)
                        .or_insert_with(|| json!({"index":n["index"],"rect":n["rect"]}));
                }
            }
            identity["buttons"] = V::Object(buttons);
        }
        let mut s = view(state, a);
        if let Some(method) = activation {
            if desktop::fg() != id {
                return err("activation_failed");
            }
            s["activation"] = json!(method);
        }
        if let Some(image) = image {
            if !compact_report(a)
                || a.has("include-image")
                || a.has("save-screenshot")
                || s["next"] == "image"
            {
                let path =
                    json!(self.save_observation_image(id, a, &image, &identity["digest"])?);
                s["screenshot"]["path"] = path.clone();
                identity["screenshot"]["path"] = path;
            }
        }
        self.require()?;
        if !a.has("probe") {
            write(&self.path(id), &identity)?;
            if let Some(candidate) = page {
                let visual = candidate.2 == "visual1";
                s["page"] = memory::observe(self, id, &identity["window"]["pid"], candidate)
                    .unwrap_or_else(|_| json!({"unavailable":true}));
                if visual {
                    s["page"]["kind"] = json!("visual");
                } else if let Some(spec) = a.get("page-region") {
                    if let Some(id) = s["page"]["id"].as_str() {
                        let token = format!("{spec}:{id}");
                        s["page"]["kind"] = json!("button");
                        s["page"]["verify"] = json!(token);
                    }
                }
            }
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
