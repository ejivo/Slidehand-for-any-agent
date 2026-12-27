"""Window screenshots via the GDI desktop capture path."""

from __future__ import annotations

from pathlib import Path

from PIL import ImageGrab

from . import winutil
from .errors import AppError


def capture_window(hwnd: int, save_path: Path) -> dict:
    """Capture the visible bounds of a window to a PNG file.

    The target window must be the foreground window. Layered windows (our own
    overlay) are excluded from the capture by requesting the GDI path without
    layered windows.
    """

    bounds = winutil.get_window_bounds(hwnd, extended=True)
    desktop = winutil.desktop_bounds()
    left, top = max(bounds[0], desktop[0]), max(bounds[1], desktop[1])
    right, bottom = min(bounds[2], desktop[2]), min(bounds[3], desktop[3])
    if right <= left or bottom <= top:
        raise AppError(
            "capture_failed",
            "The window has no visible area to capture.",
            hint="Restore or move the window onscreen, then observe it again.",
        )

    try:
        image = ImageGrab.grab(
            bbox=(left, top, right, bottom),
            all_screens=True,
            include_layered_windows=False,
        )
    except Exception as exc:
        raise AppError(
            "capture_failed",
            f"Could not capture the window: {exc}",
            hint="Make sure the desktop is unlocked and the window is visible.",
        ) from exc

    if image is None or image.width <= 0 or image.height <= 0:
        raise AppError("capture_failed", "The screen capture returned no pixels.")
    if winutil.get_foreground_window() != hwnd:
        raise AppError("activation_failed", "The target window lost focus during capture.")
    if winutil.get_window_bounds(hwnd, extended=True) != bounds:
        raise AppError("stale_observation", "The target window moved during capture.")

    save_path.parent.mkdir(parents=True, exist_ok=True)
    image.save(save_path, format="PNG")
    return {
        "path": str(save_path),
        "width": int(image.width),
        "height": int(image.height),
        "origin_x": int(left),
        "origin_y": int(top),
        "clipped": (left, top, right, bottom) != bounds,
    }
