"""Win32 helpers for windows, processes, activation and screenshots."""

from __future__ import annotations

import ctypes
import os
import subprocess
import time
from ctypes import wintypes
from pathlib import Path

import win32con
import win32gui
import win32process

from .errors import AppError


OVERLAY_WINDOW_CLASS = "AgentComputerUseOverlay"

_SHELL_CLASSES = {
    "Progman",
    "WorkerW",
    "Shell_TrayWnd",
    "Shell_SecondaryTrayWnd",
    "Windows.UI.Core.CoreWindow",
    "ApplicationFrameInputSinkWindow",
    "ApplicationFrameTitleBarWindow",
    "InputSiteWindowClass",
    "Microsoft.UI.Content.DesktopChildSiteBridge",
    "CEF-OSC-WIDGET",
}

_user32 = ctypes.WinDLL("user32", use_last_error=True)
_kernel32 = ctypes.WinDLL("kernel32", use_last_error=True)
_dwmapi = ctypes.WinDLL("dwmapi", use_last_error=True)

_user32.GetForegroundWindow.restype = wintypes.HWND
_user32.GetForegroundWindow.argtypes = []
_user32.GetWindowThreadProcessId.argtypes = [
    wintypes.HWND,
    ctypes.POINTER(wintypes.DWORD),
]
_user32.GetWindowThreadProcessId.restype = wintypes.DWORD
_user32.AttachThreadInput.argtypes = [wintypes.DWORD, wintypes.DWORD, wintypes.BOOL]
_user32.AttachThreadInput.restype = wintypes.BOOL
_user32.SetForegroundWindow.argtypes = [wintypes.HWND]
_user32.SetForegroundWindow.restype = wintypes.BOOL
_user32.BringWindowToTop.argtypes = [wintypes.HWND]
_user32.BringWindowToTop.restype = wintypes.BOOL
_user32.PeekMessageW.argtypes = [
    ctypes.POINTER(wintypes.MSG), wintypes.HWND, wintypes.UINT, wintypes.UINT, wintypes.UINT,
]
_user32.PeekMessageW.restype = wintypes.BOOL
_user32.ShowWindow.argtypes = [wintypes.HWND, ctypes.c_int]
_user32.ShowWindow.restype = wintypes.BOOL
_user32.IsWindowEnabled.argtypes = [wintypes.HWND]
_user32.IsWindowEnabled.restype = wintypes.BOOL
_user32.IsWindow.argtypes = [wintypes.HWND]
_user32.IsWindow.restype = wintypes.BOOL
_user32.IsIconic.argtypes = [wintypes.HWND]
_user32.IsIconic.restype = wintypes.BOOL
_user32.keybd_event.argtypes = [
    wintypes.BYTE,
    wintypes.BYTE,
    wintypes.DWORD,
    ctypes.c_size_t,
]
_user32.GetWindowRect.argtypes = [wintypes.HWND, ctypes.POINTER(wintypes.RECT)]
_user32.GetWindowRect.restype = wintypes.BOOL
_user32.GetSystemMetrics.argtypes = [ctypes.c_int]
_user32.GetSystemMetrics.restype = ctypes.c_int
_user32.MonitorFromPoint.argtypes = [wintypes.POINT, wintypes.DWORD]
_user32.MonitorFromPoint.restype = wintypes.HANDLE
_user32.GetDpiForSystem.argtypes = []
_user32.GetDpiForSystem.restype = wintypes.UINT
_user32.GetCursorPos.argtypes = [ctypes.POINTER(wintypes.POINT)]
_user32.GetCursorPos.restype = wintypes.BOOL
_user32.SetProcessDPIAware.argtypes = []
_user32.SetProcessDPIAware.restype = wintypes.BOOL
_user32.SetProcessDpiAwarenessContext.argtypes = [ctypes.c_void_p]
_user32.SetProcessDpiAwarenessContext.restype = wintypes.BOOL
_kernel32.GetCurrentThreadId.argtypes = []
_kernel32.GetCurrentThreadId.restype = wintypes.DWORD
_kernel32.OpenProcess.argtypes = [wintypes.DWORD, wintypes.BOOL, wintypes.DWORD]
_kernel32.OpenProcess.restype = wintypes.HANDLE
_kernel32.CloseHandle.argtypes = [wintypes.HANDLE]
_kernel32.CloseHandle.restype = wintypes.BOOL
_kernel32.QueryFullProcessImageNameW.argtypes = [
    wintypes.HANDLE,
    wintypes.DWORD,
    wintypes.LPWSTR,
    ctypes.POINTER(wintypes.DWORD),
]
_kernel32.QueryFullProcessImageNameW.restype = wintypes.BOOL
_kernel32.GetExitCodeProcess.argtypes = [wintypes.HANDLE, ctypes.POINTER(wintypes.DWORD)]
_kernel32.GetExitCodeProcess.restype = wintypes.BOOL
_kernel32.IsProcessInJob.argtypes = [wintypes.HANDLE, wintypes.HANDLE, ctypes.POINTER(wintypes.BOOL)]
_kernel32.IsProcessInJob.restype = wintypes.BOOL
_kernel32.TerminateProcess.argtypes = [wintypes.HANDLE, wintypes.UINT]
_kernel32.TerminateProcess.restype = wintypes.BOOL
_dwmapi.DwmGetWindowAttribute.argtypes = [
    wintypes.HWND,
    wintypes.DWORD,
    ctypes.c_void_p,
    wintypes.DWORD,
]
_dwmapi.DwmGetWindowAttribute.restype = ctypes.c_long


class _MONITORINFO(ctypes.Structure):
    _fields_ = [
        ("cbSize", wintypes.DWORD),
        ("rcMonitor", wintypes.RECT),
        ("rcWork", wintypes.RECT),
        ("dwFlags", wintypes.DWORD),
    ]


_user32.OpenInputDesktop.argtypes = [wintypes.DWORD, wintypes.BOOL, wintypes.DWORD]
_user32.OpenInputDesktop.restype = wintypes.HANDLE
_user32.CloseDesktop.argtypes = [wintypes.HANDLE]
_user32.CloseDesktop.restype = wintypes.BOOL
_user32.GetUserObjectInformationW.argtypes = [
    wintypes.HANDLE,
    ctypes.c_int,
    ctypes.c_void_p,
    wintypes.DWORD,
    ctypes.POINTER(wintypes.DWORD),
]
_user32.GetUserObjectInformationW.restype = wintypes.BOOL
_user32.GetMonitorInfoW.argtypes = [
    wintypes.HANDLE,
    ctypes.POINTER(_MONITORINFO),
]
_user32.GetMonitorInfoW.restype = wintypes.BOOL


def setup_dpi_awareness() -> None:
    """Use physical pixels everywhere (important for UIA rects and screenshots)."""

    try:
        # DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2 == -4
        if _user32.SetProcessDpiAwarenessContext(ctypes.c_void_p(-4)):
            return
    except Exception:
        pass
    try:
        ctypes.windll.shcore.SetProcessDpiAwareness(2)
        return
    except Exception:
        pass
    try:
        _user32.SetProcessDPIAware()
    except Exception:
        pass


def get_foreground_window() -> int:
    return int(_user32.GetForegroundWindow() or 0)


def get_cursor_pos() -> tuple[int, int]:
    point = wintypes.POINT()
    try:
        _user32.GetCursorPos(ctypes.byref(point))
    except Exception:
        return (0, 0)
    return (int(point.x), int(point.y))


def get_window_bounds(hwnd: int, extended: bool = True) -> tuple[int, int, int, int]:
    """Return (left, top, right, bottom) in physical screen pixels."""

    if extended:
        rect = wintypes.RECT()
        try:
            result = _dwmapi.DwmGetWindowAttribute(
                hwnd,
                9,  # DWMWA_EXTENDED_FRAME_BOUNDS
                ctypes.byref(rect),
                ctypes.sizeof(rect),
            )
            if result == 0 and rect.right > rect.left and rect.bottom > rect.top:
                return (rect.left, rect.top, rect.right, rect.bottom)
        except Exception:
            pass

    try:
        left, top, right, bottom = win32gui.GetWindowRect(hwnd)
        return (int(left), int(top), int(right), int(bottom))
    except Exception:
        return (0, 0, 0, 0)


def is_cloaked(hwnd: int) -> bool:
    value = wintypes.DWORD(0)
    try:
        result = _dwmapi.DwmGetWindowAttribute(
            hwnd,
            14,  # DWMWA_CLOAKED
            ctypes.byref(value),
            ctypes.sizeof(value),
        )
        return result == 0 and value.value != 0
    except Exception:
        return False


def get_process_exe(pid: int) -> str | None:
    if not pid:
        return None
    handle = _kernel32.OpenProcess(0x1000, False, int(pid))
    if not handle:
        return None
    try:
        buffer = ctypes.create_unicode_buffer(32768)
        size = wintypes.DWORD(len(buffer))
        if _kernel32.QueryFullProcessImageNameW(handle, 0, buffer, ctypes.byref(size)):
            return buffer.value
        return None
    finally:
        _kernel32.CloseHandle(handle)


def get_window_info(hwnd: int, foreground: int | None = None) -> dict | None:
    """Describe one top-level window. Returns None for dead handles."""

    if not hwnd:
        return None
    try:
        if not win32gui.IsWindow(hwnd):
            return None
        title = win32gui.GetWindowText(hwnd)
        class_name = win32gui.GetClassName(hwnd)
        _, pid = win32process.GetWindowThreadProcessId(hwnd)
        left, top, right, bottom = get_window_bounds(hwnd)
        width = max(0, right - left)
        height = max(0, bottom - top)
        if foreground is None:
            foreground = get_foreground_window()
        return {
            "id": int(hwnd),
            "title": title,
            "class_name": class_name,
            "pid": int(pid or 0),
            "exe": get_process_exe(pid) if pid else None,
            "rect": [int(left), int(top), int(width), int(height)],
            "minimized": bool(win32gui.IsIconic(hwnd)),
            "visible": bool(win32gui.IsWindowVisible(hwnd)),
            "enabled": bool(_user32.IsWindowEnabled(hwnd)),
            "foreground": int(hwnd) == int(foreground or 0),
        }
    except Exception:
        return None


def list_windows() -> list[dict]:
    """List visible, titled top-level windows that an agent can target."""

    foreground = get_foreground_window()
    found: list[int] = []

    def collect(hwnd: int, extra: object) -> bool:
        found.append(int(hwnd))
        return True

    win32gui.EnumWindows(collect, None)
    windows: list[dict] = []
    for hwnd in found:
        try:
            if not win32gui.IsWindowVisible(hwnd):
                continue
            title = win32gui.GetWindowText(hwnd)
            if not title or not title.strip():
                continue
            class_name = win32gui.GetClassName(hwnd)
            if class_name in _SHELL_CLASSES or class_name == OVERLAY_WINDOW_CLASS:
                continue
            if is_cloaked(hwnd):
                continue
            info = get_window_info(hwnd, foreground=foreground)
            if not info:
                continue
            if info["exe"] and Path(info["exe"]).name.lower() == "cu-overlay.exe":
                continue
            windows.append(info)
        except Exception:
            continue
    windows.sort(key=lambda item: (item["minimized"], item["title"].lower(), item["id"]))
    return windows


def group_apps(windows: list[dict]) -> list[dict]:
    groups: dict[str, dict] = {}
    for window in windows:
        exe = window.get("exe") or f"pid:{window.get('pid', 0)}"
        group = groups.setdefault(
            exe,
            {
                "app": exe,
                "name": Path(exe).stem if "\\" in exe or "/" in exe else exe,
                "exe": window.get("exe"),
                "windows": [],
            },
        )
        group["windows"].append(
            {
                "id": window["id"],
                "title": window["title"],
                "class_name": window["class_name"],
                "pid": window["pid"],
                "rect": window["rect"],
                "minimized": window["minimized"],
                "foreground": window["foreground"],
            }
        )
    apps = sorted(groups.values(), key=lambda item: (item["name"].lower(), item["app"]))
    return apps


def activate_window(hwnd: int) -> bool:
    """Bring a top-level window to the foreground robustly."""

    if not hwnd or not win32gui.IsWindow(hwnd):
        raise AppError("invalid_window", f"Window handle {hwnd} is not valid.")

    if win32gui.IsIconic(hwnd):
        win32gui.ShowWindow(hwnd, win32con.SW_RESTORE)
        time.sleep(0.15)

    foreground = get_foreground_window()
    if foreground == hwnd:
        return True
    # Try the standard path without joining the target's input queue.
    _user32.SetForegroundWindow(hwnd)
    if get_foreground_window() == hwnd:
        return True

    target_pid = wintypes.DWORD(0)
    target_thread = int(_user32.GetWindowThreadProcessId(hwnd, ctypes.byref(target_pid)))
    current_thread = int(_kernel32.GetCurrentThreadId())
    foreground_pid = wintypes.DWORD(0)
    foreground_thread = (
        int(_user32.GetWindowThreadProcessId(foreground, ctypes.byref(foreground_pid)))
        if foreground
        else 0
    )

    attached: list[int] = []
    # AttachThreadInput requires the caller to have a message queue.
    _user32.PeekMessageW(ctypes.byref(wintypes.MSG()), None, 0, 0, 0)
    for thread_id in dict.fromkeys((foreground_thread, target_thread)):
        if thread_id and thread_id != current_thread:
            try:
                if _user32.AttachThreadInput(current_thread, thread_id, True):
                    attached.append(thread_id)
            except Exception:
                pass

    try:
        try:
            _user32.BringWindowToTop(hwnd)
        except Exception:
            pass
        try:
            _user32.SetForegroundWindow(hwnd)
        except Exception:
            pass
        time.sleep(0.08)

        if get_foreground_window() != hwnd:
            # The foreground lock can reject a background process. This small
            # Alt tap is the same workaround used by several Windows automation
            # libraries; it is not sent when activation already succeeded.
            try:
                _user32.keybd_event(0x12, 0, 0, 0)  # VK_MENU
                _user32.keybd_event(0x12, 0, 0x0002, 0)  # KEYEVENTF_KEYUP
            except Exception:
                pass
            try:
                _user32.SetForegroundWindow(hwnd)
            except Exception:
                pass
            time.sleep(0.08)
    finally:
        for thread_id in attached:
            try:
                _user32.AttachThreadInput(current_thread, thread_id, False)
            except Exception:
                pass

    return get_foreground_window() == hwnd


def desktop_name() -> str | None:
    """Return the current input desktop name, when Windows allows it."""

    try:
        handle = _user32.OpenInputDesktop(0, False, 0x0001)
        if not handle:
            return None
        try:
            buffer = ctypes.create_unicode_buffer(256)
            needed = wintypes.DWORD(0)
            if _user32.GetUserObjectInformationW(
                handle,
                2,  # UOI_NAME
                buffer,
                ctypes.sizeof(buffer),
                ctypes.byref(needed),
            ):
                return buffer.value
            return None
        finally:
            _user32.CloseDesktop(handle)
    except Exception:
        return None


def desktop_locked() -> bool:
    name = desktop_name()
    return name is None or name.lower() != "default"


def process_alive(pid: int, creation_time: str | None = None) -> bool:
    if not pid or pid <= 0:
        return False
    handle = _kernel32.OpenProcess(0x1000, False, int(pid))
    if not handle:
        return False
    try:
        code = wintypes.DWORD(0)
        if not _kernel32.GetExitCodeProcess(handle, ctypes.byref(code)):
            return False
        return code.value == 259 and (
            creation_time is None or _process_creation_time(handle) == creation_time
        )
    finally:
        _kernel32.CloseHandle(handle)


def process_creation_time(pid: int) -> str | None:
    handle = _kernel32.OpenProcess(0x1000, False, int(pid))
    if not handle:
        return None
    try:
        return _process_creation_time(handle)
    finally:
        _kernel32.CloseHandle(handle)


def _process_creation_time(handle) -> str | None:
    try:
        return win32process.GetProcessTimes(handle)["CreationTime"].isoformat()
    except win32process.error:
        return None


def desktop_bounds() -> tuple[int, int, int, int]:
    left, top, width, height = (_user32.GetSystemMetrics(index) for index in range(76, 80))
    return left, top, left + width, top + height


def terminate_process(pid: int) -> bool:
    if not pid or pid <= 0:
        return False
    handle = _kernel32.OpenProcess(0x0001, False, int(pid))
    if not handle:
        return False
    try:
        return bool(_kernel32.TerminateProcess(handle, 0))
    finally:
        _kernel32.CloseHandle(handle)


def primary_monitor_info() -> dict:
    """Physical bounds and effective DPI of the primary monitor."""

    point = wintypes.POINT(0, 0)
    monitor = _user32.MonitorFromPoint(point, 1)  # MONITOR_DEFAULTTOPRIMARY
    info = _MONITORINFO()
    info.cbSize = ctypes.sizeof(_MONITORINFO)
    if not monitor or not _user32.GetMonitorInfoW(monitor, ctypes.byref(info)):
        width = int(_user32.GetSystemMetrics(0))
        height = int(_user32.GetSystemMetrics(1))
        return {
            "left": 0,
            "top": 0,
            "width": width,
            "height": height,
            "dpi": 96,
            "scale": 1.0,
        }

    dpi = 96
    try:
        dpi_x = wintypes.UINT(0)
        dpi_y = wintypes.UINT(0)
        shcore = ctypes.WinDLL("shcore", use_last_error=True)
        shcore.GetDpiForMonitor.argtypes = [
            wintypes.HANDLE,
            ctypes.c_int,
            ctypes.POINTER(wintypes.UINT),
            ctypes.POINTER(wintypes.UINT),
        ]
        shcore.GetDpiForMonitor.restype = ctypes.c_long
        if shcore.GetDpiForMonitor(monitor, 0, ctypes.byref(dpi_x), ctypes.byref(dpi_y)) == 0:
            dpi = int(dpi_x.value or 96)
    except Exception:
        try:
            dpi = int(_user32.GetDpiForSystem() or 96)
        except Exception:
            dpi = 96

    rectangle = info.rcMonitor
    return {
        "left": int(rectangle.left),
        "top": int(rectangle.top),
        "width": int(rectangle.right - rectangle.left),
        "height": int(rectangle.bottom - rectangle.top),
        "dpi": dpi,
        "scale": dpi / 96.0,
    }


def get_primary_work_area() -> tuple[int, int, int, int]:
    point = wintypes.POINT(0, 0)
    monitor = _user32.MonitorFromPoint(point, 1)
    info = _MONITORINFO()
    info.cbSize = ctypes.sizeof(_MONITORINFO)
    if monitor and _user32.GetMonitorInfoW(monitor, ctypes.byref(info)):
        rect = info.rcWork
        return (rect.left, rect.top, rect.right, rect.bottom)
    return (0, 0, int(_user32.GetSystemMetrics(0)), int(_user32.GetSystemMetrics(1)))


def spawn_background(args, *, creationflags: int, job_bound_args=None, **options):
    """Request Windows job breakaway when the parent job permits it."""
    try:
        process = subprocess.Popen(
            args, creationflags=creationflags | subprocess.CREATE_BREAKAWAY_FROM_JOB, **options,
        )
    except OSError as exc:
        if exc.winerror != 5:  # ERROR_ACCESS_DENIED
            raise
        fallback = args if job_bound_args is None else job_bound_args
        return subprocess.Popen(fallback, creationflags=creationflags, **options), "job_bound"
    # In a nested job Windows can accept the flag and leave the child in a job.
    handle = _kernel32.OpenProcess(0x0400, False, process.pid)
    if not handle:
        return process, "unknown"
    try:
        in_job = wintypes.BOOL()
        if not _kernel32.IsProcessInJob(handle, None, ctypes.byref(in_job)):
            return process, "unknown"
        return process, "job_bound" if in_job.value else "detached"
    finally:
        _kernel32.CloseHandle(handle)


def launch_path(path: str, arguments: list[str] | None = None) -> dict:
    """Launch a program/document through the Windows shell."""

    expanded = Path(os.path.expandvars(os.path.expanduser(path))).resolve()
    if not expanded.exists():
        raise AppError(
            "launch_failed",
            f"File not found: {expanded}",
            hint="Pass an absolute .exe or document path, or use your platform's own app launcher.",
        )
    if arguments and expanded.suffix.lower() != ".exe":
        raise AppError("invalid_argument", "Arguments are supported for executable files only.")
    try:
        if expanded.suffix.lower() == ".exe":
            process, mode = spawn_background(
                [str(expanded), *(arguments or [])],
                cwd=expanded.parent,
                stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                creationflags=subprocess.CREATE_NO_WINDOW | subprocess.CREATE_NEW_PROCESS_GROUP,
            )
            return {"path": str(expanded), "arguments": arguments or [], "pid": process.pid,
                    "launch_mode": mode}
        os.startfile(str(expanded), cwd=str(expanded.parent))
        return {"path": str(expanded), "arguments": [], "pid": None}
    except Exception as exc:
        raise AppError("launch_failed", f"Could not launch {expanded}: {exc}") from exc
