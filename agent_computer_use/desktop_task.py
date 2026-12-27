"""Demand-start a per-user desktop host outside the caller's shell."""

from __future__ import annotations

import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys

from .errors import AppError
from .paths import bundle_root, home_dir


def task_name() -> str:
    identity = os.path.normcase(str(home_dir().resolve())).encode("utf-8")
    return "AgentComputerUse-" + hashlib.sha256(identity).hexdigest()[:20]


def register() -> dict:
    wrapper = bundle_root() / "cu.ps1"
    if not wrapper.is_file():
        wrapper = home_dir() / "cu.ps1"
    if not wrapper.is_file():
        raise AppError("host_scheduler_unavailable", "The skill folder's cu.ps1 launcher is missing.")
    from .uia import _powershell_exe
    try:
        result = subprocess.run(
            [shutil.which("pwsh.exe") or _powershell_exe(),
             "-NoProfile", "-NonInteractive", "-File", str(wrapper), "host", "provision"],
            env=dict(os.environ, ACU_HOME=str(home_dir()), ACU_PYTHON=sys.executable),
            capture_output=True, encoding="utf-8", errors="replace",
            creationflags=subprocess.CREATE_NO_WINDOW, timeout=30,
        )
    except (OSError, subprocess.TimeoutExpired) as exc:
        raise AppError("host_scheduler_unavailable", str(exc)) from exc
    try:
        response = json.loads(result.stdout)
    except ValueError:
        response = {}
    if result.returncode:
        detail = response.get("error", {}).get("message") or result.stderr.strip()
        raise AppError("host_scheduler_unavailable", detail or "Task registration failed.")
    if not registered():
        raise AppError("host_scheduler_unavailable", "Task registration did not finish.")
    return {"host": {"registered": True, "task": task_name()}}


def registered() -> bool:
    return (home_dir() / "desktop-task-ready").is_file()


def start() -> None:
    executable = Path(os.environ.get("SystemRoot", r"C:\Windows")) / "System32" / "schtasks.exe"
    try:
        result = subprocess.run(
            [str(executable), "/Run", "/TN", task_name()], capture_output=True, text=True,
            errors="replace", creationflags=subprocess.CREATE_NO_WINDOW, timeout=15,
        )
    except (OSError, subprocess.TimeoutExpired) as exc:
        raise AppError("host_scheduler_unavailable", str(exc)) from exc
    if result.returncode:
        raise AppError("host_scheduler_unavailable",
                       "Windows could not start the registered desktop task.",
                       "Try cu.ps1 from an interactive PowerShell session.")

