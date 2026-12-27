"""Configuration loading, validation and small setters."""

from __future__ import annotations

import copy
import json
import os
import re
from pathlib import Path

from .errors import AppError
from .paths import config_path, ensure_home


DEFAULTS = {
    "agent_name": "Agent",
    "title_template": "{name} 正在使用你的电脑",
    "cancel_text": "按 Esc 取消",
    "accent_color": "#339CFF",
    "overlay": True,
    "edge_glow": True,
    "edge_glow_opacity": 0.55,
    "replace_system_cursor": False,
    "cursor_icon": None,
    "uia_enabled": True,
    "uia_max_depth": 10,
    "uia_max_nodes": 400,
}

_HEX_COLOR = re.compile(r"^#[0-9a-fA-F]{6}$")


def default_config() -> dict:
    return copy.deepcopy(DEFAULTS)


def sanitize_text(value: object, max_length: int = 400) -> str:
    text = "" if value is None else str(value)
    text = "".join(ch if ch.isprintable() else " " for ch in text)
    text = " ".join(text.split())
    return text[:max_length].strip()


def sanitize_agent_name(value: object, max_length: int = 80) -> str:
    name = sanitize_text(value, max_length=max_length)
    return name or DEFAULTS["agent_name"]


def _as_bool(value: object, default: bool) -> bool:
    if isinstance(value, bool):
        return value
    if isinstance(value, (int, float)):
        return bool(value)
    if isinstance(value, str):
        lowered = value.strip().lower()
        if lowered in {"1", "true", "yes", "on"}:
            return True
        if lowered in {"0", "false", "no", "off"}:
            return False
    return default


def _as_int(value: object, default: int, low: int, high: int) -> int:
    try:
        number = int(value)
    except (TypeError, ValueError):
        return default
    return max(low, min(high, number))


def _as_opacity(value: object, default: float) -> float:
    try:
        number = float(value)
    except (TypeError, ValueError):
        return default
    return max(0.0, min(1.0, number))


def normalize_config(raw: object) -> dict:
    if not isinstance(raw, dict):
        raise AppError(
            "invalid_config",
            "config.json must contain a JSON object.",
            hint="Delete or repair the config file, then run `cu config show`.",
        )

    config = default_config()
    config["agent_name"] = sanitize_agent_name(raw.get("agent_name", config["agent_name"]))

    template = sanitize_text(raw.get("title_template", config["title_template"]), 200)
    if "{name}" not in template:
        raise AppError(
            "invalid_config",
            "title_template must contain the {name} placeholder.",
            hint="Use the default or include {name} in the template.",
        )
    config["title_template"] = template

    cancel_text = sanitize_text(raw.get("cancel_text", config["cancel_text"]), 80)
    config["cancel_text"] = cancel_text or DEFAULTS["cancel_text"]

    accent = str(raw.get("accent_color", config["accent_color"])).strip()
    if _HEX_COLOR.fullmatch(accent):
        config["accent_color"] = accent.upper()
    else:
        config["accent_color"] = DEFAULTS["accent_color"]

    config["overlay"] = _as_bool(raw.get("overlay", config["overlay"]), config["overlay"])
    config["edge_glow"] = _as_bool(raw.get("edge_glow", config["edge_glow"]), config["edge_glow"])
    config["replace_system_cursor"] = _as_bool(raw.get("replace_system_cursor"), False)
    icon = raw.get("cursor_icon")
    if icon is not None and not isinstance(icon, str):
        raise AppError("invalid_config", "cursor_icon must be a PNG path or null.")
    config["cursor_icon"] = icon if icon and icon != "default" else None
    config["edge_glow_opacity"] = _as_opacity(
        raw.get("edge_glow_opacity", config["edge_glow_opacity"]),
        config["edge_glow_opacity"],
    )
    config["uia_enabled"] = _as_bool(raw.get("uia_enabled", config["uia_enabled"]), config["uia_enabled"])
    config["uia_max_depth"] = _as_int(raw.get("uia_max_depth", config["uia_max_depth"]), 10, 0, 60)
    config["uia_max_nodes"] = _as_int(
        raw.get("uia_max_nodes", config["uia_max_nodes"]), 400, 1, 8000
    )
    return config


def load_config() -> dict:
    path = config_path()
    if not path.exists():
        return default_config()
    try:
        raw = json.loads(path.read_text(encoding="utf-8-sig"))
    except Exception as exc:
        raise AppError(
            "invalid_config",
            f"Could not read {path}: {exc}",
            hint="Repair the config file or remove it to use defaults.",
        ) from exc
    return normalize_config(raw)


def save_config(config: dict) -> dict:
    normalized = normalize_config(config)
    home = ensure_home()
    path = home / "config.json"
    temporary = home / "config.json.tmp"
    temporary.write_text(
        json.dumps(normalized, ensure_ascii=False, indent=2) + "\n",
        encoding="utf-8",
    )
    os.replace(temporary, path)
    return normalized


def ensure_config_file(agent_name: str | None = None) -> dict:
    """Create the user config if needed and optionally set the display name."""

    if not config_path().exists():
        config = default_config()
        if agent_name is not None:
            config["agent_name"] = sanitize_agent_name(agent_name)
        return save_config(config)

    config = load_config()
    if agent_name is not None:
        config["agent_name"] = sanitize_agent_name(agent_name)
        return save_config(config)
    return config


def effective_agent_name(explicit: str | None = None) -> str:
    if explicit is not None:
        return sanitize_agent_name(explicit)
    env_name = os.environ.get("ACU_AGENT_NAME")
    if env_name:
        return sanitize_agent_name(env_name)
    return load_config()["agent_name"]
