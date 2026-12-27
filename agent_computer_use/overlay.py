"""Render the branded overlay assets consumed by cu-overlay.exe."""

from __future__ import annotations

import ctypes
import math
import os
import struct
import winreg
from ctypes import wintypes
from pathlib import Path

from PIL import Image, ImageChops, ImageDraw, ImageFilter, ImageFont

from . import winutil
from .errors import AppError
from .paths import bundle_root, home_dir



SUPERSAMPLE = 3


def _accent_rgb(hex_color: str) -> tuple[int, int, int]:
    value = hex_color.lstrip("#")
    if len(value) != 6:
        value = "339CFF"
    return tuple(int(value[index : index + 2], 16) for index in (0, 2, 4))  # type: ignore[return-value]


def _has_cjk(text: str) -> bool:
    for ch in text:
        code = ord(ch)
        if (
            0x4E00 <= code <= 0x9FFF
            or 0x3400 <= code <= 0x4DBF
            or 0x3040 <= code <= 0x30FF
            or 0xAC00 <= code <= 0xD7AF
        ):
            return True
    return False


def _font_candidates(bold: bool, cjk: bool) -> list[str]:
    system = Path(os.environ.get("SystemRoot", r"C:\Windows")) / "Fonts"
    if cjk:
        if bold:
            return [
                str(system / "msyhbd.ttc"),
                str(system / "msyhbd.ttf"),
                str(system / "simhei.ttf"),
                str(system / "segoeuib.ttf"),
                str(system / "arialbd.ttf"),
            ]
        return [
            str(system / "msyh.ttc"),
            str(system / "msyh.ttf"),
            str(system / "simhei.ttf"),
            str(system / "segoeui.ttf"),
            str(system / "arial.ttf"),
        ]
    if bold:
        return [
            str(system / "seguisb.ttf"),
            str(system / "segoeuib.ttf"),
            str(system / "arialbd.ttf"),
            str(system / "msyhbd.ttc"),
        ]
    return [
        str(system / "segoeui.ttf"),
        str(system / "arial.ttf"),
        str(system / "msyh.ttc"),
    ]


def _load_font(size: int, *, bold: bool, cjk: bool) -> ImageFont.FreeTypeFont:
    for candidate in _font_candidates(bold, cjk):
        try:
            if Path(candidate).exists():
                return ImageFont.truetype(candidate, size=max(8, int(size)))
        except Exception:
            continue
    try:
        return ImageFont.load_default(size=max(8, int(size)))
    except Exception:
        return ImageFont.load_default()


def _fit_text(
    text: str,
    font: ImageFont.FreeTypeFont,
    max_width: float,
    draw: ImageDraw.ImageDraw,
    ellipsis: str = "…",
) -> str:
    if max_width <= 0:
        return ""
    if draw.textlength(text, font=font) <= max_width:
        return text
    if draw.textlength(ellipsis, font=font) > max_width:
        return ""
    low, high = 0, len(text)
    while low < high:
        middle = (low + high + 1) // 2
        candidate = text[:middle].rstrip() + ellipsis
        if draw.textlength(candidate, font=font) <= max_width:
            low = middle
        else:
            high = middle - 1
    return text[:low].rstrip() + ellipsis


def _premultiplied_bgra(image: Image.Image) -> bytes:
    red, green, blue, alpha = image.convert("RGBA").split()
    alpha_rgb = Image.merge("RGB", (alpha, alpha, alpha))
    premultiplied_rgb = ImageChops.multiply(
        Image.merge("RGB", (red, green, blue)),
        alpha_rgb,
    )
    premultiplied = Image.merge("RGBA", (*premultiplied_rgb.split(), alpha))
    return premultiplied.tobytes("raw", "BGRA")


def _write_raw(image: Image.Image, path: Path) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    pixels = _premultiplied_bgra(image)
    header = struct.pack("<4sII", b"ACUI", image.width, image.height)
    path.write_bytes(header + pixels)


def _render_cursor(config: dict, size: int) -> Image.Image:
    icon = config["cursor_icon"]
    if icon:
        path = Path(os.path.expandvars(os.path.expanduser(icon)))
        if not path.is_absolute():
            path = home_dir() / path
    else:
        path = bundle_root() / "assets" / "default-cursor.png"
    try:
        with Image.open(path, formats=["PNG"]) as source:
            if max(source.size) > 2048:
                raise ValueError("PNG dimensions exceed 2048 pixels")
            image = source.convert("RGBA")
            image.thumbnail((size, size), Image.Resampling.LANCZOS)
        if not image.getbbox():
            raise ValueError("PNG contains no visible pixels")
    except (OSError, ValueError, Image.DecompressionBombError) as exc:
        raise AppError("invalid_cursor_icon", f"Could not load cursor PNG {path}: {exc}") from exc

    if not icon and config["accent_color"] != "#339CFF":
        # The bundled arrow uses blue channel 59 for the outline and 255 for the fill.
        strength = image.getchannel("B").point(
            lambda value: max(0, min(255, round((value - 59) * 255 / 196)))
        )
        body = Image.new("RGBA", image.size, (*_accent_rgb(config["accent_color"]), 255))
        outline = Image.new("RGBA", image.size, (9, 30, 59, 255))
        tinted = Image.composite(body, outline, strength)
        tinted.putalpha(image.getchannel("A"))
        return tinted
    return image


def _write_windows_cursor(image: Image.Image, path: Path) -> None:
    width, height = image.size
    flipped = image.transpose(Image.Transpose.FLIP_TOP_BOTTOM)
    pixels = flipped.tobytes("raw", "BGRA")
    and_mask = bytes(((width + 31) // 32) * 4 * height)
    dib = struct.pack("<IiiHHIIiiII", 40, width, height * 2, 1, 32, 0, len(pixels), 0, 0, 0, 0)
    payload = dib + pixels + and_mask
    header = struct.pack("<HHHBBBBHHII", 0, 2, 1, width, height, 0, 0, 0, 0, len(payload), 22)
    path.write_bytes(header + payload)


class _HighContrast(ctypes.Structure):
    _fields_ = [
        ("size", wintypes.UINT),
        ("flags", wintypes.DWORD),
        ("scheme", wintypes.LPWSTR),
    ]


def _windows_banner_theme() -> tuple[bool, tuple | None]:
    user32 = ctypes.WinDLL("user32", use_last_error=True)
    user32.SystemParametersInfoW.argtypes = (
        wintypes.UINT, wintypes.UINT, wintypes.LPVOID, wintypes.UINT,
    )
    user32.SystemParametersInfoW.restype = wintypes.BOOL
    high_contrast = _HighContrast(size=ctypes.sizeof(_HighContrast))
    if user32.SystemParametersInfoW(0x0042, high_contrast.size, ctypes.byref(high_contrast), 0):
        if high_contrast.flags & 1:  # HCF_HIGHCONTRASTON
            colors = []
            for index in (5, 8):  # COLOR_WINDOW, COLOR_WINDOWTEXT
                color = user32.GetSysColor(index)
                colors.append(tuple((color >> shift) & 255 for shift in (0, 8, 16)))
            return True, tuple(colors)
    try:
        key = r"Software\Microsoft\Windows\CurrentVersion\Themes\Personalize"
        with winreg.OpenKey(winreg.HKEY_CURRENT_USER, key) as settings:
            value, kind = winreg.QueryValueEx(settings, "SystemUsesLightTheme")
            return kind != winreg.REG_DWORD or value != 0, None
    except OSError:
        return True, None


def _luminance(rgb: tuple[int, int, int]) -> float:
    channels = [value / 255 for value in rgb]
    linear = [
        value / 12.92 if value <= 0.04045 else ((value + 0.055) / 1.055) ** 2.4
        for value in channels
    ]
    return sum(value * weight for value, weight in zip(linear, (0.2126, 0.7152, 0.0722)))


def _banner_colors(accent: tuple[int, int, int]) -> tuple[tuple, tuple, tuple, tuple]:
    light, contrast_colors = _windows_banner_theme()
    if contrast_colors:
        background, ink = contrast_colors
        return background, ink, background, ink

    ink = (8, 26, 49) if light else (244, 248, 255)
    extreme = 255 if light else 0
    ink_luminance = _luminance(ink)
    for step in range(11):
        background = tuple(round(value + (extreme - value) * step / 10) for value in accent)
        low, high = sorted((_luminance(background), ink_luminance))
        if (high + 0.05) / (low + 0.05) >= 4.5:
            break
    key_background = tuple(round(value * 0.82 + extreme * 0.18) for value in background)
    border = tuple(round(value * 0.67 + extreme * 0.33) for value in background)
    return background, ink, key_background, border


def _render_banner(
    agent_name: str,
    config: dict,
    monitor: dict,
) -> tuple[Image.Image, int, int]:
    scale = float(monitor.get("scale", 1.0)) * SUPERSAMPLE
    accent = _accent_rgb(config.get("accent_color", "#339CFF"))
    background, ink, key_background, border = _banner_colors(accent)
    title = str(config.get("title_template", "{name} 正在使用你的电脑")).replace(
        "{name}", agent_name
    )
    cancel_text = str(config.get("cancel_text", "按 Esc 取消"))
    cjk = _has_cjk(title + cancel_text + agent_name)

    pill_height = max(24, round(40 * scale))
    radius = round(15 * scale)
    pad_left = max(6, round(14 * scale))
    pad_right = max(8, round(16 * scale))
    icon_gap = max(5, round(10 * scale))
    badge_size = max(12, round(26 * scale))
    key_padding = round(9 * scale)
    strip_gap = max(5, round(10 * scale))
    shadow_margin = max(8, round(18 * scale))
    shadow_offset = max(1, round(2 * scale))
    shadow_blur = max(3, round(10 * scale))
    title_size = max(10, round(15 * scale))
    cancel_size = max(9, round(13 * scale))
    title_font = _load_font(title_size, bold=True, cjk=cjk)
    cancel_font = _load_font(cancel_size, bold=False, cjk=cjk)

    measure = ImageDraw.Draw(Image.new("RGBA", (10, 10), (0, 0, 0, 0)))
    max_pill_width = max(
        160 * SUPERSAMPLE,
        min(
            int((monitor.get("width", 1920) - round(40 * monitor.get("scale", 1.0))) * SUPERSAMPLE),
            int(monitor.get("width", 1920) * 0.82 * SUPERSAMPLE),
        ),
    )
    fixed_width = pad_left + badge_size + icon_gap + strip_gap + pad_right + key_padding * 2
    cancel_width = math.ceil(measure.textlength(cancel_text, font=cancel_font))
    if cancel_width + fixed_width > max_pill_width:
        cancel_text = _fit_text(
            cancel_text,
            cancel_font,
            max_pill_width - fixed_width,
            measure,
        )
        cancel_width = math.ceil(measure.textlength(cancel_text, font=cancel_font))

    title_width_available = max(0, max_pill_width - fixed_width - cancel_width)
    title = _fit_text(title, title_font, title_width_available, measure)
    title_width = math.ceil(measure.textlength(title, font=title_font))

    pill_width = fixed_width + title_width + cancel_width
    image_width = pill_width + shadow_margin * 2
    image_height = pill_height + shadow_margin * 2

    canvas = Image.new("RGBA", (image_width, image_height), (0, 0, 0, 0))

    shadow = Image.new("RGBA", (image_width, image_height), (0, 0, 0, 0))
    shadow_draw = ImageDraw.Draw(shadow)
    shadow_draw.rounded_rectangle(
        (
            shadow_margin,
            shadow_margin + shadow_offset,
            shadow_margin + pill_width,
            shadow_margin + pill_height + shadow_offset,
        ),
        radius=radius,
        fill=(0, 0, 0, 92),
    )
    shadow = shadow.filter(ImageFilter.GaussianBlur(shadow_blur))
    canvas = Image.alpha_composite(canvas, shadow)

    pill = Image.new("RGBA", (image_width, image_height), (0, 0, 0, 0))
    pill_draw = ImageDraw.Draw(pill)
    left = shadow_margin
    top = shadow_margin
    right = shadow_margin + pill_width
    bottom = shadow_margin + pill_height
    pill_draw.rounded_rectangle(
        (left, top, right, bottom),
        radius=radius,
        fill=(*background, 255),
    )
    # A crisp inner highlight gives the flat accent pill a little depth.
    pill_draw.rounded_rectangle(
        (left + 1, top + 1, right - 1, bottom - 1),
        radius=max(2, radius - 1),
        outline=(*border, 255),
        width=max(1, round(scale * 0.9)),
    )

    center_y = top + pill_height // 2
    badge_x = left + pad_left
    for index, fraction in enumerate((0.36, 0.62, 0.84)):
        bar_x = badge_x + round((0.12 + index * 0.26) * badge_size)
        bar_w = max(2, round(0.14 * badge_size))
        bar_y = center_y + round(badge_size * 0.32)
        pill_draw.rounded_rectangle(
            (bar_x, bar_y - round(fraction * badge_size), bar_x + bar_w, bar_y),
            radius=max(1, bar_w // 2),
            fill=(*ink, 255),
        )

    text_x = badge_x + badge_size + icon_gap
    pill_draw.text(
        (text_x, center_y),
        title,
        font=title_font,
        fill=(*ink, 255),
        anchor="lm",
    )

    key_x = text_x + title_width + strip_gap
    key_height = round(25 * scale)
    pill_draw.rounded_rectangle(
        (key_x, center_y - key_height // 2, right - pad_right, center_y + key_height // 2),
        radius=round(7 * scale), fill=(*key_background, 255), outline=(*border, 255),
    )
    cancel_x = key_x + key_padding
    pill_draw.text(
        (cancel_x, center_y),
        cancel_text,
        font=cancel_font,
        fill=(*ink, 255),
        anchor="lm",
    )

    canvas = Image.alpha_composite(canvas, pill)
    final_size = (
        max(1, round(image_width / SUPERSAMPLE)),
        max(1, round(image_height / SUPERSAMPLE)),
    )
    canvas = canvas.resize(final_size, Image.Resampling.LANCZOS)
    return canvas, shadow_margin // SUPERSAMPLE, int(monitor.get("width", 1920))


def _render_glow(config: dict, monitor: dict) -> Image.Image:
    width = int(monitor["width"])
    height = int(monitor["height"])
    scale = float(monitor.get("scale", 1.0))
    accent = _accent_rgb(config.get("accent_color", "#339CFF"))
    opacity = max(0.0, min(1.0, float(config.get("edge_glow_opacity", 0.55))))

    depth = max(1, min(round(24 * scale), min(width, height) // 2))
    profile = [
        round(255 * opacity * (1 - distance / depth) ** 2)
        for distance in range(depth + 1)
    ]
    # Use the stronger edge at each pixel so the corners don't accumulate alpha.
    row = Image.new("L", (width, 1))
    row.putdata([profile[min(x, width - 1 - x, depth)] for x in range(width)])
    column = Image.new("L", (1, height))
    column.putdata([profile[min(y, height - 1 - y, depth)] for y in range(height)])
    alpha = ImageChops.lighter(
        row.resize((width, height), Image.Resampling.NEAREST),
        column.resize((width, height), Image.Resampling.NEAREST),
    )
    glow = Image.new("RGBA", (width, height), (*accent, 0))
    glow.putalpha(alpha)
    return glow


def render_assets(
    agent_name: str,
    config: dict,
    output_dir: Path,
    *,
    with_glow: bool | None = None,
) -> dict:
    """Create raw images and debug PNGs for the overlay exe."""

    output_dir.mkdir(parents=True, exist_ok=True)
    monitor = winutil.primary_monitor_info()
    if with_glow is None:
        with_glow = bool(config.get("edge_glow", True))

    banner, margin, monitor_width = _render_banner(agent_name, config, monitor)
    banner_raw = output_dir / "overlay-banner.raw"
    banner_png = output_dir / "overlay-banner.png"
    _write_raw(banner, banner_raw)
    banner.save(banner_png, format="PNG")
    banner_x = int(
        monitor["left"] + (int(monitor["width"]) - banner.width) // 2
    )
    banner_y = int(monitor["top"]) - margin + round(14 * monitor["scale"])

    result = {
        "monitor": monitor,
        "banner": {
            "raw": str(banner_raw),
            "png": str(banner_png),
            "width": int(banner.width),
            "height": int(banner.height),
            "x": banner_x,
            "y": banner_y,
        },
        "glow": None,
        "cursor": None,
        "margin": int(margin),
    }

    if config["replace_system_cursor"]:
        size = max(16, min(96, round(30 * monitor["scale"])))
        cursor_path = output_dir / "overlay-cursor.cur"
        _write_windows_cursor(_render_cursor(config, size), cursor_path)
        result["cursor"] = str(cursor_path)

    if with_glow:
        glow = _render_glow(config, monitor)
        glow_raw = output_dir / "overlay-glow.raw"
        glow_png = output_dir / "overlay-glow.png"
        _write_raw(glow, glow_raw)
        glow.save(glow_png, format="PNG")
        result["glow"] = {
            "raw": str(glow_raw),
            "png": str(glow_png),
            "width": int(glow.width),
            "height": int(glow.height),
            "x": int(monitor["left"]),
            "y": int(monitor["top"]),
        }
    return result
