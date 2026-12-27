"""Bound the disk space used by the session's managed PNG snapshots."""

import re
from pathlib import Path

from .errors import AppError


MAX_BYTES = 1_000_000_000
_MANAGED_PNG = re.compile(r"window-[0-9]+\.png\Z")


def keep_snapshot(staged: Path, target: Path) -> None:
    size = staged.stat().st_size
    if size > MAX_BYTES:
        raise AppError("snapshot_limit", "A single snapshot exceeds the 1 GB limit.")

    retained = []
    total = size
    for path in target.parent.iterdir():
        if path == target or not _MANAGED_PNG.fullmatch(path.name) or path.is_symlink():
            continue
        if path.is_file():
            info = path.stat()
            retained.append((info.st_mtime_ns, path, info.st_size))
            total += info.st_size
    for _, path, old_size in sorted(retained):
        if total <= MAX_BYTES:
            break
        path.unlink()
        total -= old_size
    staged.replace(target)
