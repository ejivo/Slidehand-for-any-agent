"""Own the overlay lifecycle and serialize commands sharing an installation."""

from __future__ import annotations

import json
import os
from pathlib import Path
import shutil
import subprocess
import time
import uuid

from . import config, overlay, winutil
from .errors import AppError
from .locking import file_lock
from .paths import ensure_home, overlay_exe_path, session_dir


def command_lock():
    return file_lock(ensure_home() / "command.lock")


def metadata_path() -> Path:
    return session_dir() / "session.json"


def read() -> dict | None:
    path = metadata_path()
    try:
        record = json.loads(path.read_text(encoding="utf-8"))
    except FileNotFoundError:
        return None
    if (
        not isinstance(record, dict)
        or not isinstance(record.get("session_id"), str)
        or len(record["session_id"]) != 32
        or uuid.UUID(hex=record["session_id"]).hex != record["session_id"]
        or type(record.get("overlay_pid")) is not int
    ):
        raise AppError("invalid_session", "The saved session metadata is invalid.")
    return record


def directory(record: dict) -> Path:
    return session_dir() / record["session_id"]


def _overlay_alive(record: dict) -> bool:
    return winutil.process_alive(record["overlay_pid"], record.get("overlay_created"))


def status(record: dict | None = None) -> dict:
    record = record or read()
    if record is None:
        return {"active": False, "cancelled": False}
    folder = directory(record)
    cancelled = (folder / "cancel").exists()
    stopping = (folder / "stop").exists()
    ready = (folder / "ready").exists()
    return {
        **record,
        "ready": ready,
        "cancelled": cancelled,
        "stopping": stopping and not cancelled,
        "active": ready and not cancelled and not stopping
        and _overlay_alive(record),
    }


def desktop_check() -> None:
    if winutil.desktop_locked():
        raise AppError("desktop_locked", "An unlocked interactive desktop is required.")


def require(record: dict | None = None) -> dict:
    current = status(record)
    if current["cancelled"]:
        raise AppError("user_cancelled", "The user pressed Esc. Stop Computer Use for this turn.")
    if current.get("stopping"):
        raise AppError("session_stopped", "The Computer Use session was stopped.")
    if not current["active"]:
        hint = None
        if current.get("launch_mode") == "job_bound":
            hint = "A Windows job can terminate this session. Start and use it in one shell command."
        raise AppError("no_active_session", "Start a Computer Use session before observing or acting.", hint)
    desktop_check()
    return current


def _stop_record(record: dict) -> None:
    folder = directory(record)
    if not folder.is_dir():
        metadata_path().unlink(missing_ok=True)
        return
    (folder / "stop").touch()
    deadline = time.monotonic() + 4
    while _overlay_alive(record):
        if time.monotonic() >= deadline:
            raise AppError("stop_timeout", "The overlay did not exit after a stop request.")
        time.sleep(0.05)
    _recover_cursor(folder)
    # Retain cancellation status until an explicit start, but remove captured data.
    if (folder / "cancel").exists():
        observations = folder / "observations"
        if observations.exists():
            shutil.rmtree(observations)
    else:
        metadata_path().unlink(missing_ok=True)
        shutil.rmtree(folder)


def _recover_cursor(folder: Path) -> None:
    if not (folder / "cursor-guard-ready").exists() or (folder / "cursor-restored").exists():
        return
    try:
        completed = subprocess.run(
            [str(overlay_exe_path()), "--recover-cursor", str(folder)],
            stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
            creationflags=subprocess.CREATE_NO_WINDOW, timeout=4,
        )
    except (OSError, subprocess.TimeoutExpired) as exc:
        raise AppError("cursor_recovery_failed", f"Could not start cursor recovery: {exc}") from exc
    if completed.returncode or not (folder / "cursor-restored").exists():
        error_path = folder / "cursor-recovery-error"
        detail = error_path.read_text(encoding="utf-8") if error_path.exists() else (
            "The cursor recovery helper did not confirm restoration."
        )
        raise AppError("cursor_recovery_failed", detail)


def stop() -> dict:
    record = read()
    if record:
        _stop_record(record)
    return status()


def request_stop() -> None:
    """Signal an active command before waiting for the command lock."""
    if record := read():
        try:
            (directory(record) / "stop").touch()
        except FileNotFoundError:
            pass


def start(agent_name: str | None, no_overlay: bool = False, *, owner_pid: int | None = None,
          resident: bool = False) -> dict:
    desktop_check()
    cfg = config.load_config()
    name = config.effective_agent_name(agent_name)
    exe = overlay_exe_path()
    if not exe.is_file():
        raise AppError("overlay_missing", f"Overlay executable is missing at {exe}.")
    old = read()
    if old:
        current = status(old)
        if current["active"]:
            if old.get("resident") and not no_overlay and (agent_name is None or name == old["agent_name"]):
                return current
            raise AppError("session_active", "A session is already active. Stop it before starting another.")
    if old:
        _stop_record(old)
        metadata_path().unlink(missing_ok=True)
        if directory(old).exists():
            shutil.rmtree(directory(old))
    record = {"session_id": uuid.uuid4().hex, "agent_name": name, "resident": resident,
              "overlay_visible": cfg["overlay"] and not no_overlay}
    folder = directory(record)
    folder.mkdir(parents=True)
    child = None
    try:
        args = [str(exe)]
        if owner_pid is not None:
            args.extend(("--owner-pid", str(owner_pid)))
        for marker in ("stop", "cancel", "ready", "error"):
            args.extend((f"--{marker}-file", str(folder / marker)))
        cursor = None
        if record["overlay_visible"]:
            assets = overlay.render_assets(name, cfg, folder)
            for kind in ("banner", "glow"):
                if layer := assets[kind]:
                    for key in ("raw", "x", "y"):
                        args.extend((f"--{kind}-{key}", str(layer[key])))
            cursor = assets["cursor"]
        cursor_args = ["--cursor-file", cursor] if cursor else []
        child, mode = winutil.spawn_background(
            args + cursor_args, job_bound_args=args,
            stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            creationflags=subprocess.DETACHED_PROCESS | subprocess.CREATE_NEW_PROCESS_GROUP,
        )
        record["launch_mode"] = mode
        if cursor and mode == "job_bound":
            record["cursor_warning"] = "Cursor replacement was skipped because the host can terminate the recovery process."
        record["overlay_pid"] = child.pid
        record["overlay_created"] = winutil.process_creation_time(child.pid)
        pending = metadata_path().with_suffix(".tmp")
        pending.write_text(json.dumps(record, ensure_ascii=False), encoding="utf-8")
        os.replace(pending, metadata_path())
        deadline = time.monotonic() + 5
        while child.poll() is None and time.monotonic() < deadline:
            if (folder / "ready").exists():
                if (folder / "cursor-skipped").exists() and "cursor_warning" not in record:
                    record["cursor_warning"] = "Cursor replacement was skipped because the recovery process could be terminated by the host."
                    pending.write_text(json.dumps(record, ensure_ascii=False), encoding="utf-8")
                    os.replace(pending, metadata_path())
                return require(record)
            time.sleep(0.05)
        error = folder / "error"
        detail = error.read_text(encoding="utf-8") if error.exists() else "Ready signal timed out."
        raise AppError("overlay_start_failed", detail)
    except BaseException:
        if child is not None:
            child.terminate()
            child.wait(timeout=5)
            _recover_cursor(folder)
        metadata_path().unlink(missing_ok=True)
        if folder.exists():
            shutil.rmtree(folder)
        raise
