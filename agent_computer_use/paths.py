"""Filesystem locations used by the installed skill."""

from __future__ import annotations

import os
from pathlib import Path


def home_dir() -> Path:
    """Per-user state/config directory.

    ACU_HOME makes testing and portable installs easy. The installed wrapper
    scripts always set it to their own installation directory.
    """

    override = os.environ.get("ACU_HOME")
    if override:
        return Path(os.path.expandvars(os.path.expanduser(override))).resolve()

    local = os.environ.get("LOCALAPPDATA")
    base = Path(local) if local else Path.home() / "AppData" / "Local"
    return base / "agent-computer-use"


def ensure_home() -> Path:
    directory = home_dir()
    directory.mkdir(parents=True, exist_ok=True)
    return directory


def config_path() -> Path:
    return home_dir() / "config.json"


def session_dir() -> Path:
    return home_dir() / "session"


def bundle_root() -> Path:
    """Root of the bundled runtime resources (app/ during an install)."""

    return Path(__file__).resolve().parent.parent


def overlay_exe_path() -> Path:
    return bundle_root() / "bin" / "cu-overlay.exe"


def uia_helper_path() -> Path:
    return bundle_root() / "uia_helper.ps1"
