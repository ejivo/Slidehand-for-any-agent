"""PowerShell/.NET UI Automation bridge.

The Python UIA libraries that rely on comtypes are unreliable on current
Windows builds, while Windows PowerShell 5.1 ships with the .NET
UIAutomationClient that works consistently. The heavy lifting stays in
uia_helper.ps1; this module only speaks JSON to it.
"""

from __future__ import annotations

import json
import os
import shutil
import subprocess
import tempfile
import time
from pathlib import Path

import win32con
import win32gui

from .errors import AppError
from .paths import ensure_home, uia_helper_path


def _powershell_exe() -> str:
    system_root = os.environ.get("SystemRoot", r"C:\Windows")
    candidates = [
        Path(system_root) / "System32" / "WindowsPowerShell" / "v1.0" / "powershell.exe",
    ]
    discovered = shutil.which("powershell.exe")
    if discovered:
        candidates.append(Path(discovered))
    for candidate in candidates:
        try:
            if candidate.is_file():
                return str(candidate)
        except OSError:
            pass
    raise AppError(
        "uia_unavailable",
        "Windows PowerShell 5.1 was not found.",
        hint="The UI Automation bridge needs the built-in Windows PowerShell.",
    )


def _call(request: dict, timeout: float = 30.0) -> dict:
    helper = uia_helper_path()
    if not helper.exists():
        raise AppError(
            "uia_unavailable",
            f"UIA helper not found: {helper}",
            hint="Reinstall the skill bundle.",
        )

    with tempfile.TemporaryDirectory(prefix="acu-uia-", dir=ensure_home()) as temporary:
        request_path = Path(temporary) / "request.json"
        response_path = Path(temporary) / "response.json"
        request_path.write_text(
            json.dumps(request, ensure_ascii=False),
            encoding="utf-8",
        )
        command = [
            _powershell_exe(),
            "-NoLogo",
            "-NoProfile",
            "-NonInteractive",
            "-Sta",
            "-ExecutionPolicy",
            "Bypass",
            "-File",
            str(helper),
            "-RequestFile",
            str(request_path),
            "-ResponseFile",
            str(response_path),
        ]
        creationflags = getattr(subprocess, "CREATE_NO_WINDOW", 0)
        try:
            completed = subprocess.run(
                command,
                stdin=subprocess.DEVNULL,
                capture_output=True,
                text=True,
                encoding="utf-8",
                errors="replace",
                timeout=timeout,
                creationflags=creationflags,
            )
        except subprocess.TimeoutExpired as exc:
            raise AppError(
                "uia_timeout",
                f"UI Automation timed out after {timeout:g} seconds.",
                hint="Reduce --max-nodes/--max-depth or use the screenshot coordinates.",
            ) from exc
        except OSError as exc:
            raise AppError(
                "uia_unavailable",
                f"Could not start the UI Automation bridge: {exc}",
            ) from exc

        if not response_path.exists():
            stderr = (completed.stderr or "").strip()
            detail = stderr[-1500:] if stderr else "no response was written"
            raise AppError(
                "uia_unavailable",
                f"UI Automation bridge failed: {detail}",
                hint="Check that Windows PowerShell and UIAutomationClient are available.",
            )

        try:
            response = json.loads(response_path.read_text(encoding="utf-8-sig"))
        except Exception as exc:
            raise AppError(
                "uia_unavailable",
                f"UI Automation bridge returned invalid JSON: {exc}",
            ) from exc

        if not response.get("ok", False):
            code = str(response.get("error_code") or "uia_error")
            message = str(response.get("error") or "UI Automation failed.")
            raise AppError(code, message)
        return response


def get_tree(
    window: int,
    *,
    max_depth: int = 10,
    max_nodes: int = 400,
    include_values: bool = True,
    timeout: float = 30.0,
    window_class: str = "",
) -> dict:
    deadline = time.monotonic() + timeout

    def query(root: int, view: str) -> dict:
        remaining = deadline - time.monotonic()
        if remaining < 0.15:
            raise AppError("uia_timeout", "The accessibility observation exceeded its timeout.")
        result = _call({
            "op": "tree", "window": root, "view": view,
            "max_depth": max_depth, "max_nodes": max_nodes, "include_values": include_values,
        }, timeout=remaining)
        for node in result.get("nodes") or []:
            node["root_window"] = root
            node["view"] = view
        return result

    if not window_class.startswith("Chrome_WidgetWin_") or max_depth == 0 or max_nodes == 1:
        return query(window, "control")
    try:
        best = query(window, "control")
    except AppError as exc:
        if exc.code == "uia_timeout":
            raise
        best = {"nodes": [], "node_count": 0, "errors": [{"error": str(exc)}]}
    if _has_document(best):
        return best

    renderers = _chromium_renderers(window)
    for root in [*renderers, window]:
        for view in ("control", "raw"):
            if root == window and view == "control" and not renderers and best["node_count"]:
                continue
            try:
                candidate = query(root, view)
            except AppError as exc:
                if exc.code == "uia_timeout":
                    break
                continue
            if _has_document(candidate):
                return candidate
            if candidate.get("node_count", 0) > best.get("node_count", 0):
                best = candidate
    best["provider_warning"] = (
        "Chromium did not expose a UI Automation document. Use the screenshot for this window, "
        "or start a browser instance with --force-renderer-accessibility."
    )
    return best


def _has_document(tree: dict) -> bool:
    return any(node.get("control_type") == "Document" for node in tree.get("nodes") or [])


def _chromium_renderers(window: int) -> list[int]:
    roots = []

    def collect(child, _):
        if win32gui.GetClassName(child) == "Chrome_RenderWidgetHostHWND":
            roots.append(child)
        return True

    try:
        win32gui.EnumChildWindows(window, collect, None)
    except win32gui.error:
        pass
    roots.sort(key=win32gui.IsWindowVisible, reverse=True)
    roots = roots[:4]
    for child in roots:
        # Probe both the native UIA provider and the legacy accessibility client.
        for object_id in (-25, -4):  # UiaRootObjectId, OBJID_CLIENT
            try:
                win32gui.SendMessageTimeout(child, win32con.WM_GETOBJECT, 0, object_id,
                                            win32con.SMTO_ABORTIFHUNG, 150)
            except win32gui.error:
                continue
    return roots


def get_element(
    window: int,
    runtime_id: list[int],
    path: list[int] | None,
    *,
    timeout: float = 30.0,
    view: str = "control",
) -> dict:
    return _call(
        {
            "op": "element",
            "window": int(window),
            "runtime_id": [int(value) for value in runtime_id],
            "path": path,
            "view": view,
        },
        timeout=timeout,
    )


def perform(
    window: int,
    runtime_id: list[int],
    path: list[int] | None,
    action: str,
    *,
    value: str | None = None,
    session_directory: Path | None = None,
    timeout: float = 30.0,
    view: str = "control",
) -> dict:
    if action == "set_value":
        request = {
            "op": "set_value",
            "window": int(window),
            "runtime_id": [int(item) for item in runtime_id],
            "path": path,
            "value": "" if value is None else str(value),
        }
    else:
        request = {
            "op": "perform",
            "window": int(window),
            "runtime_id": [int(item) for item in runtime_id],
            "path": path,
            "action": str(action),
        }
    request["view"] = view
    if session_directory is not None:
        request["cancel_file"] = str(session_directory / "cancel")
        request["stop_file"] = str(session_directory / "stop")
    return _call(request, timeout=timeout)
