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
    Ok(Models { det, rec, chars })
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
impl Models {
    fn run(&mut self, img: &RgbaImage) -> R<Vec<vision::Label>> {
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
        for group in regions.chunks(8) {
            let width = group
                .iter()
                .map(|[x, y, r, b]| (r - x) * 48 / (b - y))
                .max()
                .unwrap_or(320)
                .clamp(320, 1024) as usize;
            let mut buf = vec![];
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
            if shape.len() != 3 {
                return err("unsupported_recognizer");
            }
            let classes = shape[2] as usize;
            for (rect, row) in group
                .iter()
                .zip(probs.chunks_exact(shape[1] as usize * classes))
            {
                let mut text = String::new();
                let mut last = 0;
                let mut score = 0.;
                let mut count = 0;
                for logits in row.chunks_exact(classes) {
                    let (mut index, mut best) = (0, logits[0]);
                    for (j, &v) in logits.iter().enumerate() {
                        if v > best {
                            index = j;
                            best = v
                        }
                    }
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
        }
        Ok(results)
    }
}
pub fn recognize(root: &Path, img: &RgbaImage) -> R<Vec<vision::Label>> {
    MODEL.with(|m| {
        let mut slot = m.borrow_mut();
        if slot.is_none() {
            *slot = Some(load(root)?)
        }
        slot.as_mut().unwrap().run(img)
    })
}
pub fn close() {
    MODEL.with(|m| drop(m.borrow_mut().take()));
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
