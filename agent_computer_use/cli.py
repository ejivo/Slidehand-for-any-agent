"""JSON command line for the local Windows Computer Use skill."""

from __future__ import annotations

import argparse
import json
import os
from pathlib import Path
import re
import sys
import time

import win32gui

from . import __version__, batch, config, desktop_task, host, input, session, state, uia, winutil
from .errors import AppError
from .paths import overlay_exe_path, uia_helper_path


class Parser(argparse.ArgumentParser):
    def error(self, message):
        raise AppError("invalid_argument", message, exit_code=2)


def target(parser):
    parser.add_argument("--window", required=True, type=int)


def choice(parser, name):
    group = parser.add_mutually_exclusive_group(required=True)
    group.add_argument(f"--{name}")
    group.add_argument(f"--{name}-file", type=Path)


def mouse_duration(value):
    milliseconds = int(value)
    if not 1 <= milliseconds <= 30000:
        raise argparse.ArgumentTypeError("duration must be between 1 and 30000 milliseconds")
    return milliseconds


def typing_interval(value):
    milliseconds = int(value)
    if not 0 <= milliseconds <= 2000:
        raise argparse.ArgumentTypeError("interval must be between 0 and 2000 milliseconds")
    return milliseconds


def text_wait(value):
    milliseconds = int(value)
    if not 0 <= milliseconds <= 5000:
        raise argparse.ArgumentTypeError("wait must be from 0 to 5000 milliseconds")
    return milliseconds


def parser():
    root = Parser(prog="cu", description=__doc__)
    commands = root.add_subparsers(dest="command", required=True)
    for name in ("doctor", "windows", "apps"):
        commands.add_parser(name)
    launch = commands.add_parser("launch", help="Open a local application or document.")
    launch.add_argument("--path", required=True)
    launch.add_argument("--arg", action="append", default=[], help="An executable argument. Repeat as needed.")
    sequence = commands.add_parser("batch", help="Run a JSON array of desktop commands in one call.")
    sequence.add_argument("--file", required=True, type=Path)
    expect = commands.add_parser("expect-text", help="Wait for an exact label in a local screenshot.")
    target(expect)
    expect.add_argument("--text", required=True)
    expect.add_argument("--wait-ms", type=text_wait, default=1500, metavar="0..5000")
    sessions = commands.add_parser("session").add_subparsers(dest="operation", required=True)
    start = sessions.add_parser("start")
    start.add_argument("--agent-name")
    start.add_argument("--no-overlay", action="store_true")
    start.add_argument("--agent-managed", action="store_true", help="Start the desktop host on demand.")
    sessions.add_parser("stop")
    sessions.add_parser("status")
    hosts = commands.add_parser("host").add_subparsers(dest="operation", required=True)
    serve = hosts.add_parser("serve", help="Run the local desktop host in this terminal.")
    serve.add_argument("--idle-seconds", type=int, metavar="SECONDS",
                       help="Idle timeout. Use 0 to keep the host open.")
    serve.add_argument("--keep-session", action="store_true",
                       help="Start the visible desktop session when the host opens.")
    serve.add_argument("--agent-name", help="Display name for --keep-session.")
    serve.add_argument("--automatic", action="store_true", help=argparse.SUPPRESS)
    serve.add_argument("--installation", type=Path, help=argparse.SUPPRESS)
    hosts.add_parser("status")
    hosts.add_parser("stop")
    hosts.add_parser("provision", help="Register the on-demand host for the signed-in user.")
    hosts.add_parser("task-name", help=argparse.SUPPRESS)
    settings = commands.add_parser("config").add_subparsers(dest="operation", required=True)
    settings.add_parser("show")
    setter = settings.add_parser("set")
    for name in ("agent-name", "title-template", "cancel-text", "accent-color"):
        setter.add_argument(f"--{name}")
    setter.add_argument("--cursor-icon", help="Path to a transparent PNG. Use default to reset.")
    for name in ("overlay", "edge-glow"):
        setter.add_argument(f"--{name}", choices=("on", "off"))
    setter.add_argument("--replace-system-cursor", "--cursor-marker", choices=("on", "off"))

    observe = commands.add_parser("state")
    target(observe)
    observe.add_argument("--no-activate", dest="activate", action="store_false", default=True)
    snapshot = commands.add_parser("snapshot", help="Observe the visible window without changing focus.")
    snapshot.add_argument("--window", type=int, help="Defaults to the current foreground window.")
    snapshot.add_argument("--activate", action="store_true", help="Switch to the specified window first.")
    for command in (observe, snapshot):
        command.add_argument("--max-depth", type=int, choices=range(61), metavar="0..60")
        command.add_argument("--max-nodes", type=int, choices=range(1, 8001), metavar="1..8000")
        command.add_argument("--save-screenshot", type=Path, metavar="PNG")
        command.add_argument("--fast", action="store_true", help="Use local screenshot analysis and skip UI Automation.")
        command.add_argument("--no-vision", action="store_true", help="Skip local screenshot analysis.")
        command.add_argument("--compact", action="store_true", help="Return a shorter observation.")
        for name in ("screenshot", "text"):
            command.add_argument(f"--no-{name}", action="store_true")

    for name in ("move", "click", "hold", "type", "key", "scroll", "drag", "set-value", "perform"):
        action = commands.add_parser(name)
        target(action)
        action.add_argument("--observation-id", help="Require this exact observation to still be current.")
        refresh = action.add_mutually_exclusive_group()
        refresh.add_argument("--no-refresh", action="store_true")
        refresh.add_argument("--refresh-fast", action="store_true",
                             help="Return a compact screenshot observation after the action.")
        if name in ("click", "hold", "type", "key", "set-value", "perform"):
            action.add_argument("--element", type=int, required=name in ("set-value", "perform"))
        if name in ("click", "hold", "scroll", "move"):
            action.add_argument("--x", type=int, required=name in ("scroll", "move"))
            action.add_argument("--y", type=int, required=name in ("scroll", "move"))
        if name == "drag":
            for coordinate in ("from-x", "from-y", "to-x", "to-y"):
                action.add_argument(f"--{coordinate}", type=int, required=True)
        if name in ("click", "hold", "drag"):
            action.add_argument("--button", choices=("left", "right", "middle"), default="left")
        if name in ("hold", "drag"):
            action.add_argument("--duration-ms", type=mouse_duration, default=800 if name == "hold" else 350)
        if name == "click":
            action.add_argument("--count", type=int, choices=(1, 2), default=1)
        if name == "scroll":
            action.add_argument("--dx", type=int, default=0)
            action.add_argument("--dy", type=int, default=0)
        if name == "key":
            action.add_argument("--key", required=True)
        if name == "type":
            choice(action, "text")
            action.add_argument("--interval-ms", type=typing_interval, default=0,
                                help="Delay between typed Unicode characters. Default: 0.")
        if name == "set-value":
            choice(action, "value")
        if name == "perform":
            action.add_argument("--action", required=True, choices=(
                "invoke", "toggle", "select", "expand", "collapse", "focus", "scroll_into_view",
            ))
    return root


def observe(hwnd, record, *, screenshot=True, text=True, activate=True, depth=None, nodes=None,
            save_screenshot=None, local_vision=False):
    cfg = config.load_config()
    session.require(record)
    result = state.observe_window(
        hwnd, session.directory(record), record["session_id"], want_screenshot=screenshot,
        want_uia=text and cfg["uia_enabled"], max_depth=cfg["uia_max_depth"] if depth is None else depth,
        max_nodes=cfg["uia_max_nodes"] if nodes is None else nodes, activate=activate,
        save_screenshot=save_screenshot,
        want_vision=local_vision,
    )
    session.require(record)
    return result


def from_screenshot(observation, hwnd, x, y):
    state.assert_geometry(observation, hwnd)
    shot = observation.get("screenshot")
    if not shot:
        raise AppError("no_screenshot", "Run state with a screenshot before using coordinates.")
    if not (0 <= x < shot["width"] and 0 <= y < shot["height"]):
        raise AppError("invalid_coordinates", "Coordinates must be inside the current screenshot.")
    return shot["origin_x"] + x, shot["origin_y"] + y


def assert_point(hwnd, point):
    hit = win32gui.WindowFromPoint(point)
    if not hit or win32gui.GetAncestor(hit, 2) != hwnd:  # GA_ROOT
        raise AppError("point_obstructed", "The point does not currently hit the target window.")


def get_text(args, name):
    path = getattr(args, f"{name}_file")
    return path.read_text(encoding="utf-8-sig") if path is not None else getattr(args, name)


def act(args, record, *, check_deadline=None):
    hwnd = args.window
    name = args.command
    observation = state.load_observation(session.directory(record), record["session_id"], hwnd)
    if args.observation_id and args.observation_id != observation["observation_id"]:
        raise AppError("stale_observation", "Use the latest observation for this window.")
    previous = observation["window"]
    current = winutil.get_window_info(hwnd)
    if not current or not current["visible"] or (
        current["pid"], current["class_name"]
    ) != (previous["pid"], previous["class_name"]):
        raise AppError("stale_observation", "The observed window is no longer available.")

    element = getattr(args, "element", None)
    node = state.node_for_index(observation, element) if element is not None else None
    identity = None
    if node is not None:
        runtime_id = node.get("runtime_id")
        if not runtime_id:
            raise AppError("element_not_found", "This element has no stable UI Automation identifier.")
        root = node.get("root_window", hwnd)
        if root != hwnd and not win32gui.IsChild(hwnd, root):
            raise AppError("stale_observation", "The accessibility window is no longer part of the target.")
        identity = root, runtime_id, node.get("path")
    view = node.get("view", "control") if node is not None else "control"

    if name in ("click", "hold") and (
        (args.x is None) != (args.y is None) or (element is None) == (args.x is None)
    ):
        raise AppError("invalid_argument", "Use either --element or both --x and --y.")

    if name in ("perform", "set-value"):
        value = get_text(args, "value") if name == "set-value" else None
        session.require(record)
        uia.perform(
            *identity, "set_value" if name == "set-value" else args.action,
            value=value, session_directory=session.directory(record), view=view,
        )
        return

    if not winutil.activate_window(hwnd):
        raise AppError("activation_failed", "Could not activate the target window.")

    def guard():
        session.require(record)
        if check_deadline is not None:
            check_deadline()
        if winutil.get_foreground_window() != hwnd:
            raise AppError("activation_failed", "The target window lost focus.")

    def pointer_guard():
        guard()
        if identity is None:
            state.assert_geometry(observation, hwnd)
        assert_point(hwnd, winutil.get_cursor_pos())

    point = None
    if identity is not None:
        guard()
        element_info = uia.get_element(*identity, view=view)
        current_node = element_info["node"]
        if current_node.get("is_password"):
            raise AppError("password_element", "The referenced element is a password control.")
        if not current_node.get("enabled") or current_node.get("offscreen") or not current_node.get("rect"):
            raise AppError("element_not_targetable", "The element must be enabled and onscreen.")
        x, y, width, height = current_node["rect"]
        if width <= 0 or height <= 0:
            raise AppError("element_not_targetable", "The element has no visible area.")
        point = tuple(element_info.get("clickable_point") or (
            x + width // 2, y + height // 2,
        ))
    elif name in ("click", "hold", "scroll", "move"):
        point = from_screenshot(observation, hwnd, args.x, args.y)
    elif name == "drag":
        point = from_screenshot(observation, hwnd, args.from_x, args.from_y)

    guard()
    if point is not None:
        assert_point(hwnd, point)
    if name == "move":
        input.move(*point, check=guard)
        pointer_guard()
        if winutil.get_cursor_pos() != point:
            raise AppError("cursor_moved", "The cursor did not reach the requested position.")
    elif name == "click":
        input.click(*point, button=args.button, count=args.count, check=pointer_guard, motion_check=guard)
    elif name == "hold":
        input.click(*point, button=args.button, hold_ms=args.duration_ms, check=pointer_guard, motion_check=guard)
    elif name == "scroll":
        input.scroll(*point, dx=args.dx, dy=args.dy, check=pointer_guard, motion_check=guard)
    elif name == "drag":
        end = from_screenshot(observation, hwnd, args.to_x, args.to_y)
        assert_point(hwnd, end)
        input.drag(*point, *end, button=args.button, duration_ms=args.duration_ms,
                   check=pointer_guard, motion_check=guard)
    elif name in ("type", "key"):
        if name == "type":
            value = get_text(args, "text")
        if point is not None:
            input.click(*point, check=pointer_guard, motion_check=guard)
        if name == "type":
            input.type_text(value, interval_ms=args.interval_ms, check=guard)
        else:
            guard()
            input.press_key_chord(args.key)


def active_command(args, record, *, check_deadline=None):
    command = args.command
    if command == "launch":
        return {"launched": winutil.launch_path(args.path, args.arg)}
    if command == "expect-text":
        return wait_for_text(args, record, check_deadline=check_deadline)
    if command in ("state", "snapshot"):
        if args.no_screenshot and args.save_screenshot is not None:
            raise AppError("invalid_argument", "--save-screenshot requires a screenshot.")
        if args.fast and (args.no_screenshot or args.no_text or args.no_vision):
            raise AppError("invalid_argument", "--fast requires screenshot capture and local text analysis.")
        hwnd = args.window if args.window is not None else winutil.get_foreground_window()
        observed = observe(
            hwnd, record, screenshot=not args.no_screenshot,
            text=not args.no_text and not args.fast, activate=args.activate,
            depth=args.max_depth, nodes=args.max_nodes,
            save_screenshot=args.save_screenshot,
            local_vision=not args.no_text and not args.no_vision,
        )
        return {"state": state.compact_view(observed) if args.compact else observed}
    if check_deadline is None:
        act(args, record)
    else:
        act(args, record, check_deadline=check_deadline)
    result = {"action": command, "window": args.window}
    if not args.no_refresh:
        try:
            if args.refresh_fast:
                observed = observe(args.window, record, text=False, activate=False, local_vision=True)
                result["state"] = state.compact_view(observed)
            else:
                result["state"] = observe(args.window, record, activate=not record.get("resident"))
        except AppError as exc:
            result["refresh_error"] = exc.as_dict()["error"]
        except OSError as exc:
            result["refresh_error"] = {"code": "io_error", "message": str(exc)}
    return result


def wait_for_text(args, record, *, check_deadline=None):
    label = " ".join(args.text.casefold().split())
    if not label:
        raise AppError("invalid_argument", "Provide a nonempty expected label.")
    deadline = time.monotonic() + args.wait_ms / 1000
    while True:
        if check_deadline is not None:
            check_deadline()
        observed = observe(args.window, record, text=False, activate=False, local_vision=True)
        visual = observed.get("vision") or {}
        if visual.get("ocr") != "ok":
            raise AppError("ocr_unavailable", "Local OCR could not verify the expected label.")
        for item in [*visual.get("buttons", []), *visual.get("text", [])]:
            if label == " ".join(item["text"].casefold().split()):
                return {"matched": {"text": item["text"], "center": item["center"]},
                        "observation_id": observed["observation_id"]}
        remaining = deadline - time.monotonic()
        if remaining <= 0:
            raise AppError("text_not_found", "The expected label did not appear.")
        time.sleep(min(0.15, remaining))


def dispatch(args, *, owner_pid=None, resident=False):
    command = args.command
    if command == "doctor":
        return {
            "version": __version__, "python": sys.version.split()[0],
            "overlay_exe": overlay_exe_path().is_file(),
            "uia_helper": uia_helper_path().is_file(),
            "on_demand_host": desktop_task.registered(),
            "interactive_desktop": not winutil.desktop_locked(),
        }
    if command == "windows":
        return {"windows": winutil.list_windows()}
    if command == "apps":
        return {"apps": winutil.group_apps(winutil.list_windows())}
    if command == "session" and args.operation == "stop":
        session.request_stop()
    with session.command_lock():
        if command == "config":
            cfg = config.load_config()
            if args.operation == "set":
                for key in cfg.keys() & vars(args).keys():
                    value = getattr(args, key)
                    if value is not None:
                        if key == "accent_color" and not re.fullmatch(r"#[0-9A-Fa-f]{6}", value):
                            raise AppError("invalid_argument", "Use an accent color in #RRGGBB format.")
                        cfg[key] = value
                cfg = config.save_config(cfg)
            return {"config": cfg}
        if command == "session":
            if args.operation == "start":
                if args.agent_managed and owner_pid is None:
                    raise AppError("host_unavailable", "The on-demand desktop host is unavailable.")
                return {"session": session.start(
                    args.agent_name, args.no_overlay, owner_pid=owner_pid, resident=resident,
                )}
            if args.operation == "stop":
                return {"session": session.stop()}
            return {"session": session.status()}
        record = session.require()
        if command == "batch":
            steps = batch.read_steps(args.file, parser())
            return batch.run(steps, record, active_command)
        return active_command(args, record)


def execute(args, *, owner_pid=None, resident=False):
    try:
        if args.command == "host":
            payload = host.manage(args, execute_host_request)
        else:
            payload = dispatch(args, owner_pid=owner_pid, resident=resident)
        return {"ok": True, **payload}, 0
    except AppError as exc:
        return exc.as_dict(), exc.exit_code
    except (OSError, ValueError, win32gui.error) as exc:
        return AppError("runtime_error", str(exc)).as_dict(), 1


def execute_host_request(argv, *, resident=False):
    try:
        args = parser().parse_args(argv)
        if args.command == "host":
            raise AppError("invalid_argument", "Run host commands in the local client.")
        return execute(args, owner_pid=os.getpid(), resident=resident)
    except AppError as exc:
        return exc.as_dict(), exc.exit_code


def main():
    if sys.stdout is not None:
        sys.stdout.reconfigure(encoding="utf-8")
    try:
        args = parser().parse_args()
        winutil.setup_dpi_awareness()
        connection = host.current() if args.command != "host" else None
        if (args.command == "session" and args.operation == "start"
                and args.agent_managed and connection is None):
            connection = host.start_automatic()
        if connection:
            if args.command == "session" and args.operation == "stop":
                session.request_stop()
            result, code = host.submit(connection, sys.argv[1:])
            if (code == 0 and args.command == "session" and args.operation == "stop"
                    and connection.get("automatic")):
                host.stop_host(connection)
        else:
            result, code = execute(args)
    except AppError as exc:
        result, code = exc.as_dict(), exc.exit_code
    except (OSError, ValueError) as exc:
        result, code = AppError("runtime_error", str(exc)).as_dict(), 1
    if sys.stdout is not None:
        print(json.dumps(result, ensure_ascii=False))
    return code
