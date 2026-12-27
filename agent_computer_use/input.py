"""Synthetic mouse and keyboard input through Win32 SendInput."""

from __future__ import annotations

import ctypes
import time
from contextlib import contextmanager
from ctypes import wintypes

from . import winutil
from .errors import AppError


ULONG_PTR = ctypes.c_size_t
WHEEL_DELTA = 120
CLICK_HOLD_MS = 50

INPUT_MOUSE = 0
INPUT_KEYBOARD = 1

KEYEVENTF_KEYUP = 0x0002
KEYEVENTF_UNICODE = 0x0004
KEYEVENTF_EXTENDEDKEY = 0x0001

MOUSEEVENTF_LEFTDOWN = 0x0002
MOUSEEVENTF_LEFTUP = 0x0004
MOUSEEVENTF_RIGHTDOWN = 0x0008
MOUSEEVENTF_RIGHTUP = 0x0010
MOUSEEVENTF_MIDDLEDOWN = 0x0020
MOUSEEVENTF_MIDDLEUP = 0x0040
MOUSEEVENTF_WHEEL = 0x0800
MOUSEEVENTF_HWHEEL = 0x1000
MOUSEEVENTF_MOVE = 0x0001
MOUSEEVENTF_VIRTUALDESK = 0x4000
MOUSEEVENTF_ABSOLUTE = 0x8000

VK_CONTROL = 0x11
VK_MENU = 0x12
VK_SHIFT = 0x10
VK_LWIN = 0x5B
VK_RWIN = 0x5C
VK_LCONTROL = 0xA2
VK_RCONTROL = 0xA3
VK_LMENU = 0xA4
VK_RMENU = 0xA5
VK_LSHIFT = 0xA0
VK_RSHIFT = 0xA1
VK_RETURN = 0x0D
VK_TAB = 0x09


class _MOUSEINPUT(ctypes.Structure):
    _fields_ = [
        ("dx", wintypes.LONG),
        ("dy", wintypes.LONG),
        ("mouseData", wintypes.DWORD),
        ("dwFlags", wintypes.DWORD),
        ("time", wintypes.DWORD),
        ("dwExtraInfo", ULONG_PTR),
    ]


class _KEYBDINPUT(ctypes.Structure):
    _fields_ = [
        ("wVk", wintypes.WORD),
        ("wScan", wintypes.WORD),
        ("dwFlags", wintypes.DWORD),
        ("time", wintypes.DWORD),
        ("dwExtraInfo", ULONG_PTR),
    ]


class _HARDWAREINPUT(ctypes.Structure):
    _fields_ = [
        ("uMsg", wintypes.DWORD),
        ("wParamL", wintypes.WORD),
        ("wParamH", wintypes.WORD),
    ]


class _INPUTUNION(ctypes.Union):
    _fields_ = [
        ("mi", _MOUSEINPUT),
        ("ki", _KEYBDINPUT),
        ("hi", _HARDWAREINPUT),
    ]


class _INPUT(ctypes.Structure):
    _anonymous_ = ("u",)
    _fields_ = [
        ("type", wintypes.DWORD),
        ("u", _INPUTUNION),
    ]


_user32 = ctypes.WinDLL("user32", use_last_error=True)
_user32.SendInput.argtypes = [
    wintypes.UINT,
    ctypes.POINTER(_INPUT),
    ctypes.c_int,
]
_user32.SendInput.restype = wintypes.UINT
_user32.SetCursorPos.argtypes = [ctypes.c_int, ctypes.c_int]
_user32.SetCursorPos.restype = wintypes.BOOL
_user32.MapVirtualKeyW.argtypes = [wintypes.UINT, wintypes.UINT]
_user32.MapVirtualKeyW.restype = wintypes.UINT
_user32.VkKeyScanW.argtypes = [wintypes.WCHAR]
_user32.VkKeyScanW.restype = ctypes.c_short
_user32.GetDoubleClickTime.argtypes = []
_user32.GetDoubleClickTime.restype = wintypes.UINT
_kernel32 = ctypes.WinDLL("kernel32", use_last_error=True)
_kernel32.CreateWaitableTimerExW.argtypes = [
    ctypes.c_void_p, wintypes.LPCWSTR, wintypes.DWORD, wintypes.DWORD,
]
_kernel32.CreateWaitableTimerExW.restype = wintypes.HANDLE
_kernel32.SetWaitableTimer.argtypes = [
    wintypes.HANDLE, ctypes.POINTER(ctypes.c_longlong), wintypes.LONG,
    ctypes.c_void_p, ctypes.c_void_p, wintypes.BOOL,
]
_kernel32.SetWaitableTimer.restype = wintypes.BOOL
_kernel32.WaitForSingleObject.argtypes = [wintypes.HANDLE, wintypes.DWORD]
_kernel32.WaitForSingleObject.restype = wintypes.DWORD
_kernel32.CloseHandle.argtypes = [wintypes.HANDLE]
_kernel32.CloseHandle.restype = wintypes.BOOL


def _check_send(count: int, expected: int) -> None:
    if count != expected:
        error = ctypes.get_last_error()
        raise AppError(
            "input_failed",
            f"SendInput delivered {count} of {expected} events (Win32 error {error}).",
            hint="Make sure the desktop is unlocked and the target window accepts input.",
        )


def _mouse_input(flags: int, data: int = 0) -> _INPUT:
    item = _INPUT()
    item.type = INPUT_MOUSE
    item.mi = _MOUSEINPUT(0, 0, data & 0xFFFFFFFF, flags, 0, 0)
    return item


def _key_input(vk: int = 0, scan: int = 0, flags: int = 0) -> _INPUT:
    item = _INPUT()
    item.type = INPUT_KEYBOARD
    item.ki = _KEYBDINPUT(vk & 0xFFFF, scan & 0xFFFF, flags, 0, 0)
    return item


def _send(items: list[_INPUT]) -> None:
    if not items:
        return
    array = (_INPUT * len(items))(*items)
    inserted = int(_user32.SendInput(len(items), array, ctypes.sizeof(_INPUT)))
    _check_send(inserted, len(items))


def _button_flags(button: str) -> tuple[int, int]:
    normalized = (button or "left").lower()
    if normalized in {"left", "l"}:
        return (MOUSEEVENTF_LEFTDOWN, MOUSEEVENTF_LEFTUP)
    if normalized in {"right", "r"}:
        return (MOUSEEVENTF_RIGHTDOWN, MOUSEEVENTF_RIGHTUP)
    if normalized in {"middle", "m"}:
        return (MOUSEEVENTF_MIDDLEDOWN, MOUSEEVENTF_MIDDLEUP)
    raise AppError("invalid_argument", f"Unknown mouse button: {button}")


def _move(x: int, y: int) -> None:
    if _user32.SetCursorPos(x, y):
        return
    left, top, right, bottom = winutil.desktop_bounds()
    if not (left <= x < right and top <= y < bottom) or winutil.desktop_locked():
        raise AppError(
            "input_failed",
            f"Could not move the cursor to ({x}, {y}).",
            hint="The desktop may be locked or the coordinates may be outside the desktop.",
        )
    event = _mouse_input(MOUSEEVENTF_MOVE | MOUSEEVENTF_VIRTUALDESK | MOUSEEVENTF_ABSOLUTE)
    # Direct the absolute event at the center of the target desktop pixel.
    event.mi.dx = ((x - left) * 65536 + 32768) // (right - left)
    event.mi.dy = ((y - top) * 65536 + 32768) // (bottom - top)
    _send([event])


@contextmanager
def _motion_timer():
    # CREATE_WAITABLE_TIMER_HIGH_RESOLUTION, TIMER_MODIFY_STATE | SYNCHRONIZE.
    handle = _kernel32.CreateWaitableTimerExW(None, None, 2, 0x100002)
    try:
        def sleep(delay: float) -> None:
            if delay <= 0:
                return
            due = ctypes.c_longlong(-max(1, round(delay * 10_000_000)))
            if handle and _kernel32.SetWaitableTimer(handle, ctypes.byref(due), 0, None, None, False):
                if _kernel32.WaitForSingleObject(handle, 0xFFFFFFFF) == 0:
                    return
            time.sleep(delay)
        yield sleep
    finally:
        if handle:
            _kernel32.CloseHandle(handle)


def move(x: int, y: int, *, duration_ms: int | None = None, check=None) -> None:
    """Move along a straight path with smooth acceleration and deceleration."""
    start_x, start_y = winutil.get_cursor_pos()
    dx, dy = x - start_x, y - start_y
    distance = max(abs(dx), abs(dy))
    if not distance:
        return
    if duration_ms is None:
        duration_ms = max(95, min(540, round(95 + distance * 0.29)))
    duration = duration_ms / 1000
    interval = 1 / 240
    with _motion_timer() as sleep:
        started = time.perf_counter()
        deadline = started + min(interval, duration)
        previous = (start_x, start_y)
        while True:
            sleep(deadline - time.perf_counter())
            if check:
                check()
            elapsed = time.perf_counter() - started
            progress = min(1.0, elapsed / duration)
            eased = progress ** 3 * (10 + progress * (-15 + 6 * progress))
            position = round(start_x + dx * eased), round(start_y + dy * eased)
            if position != previous:
                _move(*position)
                previous = position
            if progress >= 1:
                return
            tick = int(elapsed / interval) + 1
            deadline = started + min(duration, tick * interval)


@contextmanager
def _pressed_button(button: str):
    down, up = _button_flags(button)
    _send([_mouse_input(down)])
    try:
        yield
    finally:
        _send([_mouse_input(up)])


def _wait_while_pressed(x: int, y: int, duration_ms: int, check) -> None:
    deadline = time.perf_counter() + duration_ms / 1000
    with _motion_timer() as sleep:
        while True:
            if check:
                check()
            if winutil.get_cursor_pos() != (x, y):
                raise AppError("cursor_moved", "The cursor moved while the button was pressed.")
            remaining = deadline - time.perf_counter()
            if remaining <= 0:
                return
            sleep(min(0.02, remaining))


def click(x: int, y: int, button: str = "left", count: int = 1, *,
          hold_ms: int = CLICK_HOLD_MS, check=None, motion_check=None) -> None:
    if hold_ms <= 0:
        raise AppError("invalid_argument", "The mouse press duration must be positive.")
    count = max(1, min(3, int(count)))
    move(x, y, check=motion_check)
    time.sleep(0.03)
    for index in range(count):
        if check:
            check()
        if winutil.get_cursor_pos() != (x, y):
            raise AppError("cursor_moved", "The cursor moved away from the click target.")
        with _pressed_button(button):
            _wait_while_pressed(x, y, hold_ms, check)
        if index + 1 < count:
            time.sleep(0.06)


def scroll(x: int, y: int, dx: int = 0, dy: int = 0, *, check=None, motion_check=None) -> None:
    """Scroll using the same sign convention as the original plugin.

    dx > 0 scrolls right, dy > 0 scrolls down.
    """

    move(x, y, check=motion_check)
    time.sleep(0.03)
    if check:
        check()
    if winutil.get_cursor_pos() != (x, y):
        raise AppError("cursor_moved", "The cursor moved away from the scroll target.")
    items: list[_INPUT] = []
    if dy:
        # Windows wheel is positive upward; the public API positive value is down.
        items.append(_mouse_input(MOUSEEVENTF_WHEEL, ctypes.c_uint32(-int(dy) * WHEEL_DELTA).value))
    if dx:
        items.append(_mouse_input(MOUSEEVENTF_HWHEEL, ctypes.c_uint32(int(dx) * WHEEL_DELTA).value))
    _send(items)


def drag(
    from_x: int,
    from_y: int,
    to_x: int,
    to_y: int,
    button: str = "left",
    duration_ms: int = 350,
    *,
    check=None,
    motion_check=None,
) -> None:
    start_x, start_y = int(from_x), int(from_y)
    end_x, end_y = int(to_x), int(to_y)
    move(start_x, start_y, check=motion_check)
    time.sleep(0.04)
    if check:
        check()
    if winutil.get_cursor_pos() != (start_x, start_y):
        raise AppError("cursor_moved", "The cursor moved away from the drag start.")
    with _pressed_button(button):
        move(end_x, end_y, duration_ms=duration_ms, check=check)
        if check:
            check()
        if winutil.get_cursor_pos() != (end_x, end_y):
            raise AppError("cursor_moved", "The cursor did not reach the drag target.")


_NAMED_KEYS = {
    "backspace": 0x08,
    "tab": 0x09,
    "enter": VK_RETURN,
    "return": VK_RETURN,
    "shift": VK_SHIFT,
    "lshift": VK_LSHIFT,
    "rshift": VK_RSHIFT,
    "control": VK_CONTROL,
    "ctrl": VK_CONTROL,
    "lcontrol": VK_LCONTROL,
    "lctrl": VK_LCONTROL,
    "rcontrol": VK_RCONTROL,
    "rctrl": VK_RCONTROL,
    "alt": VK_MENU,
    "menu": VK_MENU,
    "lalt": VK_LMENU,
    "ralt": VK_RMENU,
    "pause": 0x13,
    "capslock": 0x14,
    "esc": 0x1B,
    "escape": 0x1B,
    "space": 0x20,
    "pageup": 0x21,
    "pgup": 0x21,
    "pagedown": 0x22,
    "pgdn": 0x22,
    "end": 0x23,
    "home": 0x24,
    "left": 0x25,
    "arrowleft": 0x25,
    "up": 0x26,
    "arrowup": 0x26,
    "right": 0x27,
    "arrowright": 0x27,
    "down": 0x28,
    "arrowdown": 0x28,
    "select": 0x29,
    "print": 0x2A,
    "execute": 0x2B,
    "printscreen": 0x2C,
    "snapshot": 0x2C,
    "insert": 0x2D,
    "ins": 0x2D,
    "delete": 0x2E,
    "del": 0x2E,
    "help": 0x2F,
    "win": VK_LWIN,
    "lwin": VK_LWIN,
    "rwin": VK_RWIN,
    "meta": VK_LWIN,
    "super": VK_LWIN,
    "cmd": VK_LWIN,
    "numlock": 0x90,
    "scrolllock": 0x91,
    "apps": 0x5D,
    "contextmenu": 0x5D,
    "semicolon": ord(";"),
    "equals": ord("="),
    "comma": ord(","),
    "minus": ord("-"),
    "period": ord("."),
    "slash": ord("/"),
    "backslash": ord("\\"),
    "bracketleft": ord("["),
    "bracketright": ord("]"),
    "quote": ord("'"),
    "grave": ord("`"),
    "plus": ord("+"),
    "num0": 0x60,
    "numpad0": 0x60,
    "num1": 0x61,
    "numpad1": 0x61,
    "num2": 0x62,
    "numpad2": 0x62,
    "num3": 0x63,
    "numpad3": 0x63,
    "num4": 0x64,
    "numpad4": 0x64,
    "num5": 0x65,
    "numpad5": 0x65,
    "num6": 0x66,
    "numpad6": 0x66,
    "num7": 0x67,
    "numpad7": 0x67,
    "num8": 0x68,
    "numpad8": 0x68,
    "num9": 0x69,
    "numpad9": 0x69,
    "nummultiply": 0x6A,
    "numpadmultiply": 0x6A,
    "numadd": 0x6B,
    "numpadadd": 0x6B,
    "numsubtract": 0x6D,
    "numpadsubtract": 0x6D,
    "numdecimal": 0x6E,
    "numpaddecimal": 0x6E,
    "numdivide": 0x6F,
    "numpaddivide": 0x6F,
    "numenter": VK_RETURN,
}

for _index in range(1, 25):
    _NAMED_KEYS[f"f{_index}"] = 0x6F + _index

_MODIFIERS = {
    "ctrl": VK_CONTROL,
    "control": VK_CONTROL,
    "lctrl": VK_LCONTROL,
    "lcontrol": VK_LCONTROL,
    "rctrl": VK_RCONTROL,
    "rcontrol": VK_RCONTROL,
    "alt": VK_MENU,
    "menu": VK_MENU,
    "lalt": VK_LMENU,
    "ralt": VK_RMENU,
    "shift": VK_SHIFT,
    "lshift": VK_LSHIFT,
    "rshift": VK_RSHIFT,
    "win": VK_LWIN,
    "lwin": VK_LWIN,
    "rwin": VK_RWIN,
    "meta": VK_LWIN,
    "super": VK_LWIN,
    "cmd": VK_LWIN,
}

_EXTENDED_KEYS = {
    0x21, 0x22, 0x23, 0x24, 0x25, 0x26, 0x27, 0x28,
    0x2C, 0x2D, 0x2E, 0x5B, 0x5C, 0x5D, 0x90, 0x91,
    VK_RCONTROL, VK_RMENU,
}


def _key_name_to_parts(token: str) -> tuple[int, bool]:
    """Return (virtual-key, needs_shift) for a token."""

    lowered = token.lower()
    if lowered in _NAMED_KEYS:
        return (_NAMED_KEYS[lowered], False)

    if len(token) == 1:
        code = _user32.VkKeyScanW(token)
        if code == -1:
            raise AppError(
                "invalid_argument",
                f"Key {token!r} is not available in the current keyboard layout.",
            )
        virtual_key = code & 0xFF
        needs_shift = bool((code >> 8) & 0x01)
        return (virtual_key, needs_shift)

    raise AppError("invalid_argument", f"Unknown key name: {token!r}")


def _key_event(vk: int, up: bool) -> _INPUT:
    scan = int(_user32.MapVirtualKeyW(vk, 0) or 0)
    flags = 0
    if vk in _EXTENDED_KEYS:
        flags |= KEYEVENTF_EXTENDEDKEY
    if up:
        flags |= KEYEVENTF_KEYUP
    return _key_input(vk, scan, flags)


def press_key_chord(chord: str) -> None:
    tokens = [token.strip() for token in str(chord).split("+")]
    tokens = [token for token in tokens if token]
    if not tokens:
        raise AppError("invalid_argument", "Key chord is empty.")

    modifiers: list[int] = []
    for token in tokens[:-1]:
        key = token.lower()
        if key not in _MODIFIERS:
            raise AppError(
                "invalid_argument",
                f"{token!r} is not a modifier in chord {chord!r}.",
                hint="Use a form like ctrl+shift+s, alt+tab, or enter.",
            )
        modifiers.append(_MODIFIERS[key])

    main_token = tokens[-1]
    main_vk, needs_shift = _key_name_to_parts(main_token)
    if needs_shift and not any(mod in {VK_SHIFT, VK_LSHIFT, VK_RSHIFT} for mod in modifiers):
        modifiers.append(VK_SHIFT)

    unique_modifiers: list[int] = []
    for modifier in modifiers:
        if modifier not in unique_modifiers:
            unique_modifiers.append(modifier)

    events: list[_INPUT] = []
    for modifier in unique_modifiers:
        events.append(_key_event(modifier, False))
    events.append(_key_event(main_vk, False))
    events.append(_key_event(main_vk, True))
    for modifier in reversed(unique_modifiers):
        events.append(_key_event(modifier, True))
    _send(events)


def _unicode_events(unit: int) -> list[_INPUT]:
    return [
        _key_input(0, unit, KEYEVENTF_UNICODE),
        _key_input(0, unit, KEYEVENTF_UNICODE | KEYEVENTF_KEYUP),
    ]


def _text_events(character: str) -> list[_INPUT]:
    if character in ("\n", "\r", "\t"):
        vk = VK_TAB if character == "\t" else VK_RETURN
        return [_key_event(vk, False), _key_event(vk, True)]
    if ord(character) < 0x20:
        return []
    units = character.encode("utf-16-le", errors="surrogatepass")
    return [
        event
        for index in range(0, len(units), 2)
        for event in _unicode_events(units[index] | (units[index + 1] << 8))
    ]


def type_text(text: str, *, interval_ms: int = 0, check=None) -> None:
    """Send literal text as UTF-16 input events."""

    if text is None:
        raise AppError("invalid_argument", "Text is required.")
    text = str(text).replace("\r\n", "\n")
    events: list[_INPUT] = []
    if interval_ms:
        for character in text:
            batch = _text_events(character)
            if not batch:
                continue
            if check:
                check()
            _send(batch)
            time.sleep(interval_ms / 1000)
        return

    for character in text:
        events.extend(_text_events(character))
        if len(events) >= 256:
            if check:
                check()
            _send(events)
            events = []
            time.sleep(0.005)
    if events:
        if check:
            check()
        _send(events)
