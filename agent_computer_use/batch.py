"""Validate and run short local desktop sequences."""

import json
import time

import win32gui

from . import session
from .errors import AppError


_ACTIONS = {"move", "click", "hold", "type", "key", "scroll", "drag", "set-value", "perform"}
_COMMANDS = _ACTIONS | {"snapshot", "state", "expect-text"}


class StepError(AppError):
    def __init__(self, step, command, completed, cause):
        super().__init__(cause.code, str(cause), cause.hint, exit_code=cause.exit_code)
        self._progress = {"step": step, "command": command, "completed": completed}

    def as_dict(self):
        return {**super().as_dict(), "batch": self._progress}


def read_steps(path, parser):
    try:
        with path.open("r", encoding="utf-8-sig") as source:
            raw = source.read(1_048_577)
        if len(raw) > 1_048_576:
            raise AppError("invalid_batch", "The batch file exceeds the size limit.", exit_code=2)
        values = json.loads(raw)
    except (OSError, ValueError) as exc:
        raise AppError("invalid_batch", f"Could not read batch JSON: {exc}", exit_code=2) from exc
    if not isinstance(values, list) or not 1 <= len(values) <= 24:
        raise AppError("invalid_batch", "Use a JSON array with 1 to 24 steps.", exit_code=2)
    steps = []
    for index, argv in enumerate(values, 1):
        if (not isinstance(argv, list) or not argv
                or not all(isinstance(arg, str) for arg in argv) or argv[0] not in _COMMANDS):
            raise StepError(index, None, 0, AppError(
                "invalid_batch", "Each step must be an argument array for a supported desktop command.",
                exit_code=2,
            ))
        try:
            if "-h" in argv or "--help" in argv:
                raise AppError("invalid_batch", "Help flags are unavailable in a batch.", exit_code=2)
            step = parser.parse_args(argv)
        except AppError as exc:
            raise StepError(index, argv[0], 0, exc) from exc
        if step.command in _ACTIONS:
            step.no_refresh = True
        elif step.command in {"snapshot", "state"}:
            step.compact = True
        steps.append(step)
    return steps


def run(steps, record, execute):
    deadline = time.monotonic() + 60

    def check_deadline():
        if time.monotonic() >= deadline:
            raise AppError("batch_timeout", "The batch reached its execution deadline.")

    last = {}
    for index, step in enumerate(steps, 1):
        try:
            check_deadline()
            session.require(record)
            last = execute(step, record, check_deadline=check_deadline)
        except AppError as exc:
            raise StepError(index, step.command, index - 1, exc) from exc
        except (OSError, ValueError, win32gui.error) as exc:
            raise StepError(index, step.command, index - 1, AppError("runtime_error", str(exc))) from exc
    return {"batch": {"completed": len(steps), "final": last}}
