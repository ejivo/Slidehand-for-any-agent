use super::*;
use windows_sys::Win32::{Graphics::Gdi::*, System::Registry::*};
type Color = [u8; 3];
fn colors(accent: Color) -> [Color; 4] {
    unsafe {
        let mut contrast = [0usize; 2];
        let size = std::mem::size_of_val(&contrast) as u32;
        contrast[0] = size as usize;
        if SystemParametersInfoW(0x42, size, contrast.as_mut_ptr().cast(), 0) != 0
            && (contrast[0] >> 32) & 1 != 0
        {
            let sys = |idx| {
                let [r, g, b, _] = GetSysColor(idx).to_le_bytes();
                [b, g, r]
            };
            let (bg, fg) = (sys(COLOR_WINDOW), sys(COLOR_WINDOWTEXT));
            return [bg, fg, bg, fg];
        }
        let mut light = 1u32;
        let mut bytes = 4;
        RegGetValueW(
            HKEY_CURRENT_USER,
            wide(r"Software\Microsoft\Windows\CurrentVersion\Themes\Personalize").as_ptr(),
            wide("SystemUsesLightTheme").as_ptr(),
            RRF_RT_REG_DWORD,
            null_mut(),
            (&mut light as *mut u32).cast(),
            &mut bytes,
        );
        let ink = if light != 0 {
            [49, 26, 8]
        } else {
            [255, 248, 244]
        };
        let mix = |c: Color, t: f32| {
            c.map(|v| (v as f32 * (1. - t) + if light != 0 { 255. * t } else { 0. }).round() as u8)
        };
        let lum = |c: Color| {
            let [b, g, r] = c.map(|v| {
                let x = v as f32 / 255.;
                if x <= 0.04045 {
                    x / 12.92
                } else {
                    ((x + 0.055) / 1.055).powf(2.4)
                }
            });
            0.2126 * r + 0.7152 * g + 0.0722 * b + 0.05
        };
        let bg = (0..=10)
            .map(|i| mix(accent, i as f32 / 10.))
            .find(|&c| {
                let ratio = lum(c) / lum(ink);
                ratio.max(1. / ratio) >= 4.5
            })
            .unwrap_or(accent);
        [bg, ink, mix(bg, 0.18), mix(bg, 0.33)]
    }
}
fn text(s: &str, face: &str, size: i32, bold: bool, cap: i32, h: i32) -> R<(i32, Vec<u8>)> {
    let label = wide(s);
    let mut w = 0;
    let raw = desktop::bitmap(cap, h, |dc, _| unsafe {
        PatBlt(dc, 0, 0, cap, h, BLACKNESS);
        let font = CreateFontW(
            -size,
            0,
            0,
            0,
            if bold { 700 } else { 400 },
            0,
            0,
            0,
            1,
            0,
            0,
            4,
            0,
            wide(face).as_ptr(),
        );
        let old = SelectObject(dc, font);
        SetBkMode(dc, TRANSPARENT as i32);
        SetTextColor(dc, 0xffffff);
        let mut extent = SIZE::default();
        GetTextExtentPoint32W(dc, label.as_ptr(), label.len() as i32 - 1, &mut extent);
        w = extent.cx.min(cap);
        let mut rect = RECT {
            left: 0,
            top: 0,
            right: w,
            bottom: h,
        };
        DrawTextW(
            dc,
            label.as_ptr(),
            -1,
            &mut rect,
            DT_SINGLELINE | DT_NOPREFIX | DT_VCENTER | DT_END_ELLIPSIS,
        );
        SelectObject(dc, old);
        DeleteObject(font);
        true
    })?;
    let mask = raw
        .chunks_exact(cap as usize * 4)
        .flat_map(|row| row[..w as usize * 4].chunks_exact(4).map(|p| p[1]))
        .collect();
    Ok((w, mask))
}
fn inside(x: i32, y: i32, l: i32, t: i32, r: i32, b: i32, d: i32) -> bool {
    if x < l || x >= r || y < t || y >= b {
        return false;
    }
    let d = d.min((r - l - 1) / 2).min((b - t - 1) / 2);
    (x - x.clamp(l + d, r - d - 1)).pow(2) + (y - y.clamp(t + d, b - d - 1)).pow(2) <= d * d
}
pub fn render(
    title: &str,
    cancel: &str,
    accent: [u8; 4],
    dpi: f32,
    screen: i32,
) -> R<(i32, i32, Vec<u8>)> {
    let scale = dpi * 3.;
    let px = |n: f32| (n * scale).round() as i32;
    let [bg, ink, key, border] = colors([accent[0], accent[1], accent[2]]);
    let face = if title.is_ascii() && cancel.is_ascii() {
        "Segoe UI"
    } else {
        "Microsoft YaHei"
    };
    let h = px(76.);
    let cap = ((screen as f32 * 2.46) as i32 - px(94.)).max(300);
    let (cw, c) = text(cancel, face, px(13.), false, cap / 2, h)?;
    let (tw, t) = text(title, face, px(15.), true, cap - cw, h)?;
    let w = px(130.) + tw + cw;
    let (l, top, r, b) = (px(18.), px(18.), w - px(18.), px(58.));
    let tx = px(68.);
    let kx = tx + tw + px(10.);
    let cx = kx + px(9.);
    let mut canvas = image::RgbaImage::new(w as u32, h as u32);
    for (y, row) in canvas.rows_mut().enumerate() {
        let y = y as i32;
        for (x, p) in row.enumerate() {
            let x = x as i32;
            if !inside(x, y, l, top, r, b, px(15.)) {
                let dy = y - px(2.);
                let dx = (x - x.clamp(l + px(15.), r - px(15.))) as f32;
                let dy = (dy - dy.clamp(top + px(15.), b - px(15.))) as f32;
                let d = (dx.hypot(dy) / scale - 15.).max(0.);
                p[3] = (46. * (-d / 7.).exp()) as u8;
                continue;
            }
            let mut color = bg;
            let inset = px(0.9) + 1;
            if inside(x, y, l + 1, top + 1, r - 1, b - 1, px(15.) - 1)
                && !inside(
                    x,
                    y,
                    l + inset,
                    top + inset,
                    r - inset,
                    b - inset,
                    px(15.) - inset,
                )
            {
                color = border
            }
            if inside(x, y, kx, px(25.5), r - px(16.), px(50.5), px(7.)) {
                color = if inside(
                    x,
                    y,
                    kx + 1,
                    px(25.5) + 1,
                    r - px(16.) - 1,
                    px(50.5) - 1,
                    px(7.) - 1,
                ) {
                    key
                } else {
                    border
                }
            }
            for (i, frac) in [0.36, 0.62, 0.84].iter().enumerate() {
                let bx = px(32. + (0.12 + i as f32 * 0.26) * 26.);
                let bottom = px(46.32);
                if inside(
                    x,
                    y,
                    bx,
                    bottom - px(frac * 26.),
                    bx + px(3.64) + 1,
                    bottom + 1,
                    px(1.82),
                ) {
                    color = ink
                }
            }
            let alpha = if (tx..tx + tw).contains(&x) {
                t[(y * tw + x - tx) as usize]
            } else if (cx..cx + cw).contains(&x) {
                c[(y * cw + x - cx) as usize]
            } else {
                0
            } as u32;
            for j in 0..3 {
                p[j] = ((ink[j] as u32 * alpha + color[j] as u32 * (255 - alpha)) / 255) as u8
            }
            p[3] = 255
        }
    }
    let (width, height) = ((w + 1) / 3, (h + 1) / 3);
    let data = image::imageops::resize(
        &canvas,
        width as u32,
        height as u32,
        image::imageops::FilterType::Lanczos3,
    );
    Ok((width, height, data.into_raw()))
}
#[test]
fn preview() {
    let (w, h, mut pixels) = render(
        "Agent 正在使用你的电脑",
        "按 Esc 取消",
        [255, 156, 51, 0],
        1.5,
        1920,
    )
    .unwrap();
    assert_eq!(h, 114);
    assert!(w > 300);
    for p in pixels.chunks_exact_mut(4) {
        p.swap(0, 2)
    }
    image::RgbaImage::from_raw(w as u32, h as u32, pixels)
        .unwrap()
        .save("target/banner.png")
        .unwrap();
}
