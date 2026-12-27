"""Observation snapshots and accessibility tree rendering."""

from __future__ import annotations

import hashlib
import json
import os
import tempfile
import time
import uuid
from datetime import datetime, timezone
from pathlib import Path

from . import capture, snapshots, uia, vision, winutil
from .errors import AppError


def _clean(text: object) -> str:
    return str(text or "").replace("\r", " ").replace("\n", " ").strip()


def _shorten(text: str, limit: int) -> str:
    if len(text) <= limit:
        return text
    return text[: max(0, limit - 1)] + "…"


def _escape_value(value: str, limit: int = 240) -> str:
    value = value.replace("\\", "\\\\").replace('"', '\\"')
    value = value.replace("\r", "\\r").replace("\n", "\\n").replace("\t", "\\t")
    return _shorten(value, limit)


def _friendly_control_type(node: dict) -> str:
    control_type = _clean(node.get("control_type"))
    class_name = _clean(node.get("class_name"))
    if control_type and control_type != "Pane":
        return control_type

    upper = class_name.upper()
    mapping = [
        ("BUTTON", "Button"),
        ("RICHEDIT", "Edit"),
        ("EDIT", "Edit"),
        ("STATIC", "Text"),
        ("LISTBOX", "List"),
        ("SYSLISTVIEW32", "List"),
        ("COMBOBOX", "ComboBox"),
        ("CHECKBOX", "CheckBox"),
        ("RADIOBUTTON", "RadioButton"),
        ("TABCONTROL", "Tab"),
        ("TREEVIEW", "Tree"),
        ("HEADER", "Header"),
        ("SCROLLBAR", "ScrollBar"),
        ("TOOLBAR", "Toolbar"),
        ("STATUSBAR", "StatusBar"),
        ("PROGRESS", "ProgressBar"),
        ("TRACKBAR", "Slider"),
        ("DATETIMEPICKER", "DatePicker"),
        ("MONTHCAL", "Calendar"),
        ("SYSIPADDRESS", "IPAddress"),
    ]
    for needle, label in mapping:
        if needle in upper:
            return label
    return control_type or "Element"


def render_tree(nodes: list[dict], focused_index: int | None = None) -> str:
    lines: list[str] = []
    for node in nodes:
        depth = max(0, int(node.get("depth", 0)))
        index = node.get("index")
        label = _friendly_control_type(node)
        name = _shorten(_clean(node.get("name")), 200)
        parts: list[str] = []
        if name:
            parts.append(f'"{name}"')
        else:
            class_name = _shorten(_clean(node.get("class_name")), 80)
            if class_name:
                parts.append(f"class={class_name}")

        automation_id = _shorten(_clean(node.get("automation_id")), 80)
        if automation_id:
            parts.append(f"id={automation_id}")

        if node.get("value") is not None and not node.get("is_password"):
            parts.append(f'value="{_escape_value(str(node.get("value")))}"')
        if node.get("is_password"):
            parts.append("password")
        if node.get("offscreen"):
            parts.append("offscreen")
        if not node.get("enabled", True):
            parts.append("disabled")
        if node.get("focused") or focused_index == index:
            parts.append("focused")

        prefix = "  " * depth
        details = (" " + " ".join(parts)) if parts else ""
        lines.append(f"{prefix}[{index}] {label}{details}")
    return "\n".join(lines)


def _public_state(observation: dict) -> dict:
    public = {
        "window": observation["window"],
        "observation_id": observation["observation_id"],
        "captured_at": observation["captured_at"],
        "screenshot": observation.get("screenshot"),
        "uia": observation.get("uia_public"),
    }
    if observation.get("warnings"):
        public["warnings"] = observation["warnings"]
    if observation.get("vision") is not None:
        public["vision"] = observation["vision"]
    return public


def observation_path(session_directory: Path, window: int) -> Path:
    return session_directory / "observations" / f"window-{int(window)}.json"


def compact_view(state: dict) -> dict:
    window = {key: state["window"][key] for key in ("id", "title") if key in state["window"]}
    result = {"window": window, "observation_id": state["observation_id"]}
    if state.get("screenshot"):
        shot = state["screenshot"]
        result["screenshot"] = {key: shot[key] for key in ("path", "width", "height")}
    if visual := state.get("vision"):
        result["vision"] = {
            "ocr": visual["ocr"], "review_image": visual["review_image"],
            "buttons": [{"text": item["text"], "center": item["center"]}
                        for item in visual.get("buttons", [])],
            "dialog_candidates": visual.get("dialog_candidates", [])[:2],
            "text": [{"text": item["text"], "center": item["center"]}
                     for item in visual.get("text", [])[:8]],
        }
        if visual.get("truncated") or len(visual.get("text", [])) > 8 or len(visual.get("dialog_candidates", [])) > 2:
            result["vision"]["truncated"] = True
    if (uia_result := state.get("uia")) and uia_result.get("available"):
        elements = uia_result["elements"]
        result["uia"] = {
            "elements": [
                {key: item[key] for key in ("index", "name", "control_type", "value", "focused")
                 if key in item and item[key]}
                | {"index": item["index"]}
                for item in elements[:32]
            ],
            "truncated": uia_result["truncated"] or len(elements) > 32,
        }
    if state.get("warnings"):
        result["warnings"] = state["warnings"]
    return result


def observe_window(
    hwnd: int,
    session_directory: Path,
    session_id: str,
    *,
    want_screenshot: bool = True,
    want_uia: bool = True,
    max_depth: int = 10,
    max_nodes: int = 400,
    include_values: bool = True,
    activate: bool = True,
    uia_timeout: float = 30.0,
    save_screenshot: Path | None = None,
    want_vision: bool = False,
) -> dict:
    """Capture a fresh observation and persist it for later element actions."""

    if not hwnd or not winutil.get_window_info(hwnd):
        raise AppError("invalid_window", f"Window handle {hwnd} is not valid.")
    if winutil.desktop_locked():
        raise AppError(
            "desktop_locked",
            "The Windows desktop is locked or showing a secure screen.",
            hint="Ask the user to unlock the desktop before continuing.",
        )

    if activate and winutil.get_foreground_window() != hwnd:
        if not winutil.activate_window(hwnd):
            raise AppError(
                "activation_failed",
                f"Could not bring window {hwnd} to the foreground.",
                hint="If Windows refused the focus change, select the target window and run state again.",
            )
        time.sleep(0.22)
        if winutil.get_foreground_window() != hwnd:
            raise AppError(
                "activation_failed",
                f"Window {hwnd} did not remain in the foreground.",
                hint="Close or minimize any window that is covering it, then try again.",
            )

    window_info = winutil.get_window_info(hwnd)
    if not window_info or not window_info.get("visible"):
        raise AppError(
            "window_not_targetable",
            f"Window {hwnd} is no longer visible.",
            hint="List windows again and choose a current target.",
        )
    if (window_info.get("exe") or "").lower().endswith("cu-overlay.exe"):
        raise AppError("invalid_window", "The Computer Use overlay cannot be a target.")
    if save_screenshot is not None:
        save_screenshot = save_screenshot.resolve()
        if save_screenshot.suffix.lower() != ".png" or save_screenshot.is_relative_to(session_directory.parent.resolve()):
            raise AppError("invalid_screenshot_path", "Choose a .png path outside the session storage directory.")

    warnings: list[str] = []
    screenshot: dict | None = None
    visual = None
    screenshot_digest = None
    if want_screenshot:
        if not window_info["foreground"]:
            raise AppError(
                "activation_failed", "Bring the target window to the foreground before capturing it.",
                hint="Select it on the desktop or use snapshot --window <ID> --activate.",
            )
        screenshot_path = (
            session_directory / "observations" / f"window-{int(hwnd)}.png"
        )
        staged = screenshot_path.with_suffix(".png.pending")
        try:
            screenshot = capture.capture_window(hwnd, staged)
            snapshots.keep_snapshot(staged, screenshot_path)
            screenshot["path"] = str(screenshot_path)
            if screenshot.get("clipped"):
                warnings.append(
                    "The screenshot was clipped because the window extends beyond the desktop."
                )
        except AppError:
            raise
        except Exception as exc:
            raise AppError("capture_failed", f"Could not capture window {hwnd}: {exc}") from exc
        finally:
            staged.unlink(missing_ok=True)
        if want_vision:
            try:
                screenshot_digest = hashlib.blake2b(screenshot_path.read_bytes(), digest_size=16).hexdigest()
                try:
                    previous = load_observation(session_directory, session_id, hwnd)
                except AppError:
                    previous = {}
                if previous.get("screenshot_digest") == screenshot_digest:
                    prior_vision = previous.get("vision") or {}
                    if prior_vision.get("ocr") == "ok" and not prior_vision.get("review_image"):
                        visual = prior_vision
                if visual is None:
                    visual = vision.analyze(screenshot_path)
            except (OSError, ValueError) as exc:
                visual = {"ocr": "unavailable", "review_image": True}
                warnings.append(f"Local screenshot analysis failed: {exc}")

    uia_public: dict
    nodes: list[dict] = []
    if want_uia:
        try:
            tree_response = uia.get_tree(
                hwnd,
                max_depth=max_depth,
                max_nodes=max_nodes,
                include_values=include_values,
                timeout=uia_timeout,
                window_class=window_info.get("class_name", ""),
            )
            nodes = list(tree_response.get("nodes") or [])
            focused_index = tree_response.get("focused_index")
            truncated = bool(tree_response.get("truncated"))
            errors = list(tree_response.get("errors") or [])
            tree_text = render_tree(nodes, focused_index if isinstance(focused_index, int) else None)
            uia_public = {
                "available": bool(nodes),
                "tree": tree_text,
                "elements": nodes,
                "focused_index": focused_index,
                "node_count": len(nodes),
                "truncated": truncated,
            }
            if tree_response.get("provider_warning"):
                warnings.append(tree_response["provider_warning"])
            if truncated:
                warnings.append(
                    f"UIA tree was truncated at max_depth={max_depth}, max_nodes={max_nodes}."
                )
            if errors:
                uia_public["errors_count"] = len(errors)
                warnings.append(f"{len(errors)} UIA node(s) could not be read.")
        except AppError as exc:
            uia_public = {
                "available": False,
                "tree": "",
                "elements": [],
                "node_count": 0,
                "error": {"code": exc.code, "message": exc.message},
            }
            warnings.append(f"UIA unavailable: {exc.code}: {exc.message}")
    else:
        uia_public = {
            "available": False,
            "tree": "",
            "elements": [],
            "node_count": 0,
            "error": {"code": "disabled", "message": "UI Automation was disabled for this observation."},
        }

    if screenshot and save_screenshot is not None:
        save_screenshot.parent.mkdir(parents=True, exist_ok=True)
        with tempfile.NamedTemporaryFile(dir=save_screenshot.parent, delete=False) as temporary_png:
            temporary_path = Path(temporary_png.name)
        try:
            temporary_path.write_bytes(Path(screenshot["path"]).read_bytes())
            os.replace(temporary_path, save_screenshot)
        finally:
            temporary_path.unlink(missing_ok=True)
        screenshot["path"] = str(save_screenshot)
        screenshot["exported"] = True

    observation_id = uuid.uuid4().hex
    captured_at = datetime.now(timezone.utc).isoformat()
    observation = {
        "session_id": session_id,
        "observation_id": observation_id,
        "captured_at": captured_at,
        "window": window_info,
        "screenshot": screenshot,
        "uia_public": uia_public,
        "warnings": warnings,
        "nodes": nodes,
        "vision": visual,
        "screenshot_digest": screenshot_digest,
    }

    target_path = observation_path(session_directory, hwnd)
    target_path.parent.mkdir(parents=True, exist_ok=True)
    temporary = target_path.with_suffix(".tmp")
    temporary.write_text(
        json.dumps(observation, ensure_ascii=False, indent=2),
        encoding="utf-8",
    )
    temporary.replace(target_path)
    return _public_state(observation)


def load_observation(session_directory: Path, session_id: str, hwnd: int) -> dict:
    path = observation_path(session_directory, hwnd)
    if not path.exists():
        raise AppError(
            "no_observation",
            f"No current observation for window {hwnd}.",
            hint="Run the `state` command for this window before acting on it.",
        )
    try:
        observation = json.loads(path.read_text(encoding="utf-8"))
    except Exception as exc:
        raise AppError(
            "no_observation",
            f"Could not read the saved observation for window {hwnd}: {exc}",
            hint="Run `state` again.",
        ) from exc
    if observation.get("session_id") != session_id:
        raise AppError(
            "no_observation",
            "The saved observation belongs to an older session.",
            hint="Run `state` again in the current session.",
        )
    return observation


def assert_geometry(observation: dict, hwnd: int) -> None:
    current = winutil.get_window_info(hwnd)
    if not current:
        raise AppError(
            "window_closed",
            f"Window {hwnd} no longer exists.",
            hint="List windows again and choose another target.",
        )
    previous_rect = observation.get("window", {}).get("rect")
    if previous_rect and list(current.get("rect") or []) != list(previous_rect):
        raise AppError(
            "stale_observation",
            "The window moved or resized since the last observation.",
            hint="Run `state` again to get fresh coordinates and a fresh screenshot.",
        )


def node_for_index(observation: dict, index: int) -> dict:
    nodes = observation.get("nodes") or []
    if index < 0 or index >= len(nodes):
        raise AppError(
            "element_not_found",
            f"Element index {index} is outside the current tree (0..{max(0, len(nodes) - 1)}).",
            hint="Use an index from the latest observation, or run `state` again.",
        )
    return nodes[index]


def state_from_internal(observation: dict) -> dict:
    return _public_state(observation)
