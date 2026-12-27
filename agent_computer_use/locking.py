"""Cross-process file locking used by the CLI and installer."""

from contextlib import contextmanager
import msvcrt
from pathlib import Path
import time

from .errors import AppError


@contextmanager
def file_lock(path: Path, timeout: float = 45):
    with path.open("a+b") as lock:
        deadline = time.monotonic() + timeout
        while True:
            try:
                lock.seek(0)
                msvcrt.locking(lock.fileno(), msvcrt.LK_NBLCK, 1)
                break
            except OSError as exc:
                if time.monotonic() >= deadline:
                    raise AppError("busy", f"Timed out waiting for {path.name}.") from exc
                time.sleep(0.05)
        try:
            yield
        finally:
            lock.seek(0)
            msvcrt.locking(lock.fileno(), msvcrt.LK_UNLCK, 1)
