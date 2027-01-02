use super::*;
use image::RgbaImage;
use ort::{session::Session, value::Tensor};
use windows::Win32::Graphics::{Direct3D::D3D_FEATURE_LEVEL_11_0, Direct3D12::*, Dxgi::*};
fn adapters() -> R<Vec<V>> {
    unsafe {
        let f: IDXGIFactory1 = CreateDXGIFactory1()?;
        let mut out = vec![];
        for i in 0..64 {
            let Ok(adapter) = f.EnumAdapters1(i) else {
                break;
            };
            let d = adapter.GetDesc1()?;
            if d.Flags & 3 != 0 {
                continue;
            }
            let mut device: Option<ID3D12Device> = None;
            if D3D12CreateDevice(&adapter, D3D_FEATURE_LEVEL_11_0, &mut device).is_err() {
                continue;
            }
            let Some(device) = device else { continue };
            let mut arch = D3D12_FEATURE_DATA_ARCHITECTURE::default();
            if device
                .CheckFeatureSupport(
                    D3D12_FEATURE_ARCHITECTURE,
                    (&mut arch as *mut D3D12_FEATURE_DATA_ARCHITECTURE).cast(),
                    std::mem::size_of_val(&arch) as u32,
                )
                .is_err()
                || arch.UMA.as_bool()
            {
                continue;
            }
            out.push(json!({"device_id":i,"name":string(&d.Description),"vram_mib":d.DedicatedVideoMemory/1048576}))
        }
        Ok(out)
    }
}
pub fn probe(cfg: &V) -> R<V> {
    let best = adapters()
        .unwrap_or_default()
        .into_iter()
        .max_by_key(|a| a["vram_mib"].as_u64())
        .unwrap_or_default();
    let ok = best["vram_mib"].as_u64().unwrap_or(0) >= 2048;
    Ok(
        json!({"eligible":ok,"gpu":best,"minimum_vram_mib":2048,"fallback":"winrt","preference":cfg["gpu_ocr"],"ask_user":ok&&cfg["gpu_ocr"]=="ask"}),
    )
}
struct Models {
    det: Session,
    rec: Session,
    chars: Vec<String>,
    previous: std::collections::HashMap<[u8; 32], Vec<vision::Label>>,
}

fn batch_key(img: &RgbaImage, group: &[[i32; 4]]) -> [u8; 32] {
    use sha2::{Digest, Sha256};
    let mut hash = Sha256::new();
    let stride = img.width() as usize * 4;
    for &[x, y, r, b] in group {
        for coord in [x, y, r, b] {
            hash.update(coord.to_le_bytes());
        }
        for row in y..b {
            let offset = row as usize * stride;
            hash.update(&img.as_raw()[offset + x as usize * 4..offset + r as usize * 4]);
        }
    }
    hash.finalize().into()
}
thread_local! {static MODEL:std::cell::RefCell<Option<Models>>=const{std::cell::RefCell::new(None)};}
fn load(root: &Path) -> R<Models> {
    let path = root.join("gpu");
    let dll = path.join("onnxruntime.dll");
    if !dll.is_file() {
        return err("gpu_files_missing");
    }
    let v = probe(&V::Null)?;
    if v["eligible"] != true {
        return err("gpu_ineligible");
    }
    let id = v["gpu"]["device_id"].as_i64().unwrap() as i32;
    ort::init_from(&dll)?.commit();
    let create = |kind: &str| -> R<Session> {
        Ok(Session::builder()?
            .with_memory_pattern(false)?
            .with_intra_threads(1)?
            .with_execution_providers([ort::ep::DirectML::default()
                .with_device_id(id)
                .build()
                .error_on_failure()])?
            .commit_from_file(path.join(format!("PP-OCRv6_{kind}_small.onnx")))?)
    };
    let rec = create("rec")?;
    let det = create("det")?;
    let mut chars = vec![String::new()];
    chars.extend(
        rec.metadata()?
            .custom("character")
            .ok_or("missing_dictionary")?
            .lines()
            .map(str::to_owned),
    );
    chars.push(" ".into());
    Ok(Models {
        det,
        rec,
        chars,
        previous: Default::default(),
    })
}
fn input(img: &RgbaImage, w: usize, h: usize, pad: usize) -> Vec<f32> {
    let scaled = image::imageops::resize(
        img,
        w as u32,
        h as u32,
        image::imageops::FilterType::Triangle,
    );
    let mut data = vec![0.; 3 * h * pad];
    for (i, p) in scaled.pixels().enumerate() {
        for c in 0..3 {
            data[(c * h + i / w) * pad + i % w] = p[2 - c] as f32 / 127.5 - 1.
        }
    }
    data
}
fn boxes(map: &[f32], w: usize, h: usize, img: &RgbaImage) -> Vec<[i32; 4]> {
    let mut seen = vec![false; w * h];
    let mut result = vec![];
    for i in 0..w * h {
        if seen[i] || map[i] < 0.3 {
            continue;
        }
        let mut todo = vec![i];
        seen[i] = true;
        let (mut x, mut y, mut r, mut b) = (i % w, i / w, i % w, i / w);
        let mut count = 0;
        let mut total = 0.;
        while let Some(j) = todo.pop() {
            x = x.min(j % w);
            r = r.max(j % w);
            y = y.min(j / w);
            b = b.max(j / w);
            count += 1;
            total += map[j];
            for n in [j.wrapping_sub(1), j + 1, j.wrapping_sub(w), j + w] {
                if n < w * h && !seen[n] && map[n] >= 0.3 && (n % w).abs_diff(j % w) <= 1 {
                    seen[n] = true;
                    todo.push(n)
                }
            }
        }
        if count < 10 || total / (count as f32) < 0.5 || b - y < 2 || r - x < 2 {
            continue;
        }
        let pad = (((b - y + 1) * (r - x + 1)) as f32 * 0.8 / (b - y + r - x + 2) as f32).round()
            as usize;
        let sx = |v: usize| (v.min(w) * img.width() as usize / w) as i32;
        let sy = |v: usize| (v.min(h) * img.height() as usize / h) as i32;
        result.push([
            sx(x.saturating_sub(pad)),
            sy(y.saturating_sub(pad)),
            sx(r + pad + 1),
            sy(b + pad + 1),
        ]);
        if result.len() > 512 {
            return vec![];
        }
    }
    result
}
#[cfg(test)]
fn scalar_top_class(logits: &[f32]) -> (usize, f32) {
    let (mut index, mut best) = (0, logits[0]);
    for (j, &v) in logits.iter().enumerate() {
        if v > best {
            index = j;
            best = v;
        }
    }
    (index, best)
}

fn top_class(logits: &[f32]) -> (usize, f32) {
    let (mut index, mut best) = (0, logits[0]);
    let (blocks, tail) = logits.as_chunks::<64>();
    for (block, values) in blocks.iter().enumerate() {
        // Non-short-circuit comparison lets LLVM test multiple scores at once.
        if values.iter().fold(false, |hit, &v| hit | (v > best)) {
            for (j, &v) in values.iter().enumerate() {
                if v > best {
                    index = block * 64 + j;
                    best = v;
                }
            }
        }
    }
    for (j, &v) in tail.iter().enumerate() {
        if v > best {
            index = blocks.len() * 64 + j;
            best = v;
        }
    }
    (index, best)
}

#[test]
fn top_class_matches_scalar() {
    let mut seed = 8431u32;
    for n in [1, 63, 64, 65, 128, 129, 8195] {
        let mut scores = vec![0.0; n];
        for i in (0..n).rev().step_by(17) {
            scores[i] = 1.0;
            assert_eq!(top_class(&scores), (i, 1.0));
        }
        scores[n - 1] = 2.0;
        assert_eq!(top_class(&scores), (n - 1, 2.0));
        for _ in 0..64 {
            for score in &mut scores {
                seed = seed.wrapping_mul(1664525).wrapping_add(1013904223);
                *score = (seed >> 20) as f32 - 2048.0;
            }
            assert_eq!(top_class(&scores), scalar_top_class(&scores));
        }
    }
}

impl Models {
    fn run(
        &mut self,
        img: &RgbaImage,
        decode: impl Fn(&[f32]) -> (usize, f32),
    ) -> R<Vec<vision::Label>> {
        let scale = if img.width().max(img.height()) > 1600 {
            1600. / img.width().max(img.height()) as f32
        } else {
            1.
        };
        let dim = |v: u32| ((v as f32 * scale / 32.).round() as usize).max(1) * 32;
        let (w, h) = (dim(img.width()), dim(img.height()));
        let test = Tensor::from_array(([1, 3, h, w], input(img, w, h, w)))?;
        let out = self.det.run(ort::inputs![test])?;
        let (_, map) = out[0].try_extract_tensor::<f32>()?;
        if map.len() != w * h {
            return err("unsupported_detector");
        }
        let mut regions = boxes(map, w, h, img);
        regions.retain(|[x, y, r, b]| r > x && b > y);
        let mut results = vec![];
        let mut previous = std::mem::take(&mut self.previous);
        let mut current = std::collections::HashMap::new();
        for group in regions.chunks(8) {
            let key = batch_key(img, group);
            if let Some(labels) = previous.remove(&key) {
                results.extend_from_slice(&labels);
                current.insert(key, labels);
                continue;
            }
            let start = results.len();
            let width = group
                .iter()
                .map(|[x, y, r, b]| (r - x) * 48 / (b - y))
                .max()
                .unwrap_or(320)
                .clamp(320, 1024) as usize;
            let mut buf = Vec::with_capacity(group.len() * 3 * 48 * width);
            for &[x, y, r, b] in group {
                let crop = image::imageops::crop_imm(
                    img,
                    x as u32,
                    y as u32,
                    (r - x) as u32,
                    (b - y) as u32,
                )
                .to_image();
                let cw = (crop.width() * 48 / crop.height()).clamp(1, width as u32) as usize;
                buf.extend(input(&crop, cw, 48, width))
            }
            let tensor = Tensor::from_array(([group.len(), 3, 48, width], buf))?;
            let res = self.rec.run(ort::inputs![tensor])?;
            let (shape, probs) = res[0].try_extract_tensor::<f32>()?;
            if shape.len() != 3 || shape[0] != group.len() as i64 || shape[1] <= 0 || shape[2] <= 0
            {
                return err("unsupported_recognizer");
            }
            let classes = shape[2] as usize;
            let compact = res.keys().next() == Some("slidehand_top1");
            if compact != (classes == 2) {
                return err("unsupported_recognizer");
            }
            for (rect, row) in group
                .iter()
                .zip(probs.chunks_exact(shape[1] as usize * classes))
            {
                let mut text = String::new();
                let mut last = 0;
                let mut score = 0.;
                let mut count = 0;
                for logits in row.chunks_exact(classes) {
                    let (index, best) = if compact {
                        let [id, score] = [logits[0], logits[1]];
                        if id.fract() != 0.0
                            || id < 0.0
                            || id as usize >= self.chars.len()
                            || !(0.0..=1.0).contains(&score)
                        {
                            return err("invalid_top1");
                        }
                        (id as usize, score)
                    } else {
                        decode(logits)
                    };
                    if index != 0 && index != last {
                        if let Some(ch) = self.chars.get(index) {
                            text.push_str(ch);
                            score += best;
                            count += 1
                        }
                    }
                    last = index;
                }
                if !text.trim().is_empty() && score >= count as f32 * 0.55 {
                    results.push((text.trim().into(), *rect))
                }
            }
            current.insert(key, results[start..].to_vec());
        }
        self.previous = current;
        Ok(results)
    }
}
pub fn recognize(root: &Path, img: &RgbaImage) -> R<Vec<vision::Label>> {
    MODEL.with(|m| {
        let mut slot = m.borrow_mut();
        if slot.is_none() {
            *slot = Some(load(root)?)
        }
        slot.as_mut().unwrap().run(img, top_class)
    })
}
pub fn close() {
    MODEL.with(|m| drop(m.borrow_mut().take()));
}

#[test]
fn batch_tracks_only_ordered_recognition_inputs() {
    let mut img = RgbaImage::new(10, 10);
    let group = [[1, 1, 4, 4], [5, 5, 9, 9]];
    let key = batch_key(&img, &group);
    img.get_pixel_mut(4, 4)[0] = 1;
    assert_eq!(batch_key(&img, &group), key);
    assert_ne!(batch_key(&img, &[group[1], group[0]]), key);
    img.get_pixel_mut(8, 8)[0] = 1;
    assert_ne!(batch_key(&img, &group), key);
}

#[test]
#[ignore = "requires the extracted GPU package in target/gpu-bench and DirectML"]
fn gpu_bench() {
    let root = Path::new("target/gpu-bench");
    let tile = image::open("../assets/ocr-check.png").unwrap().to_rgba8();
    let mut page = RgbaImage::from_pixel(1280, 800, image::Rgba([255; 4]));
    for y in (0..800).step_by(tile.height() as usize + 12) {
        for x in (0..1280).step_by(tile.width() as usize + 24) {
            image::imageops::overlay(&mut page, &tile, x, y);
        }
    }
    for img in [&tile, &page] {
        let baseline = recognize(root, img).unwrap();
        assert!(baseline.iter().any(|(s, _)| s.contains("123")));
        let mut times = Vec::new();
        for _ in 0..21 {
            let start = std::time::Instant::now();
            let labels = recognize(root, img).unwrap();
            times.push(start.elapsed());
            assert_eq!(labels, baseline);
        }
        times.sort();
        println!(
            "{:?} labels={} median={:?} p95={:?}",
            img.dimensions(),
            baseline.len(),
            times[10],
            times[19]
        );
    }
    // Change the margin each frame to defeat whole-image reuse.
    let mut samples = [Vec::new(), Vec::new()];
    let mut moving = page.clone();
    for frame in 0..11 {
        for y in 0..moving.height() {
            moving.put_pixel(0, y, image::Rgba([frame * 5, 0, 0, 255]));
        }
        let mut reference = Vec::new();
        for (mode, times) in samples.iter_mut().enumerate() {
            if mode == 0 {
                MODEL.with(|m| m.borrow_mut().as_mut().unwrap().previous.clear());
            }
            moving.put_pixel(0, 0, image::Rgba([frame, mode as u8, 0, 255]));
            let start = std::time::Instant::now();
            let output = recognize(root, &moving).unwrap();
            times.push(start.elapsed());
            if mode == 0 {
                reference = output;
            } else {
                assert_eq!(reference, output);
            }
        }
    }
    for times in &mut samples {
        times.sort();
    }
    println!(
        "moving margin median full={:?} reuse={:?}",
        samples[0][5], samples[1][5]
    );
    let mut changed = page.clone();
    for y in 0..tile.height() {
        for x in 0..tile.width() {
            changed.put_pixel(x, y, image::Rgba([255; 4]));
        }
    }
    let expected = recognize(root, &changed).unwrap();
    assert_ne!(expected, recognize(root, &page).unwrap());
    MODEL.with(|m| m.borrow_mut().as_mut().unwrap().previous.clear());
    assert_eq!(expected, recognize(root, &changed).unwrap());
}
#[test]
#[ignore = "requires DirectML and the extracted 0.5.0 addon in target/gpu-compact"]
fn gpu_pressure() {
    use image::imageops::{crop_imm, overlay, resize, FilterType};
    let root = Path::new("target/gpu-compact");
    let mut models = load(root).unwrap();
    let tile = image::open("../assets/ocr-check.png").unwrap().to_rgba8();
    let mut reversed = tile.clone();
    for (from, to) in [(234, 300), (300, 234)] {
        overlay(
            &mut reversed,
            &crop_imm(&tile, from, 40, 33, 64).to_image(),
            to,
            40,
        );
    }
    let tiles = [tile, reversed].map(|im| resize(&im, 256, 96, FilterType::Triangle));
    for mode in ["margin", "one", "all"] {
        let mut page = RgbaImage::from_pixel(1536, 768, image::Rgba([255; 4]));
        let mut timings = [Vec::new(), Vec::new()];
        let mut correct = 0;
        let mut labels = 0;
        for frame in 0..=24 {
            let mut expected = [false; 48];
            for (i, reverse) in expected.iter_mut().enumerate() {
                *reverse = match mode {
                    "one" => i == 19 && frame % 2 == 1,
                    "all" => (frame + i) % 2 == 1,
                    _ => false,
                };
                overlay(
                    &mut page,
                    &tiles[*reverse as usize],
                    (i % 6 * 256) as i64,
                    (i / 6 * 96) as i64,
                );
            }
            for y in 0..768 {
                page.put_pixel(0, y, image::Rgba([frame as u8 * 9, 0, 0, 255]));
            }
            let mut run = |index: usize| {
                if index == 1 || mode == "all" {
                    models.previous.clear();
                }
                let start = std::time::Instant::now();
                let result = if index == 1 {
                    models.run(&page, scalar_top_class)
                } else {
                    models.run(&page, top_class)
                }
                .unwrap();
                if frame > 0 {
                    timings[index].push(start.elapsed());
                }
                result
            };
            let (cached, full) = if mode == "all" && frame % 2 == 1 {
                let full = run(1);
                (run(0), full)
            } else {
                (run(0), run(1))
            };
            assert_eq!(cached, full, "{mode} frame {frame}");
            if frame == 0 {
                continue;
            }
            labels += full.len();
            let mut hits = [false; 48];
            for (s, [x, y, r, b]) in full {
                let i = ((x + r) / 512 + (y + b) / 192 * 6) as usize;
                hits[i] |= s.replace(' ', "") == if expected[i] { "TEST321" } else { "TEST123" };
            }
            correct += hits.iter().filter(|&&hit| hit).count();
        }
        println!("{mode} labels={labels} exact={correct}/1152");
        for (name, mut samples) in ["reuse", "full"].into_iter().zip(timings) {
            samples.sort();
            println!(
                "{name} median={:?} p95={:?} worst={:?}",
                (samples[11] + samples[12]) / 2,
                samples[22],
                samples[23]
            );
        }
        assert_eq!(labels, 24 * 48, "{mode}: unexpected label count");
        assert_eq!(correct, 24 * 48, "{mode}: incorrect text or position");
    }
}

#[test]
#[ignore = "extract GPU 0.4.0 into target/gpu-bench and 0.5.0 into target/gpu-compact"]
fn gpu_compare_graphs() {
    let mut models = [
        load(Path::new("target/gpu-bench")).unwrap(),
        load(Path::new("target/gpu-compact")).unwrap(),
    ];
    let tile = image::open("../assets/ocr-check.png").unwrap().to_rgba8();
    for (cols, rows) in [(1, 1), (6, 8)] {
        let tile = image::imageops::resize(&tile, 256, 96, image::imageops::FilterType::Triangle);
        let mut page = RgbaImage::new(cols * 256, rows * 96);
        for col in 0..cols {
            for row in 0..rows {
                image::imageops::overlay(&mut page, &tile, (col * 256).into(), (row * 96).into());
            }
        }
        let mut times = [Vec::new(), Vec::new()];
        for round in 0..18 {
            let mut results = [Vec::new(), Vec::new()];
            for i in [round % 2, 1 - round % 2] {
                models[i].previous.clear();
                let start = std::time::Instant::now();
                results[i] = models[i].run(&page, top_class).unwrap();
                if round >= 2 {
                    times[i].push(start.elapsed());
                }
            }
            assert_eq!(results[0].len(), (cols * rows) as usize);
            assert_eq!(results[0], results[1]);
        }
        for t in &mut times {
            t.sort();
        }
        println!(
            "{} labels: original {:?}, compact {:?}",
            cols * rows,
            (times[0][7] + times[0][8]) / 2,
            (times[1][7] + times[1][8]) / 2
        );
    }
}

pub fn check(root: &Path) -> R<()> {
    let test = image::open(root.join("assets/ocr-check.png"))?.to_rgba8();
    if recognize(root, &test)?
        .iter()
        .any(|(s, _)| s.contains("123"))
    {
        Ok(())
    } else {
        err("gpu_self_test_failed")
    }
}
