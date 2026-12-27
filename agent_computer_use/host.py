"""Local command queue for a desktop host started by the signed-in user."""

from __future__ import annotations

import json
import os
from pathlib import Path
import shutil
import sys
import time
import uuid

import ntsecuritycon
import win32api
import win32security

from . import desktop_task, session, winutil
from .errors import AppError
from .locking import file_lock
from .paths import ensure_home, home_dir


def _root() -> Path:
    return home_dir() / "host"


def _secure_root(path: Path) -> None:
    token = win32security.OpenProcessToken(win32api.GetCurrentProcess(), ntsecuritycon.TOKEN_QUERY)
    try:
        account, _ = win32security.GetTokenInformation(token, win32security.TokenUser)
    finally:
        token.Close()
    acl = win32security.ACL()
    acl.AddAccessAllowedAceEx(
        win32security.ACL_REVISION,
        win32security.CONTAINER_INHERIT_ACE | win32security.OBJECT_INHERIT_ACE,
        ntsecuritycon.FILE_ALL_ACCESS,
        account,
    )
    win32security.SetNamedSecurityInfo(
        str(path), win32security.SE_FILE_OBJECT,
        win32security.DACL_SECURITY_INFORMATION | win32security.PROTECTED_DACL_SECURITY_INFORMATION,
        None, None, acl, None,
    )


def _write(path: Path, data) -> None:
    pending = path.with_suffix(".tmp")
    pending.write_text(json.dumps(data, ensure_ascii=False), encoding="utf-8")
    pending.replace(path)


def current() -> dict | None:
    try:
        record = json.loads((_root() / "ready.json").read_text(encoding="utf-8"))
    except FileNotFoundError:
        return None
    if winutil.process_alive(record["pid"], record["created"]):
        return record
    return None


def _queue(record) -> Path:
    return _root() / uuid.UUID(hex=record["instance"]).hex


def start_automatic() -> dict:
    if not desktop_task.registered():
        raise AppError(
            "host_unavailable", "The on-demand desktop host has not been registered.",
            "Run cu.ps1 host provision under the signed-in Windows account.",
        )
    with file_lock(ensure_home() / "host-start.lock"):
        if record := current():
            return record
        desktop_task.start()
        deadline = time.monotonic() + 12
        while time.monotonic() < deadline:
            if record := current():
                return record
            time.sleep(0.05)
    raise AppError("host_start_timeout", "Windows scheduled the desktop host, but it did not become ready.")


def submit(record, argv):
    job = _queue(record) / uuid.uuid4().hex
    try:
        job.mkdir()
    except FileNotFoundError as exc:
        raise AppError("host_disconnected", "The desktop host exited. Start it again.") from exc
    pid = os.getpid()
    _write(job / "request.json", {
        "argv": argv, "cwd": os.getcwd(), "pid": pid,
        "created": winutil.process_creation_time(pid),
    })
    reply = job / "response.json"
    try:
        deadline = time.monotonic() + 120
        while time.monotonic() < deadline:
            try:
                result, code = json.loads(reply.read_text(encoding="utf-8"))
            except (FileNotFoundError, PermissionError):
                if not winutil.process_alive(record["pid"], record["created"]):
                    raise AppError("host_disconnected", "The desktop host exited while handling the command.")
                time.sleep(0.05)
            else:
                shutil.rmtree(job, ignore_errors=True)
                return result, code
        raise AppError("host_timeout", "The desktop host did not reply within 120 seconds.",
                       "Check state before repeating an operation.")
    finally:
        # The host may own this request already. It can discard the reply after the client leaves.
        if job.is_dir():
            try:
                (job / "abandoned").touch()
            except OSError:
                pass


def _handle(job: Path, execute) -> bool:
    request = job / "request.json"
    reply = job / "response.json"
    try:
        payload = json.loads(request.read_text(encoding="utf-8"))
    except (FileNotFoundError, PermissionError):
        return False
    except (ValueError, OSError):
        shutil.rmtree(job, ignore_errors=True)
        return False
    if ((job / "abandoned").exists()
            or not winutil.process_alive(payload["pid"], payload["created"])):
        shutil.rmtree(job, ignore_errors=True)
        return False
    if reply.exists():
        return False
    cwd = os.getcwd()
    try:
        os.chdir(payload["cwd"])
        outcome = execute(payload["argv"])
    except OSError as exc:
        outcome = AppError("runtime_error", str(exc)).as_dict(), 1
    finally:
        os.chdir(cwd)
    _write(reply, outcome)
    return True


def _serve(args, execute):
    idle_seconds = args.idle_seconds
    if idle_seconds is None:
        idle_seconds = 0 if args.keep_session else 600
    if not 0 <= idle_seconds <= 86400:
        raise AppError("invalid_argument", "--idle-seconds must be from 0 to 86400.")
    if args.agent_name is not None and not args.keep_session:
        raise AppError("invalid_argument", "--agent-name requires --keep-session.")
    if args.installation is not None:
        os.environ["ACU_HOME"] = str(args.installation.resolve())
    session.desktop_check()
    # Pin the installation path before accepting requests with their own working directories.
    os.environ["ACU_HOME"] = str(ensure_home().resolve())
    root = _root()
    root.mkdir(exist_ok=True)
    _secure_root(root)
    with file_lock(root / "serve.lock", timeout=0):
        ready = root / "ready.json"
        ready.unlink(missing_ok=True)
        pid = os.getpid()
        record = {"pid": pid, "created": winutil.process_creation_time(pid), "automatic": args.automatic,
                  "instance": uuid.uuid4().hex}
        queue = _queue(record)
        queue.mkdir()

        task_session_id = None
        stop_requested_at = None

        def run_request(argv):
            nonlocal task_session_id, stop_requested_at
            outcome = execute(argv, resident=args.keep_session or args.automatic)
            if args.automatic and outcome[1] == 0:
                if argv[:2] == ["session", "start"]:
                    task_session_id = outcome[0]["session"]["session_id"]
                elif argv[:2] == ["session", "stop"]:
                    stop_requested_at = time.monotonic()
            return outcome

        started_session = False
        published = False
        try:
            if args.keep_session:
                with session.command_lock():
                    session.start(args.agent_name, owner_pid=pid, resident=True)
                started_session = True
            _write(ready, record)
            published = True
            if sys.stderr is not None and not args.automatic:
                print(f"Desktop host running (PID {pid}). Leave this window open. Ctrl+C stops it.",
                      file=sys.stderr, flush=True)
            idle_since = time.monotonic()
            while not (queue / "stop").exists():
                if stop_requested_at is not None:
                    if not any(queue.iterdir()) or time.monotonic() - stop_requested_at >= 2:
                        break
                    time.sleep(0.05)
                    continue
                for job in sorted(queue.iterdir()):
                    if (queue / "stop").exists() or stop_requested_at is not None:
                        break
                    if job.is_dir() and _handle(job, run_request):
                        idle_since = time.monotonic()
                if idle_seconds and time.monotonic() - idle_since >= idle_seconds:
                    break
                if task_session_id is not None and not any(queue.iterdir()):
                    status = session.status()
                    if status.get("session_id") == task_session_id and status["cancelled"]:
                        break
                time.sleep(0.05)
        except KeyboardInterrupt:
            pass
        finally:
            try:
                if started_session or published:
                    with session.command_lock():
                        session.stop()
            finally:
                ready.unlink(missing_ok=True)
                shutil.rmtree(queue, ignore_errors=True)
    return {"host": {"active": False}}


def manage(args, execute):
    if args.operation == "serve":
        return _serve(args, execute)
    if args.operation == "provision":
        return desktop_task.register()
    if args.operation == "task-name":
        return {"host": {"task": desktop_task.task_name()}}
    record = current()
    if args.operation == "stop" and record:
        stop_host(record)
        record = None
    return {"host": {"active": record is not None, **({"pid": record["pid"]} if record else {})}}


def stop_host(record) -> None:
    session.request_stop()
    try:
        (_queue(record) / "stop").touch()
    except FileNotFoundError:
        pass
    deadline = time.monotonic() + 40
    while winutil.process_alive(record["pid"], record["created"]):
        if time.monotonic() >= deadline:
            raise AppError("host_stop_timeout", "The desktop host is still stopping.")
        time.sleep(0.05)

