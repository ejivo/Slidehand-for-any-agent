"""Local OCR and rectangular UI candidates for a saved window screenshot."""

from __future__ import annotations

import json
import math
from dataclasses import dataclass
from pathlib import Path
import re
import subprocess
import tempfile

from PIL import Image

from .errors import AppError
from .paths import bundle_root
from .uia import _powershell_exe

Box = tuple[int, int, int, int]
_COLOR_RUNS = re.compile(rb"(.)\1{3,}", re.DOTALL)


@dataclass
class Region:
    left: int
    top: int
    right: int
    bottom: int
    pixels: int

    @property
    def box(self) -> Box:
        return self.left, self.top, self.right, self.bottom


def _ocr(path: Path) -> dict:
    process = subprocess.run(
        [_powershell_exe(), "-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass",
         "-File", str(bundle_root() / "ocr_helper.ps1"), "-ImagePath", str(path.resolve())],
        capture_output=True, encoding="utf-8", errors="replace", timeout=4,
        creationflags=subprocess.CREATE_NO_WINDOW,
    )
    if process.returncode:
        raise ValueError("Windows OCR could not read the screenshot or initialize a recognition language.")
    return json.loads(process.stdout)


def _text_runs(lines) -> list[tuple[str, Box]]:
    results = []
    for line in lines:
        groups = []
        for word in line["words"]:
            if not word["text"]:
                continue
            x, y, width, height = word["rect"]
            if not groups or x - groups[-1][-1][2] >= max(16, height * 1.3):
                groups.append([])
            groups[-1].append((x, y, x + width, y + height, word["text"]))
        for words in groups:
            text = ""
            for *_, word in words:
                if text and not (ord(text[-1]) >= 0x3000 and ord(word[0]) >= 0x3000):
                    text += " "
                text += word
            box = (math.floor(min(w[0] for w in words)), math.floor(min(w[1] for w in words)),
                   math.ceil(max(w[2] for w in words)), math.ceil(max(w[3] for w in words)))
            results.append((text[:140], box))
    return results


def _regions(image: Image.Image) -> list[Region]:
    """Find connected runs of similar color, retaining their bounds and filled area."""
    width, height = image.size
    data = image.quantize(colors=24).tobytes()
    regions: dict[int, Region] = {}
    parents: list[int] = []
    previous: list[tuple[int, int, int, int]] = []

    def root(label):
        while parents[label] != label:
            parents[label] = parents[parents[label]]
            label = parents[label]
        return label

    for y in range(height):
        current = []
        start = 0
        row = data[y * width:(y + 1) * width]
        for run in _COLOR_RUNS.finditer(row):
            left, x = run.span()
            color = row[left]
            while start < len(previous) and previous[start][1] <= left:
                start += 1
            label = None
            for index in range(start, len(previous)):
                old_left, _, old_color, old_label = previous[index]
                if old_left >= x:
                    break
                if old_color != color:
                    continue
                old_label = root(old_label)
                if label is None:
                    label = old_label
                elif old_label != label:
                    other = regions.pop(old_label)
                    region = regions[label]
                    region.left = min(region.left, other.left)
                    region.top = min(region.top, other.top)
                    region.right = max(region.right, other.right)
                    region.pixels += other.pixels
                    parents[old_label] = label
            if label is None:
                if len(parents) >= 24000:
                    return []
                label = len(parents)
                parents.append(label)
                regions[label] = Region(left, y, x, y + 1, x - left)
            else:
                region = regions[label]
                region.left = min(region.left, left)
                region.right = max(region.right, x)
                region.bottom = y + 1
                region.pixels += x - left
            current.append((left, x, color, label))
        previous = current
    return list(regions.values())


def _inside(inner: Box, outer: Box) -> bool:
    return (inner[0] >= outer[0] and inner[1] >= outer[1]
            and inner[2] <= outer[2] and inner[3] <= outer[3])


def _coordinates(box: Box) -> dict:
    left, top, right, bottom = box
    return {"rect": [left, top, right - left, bottom - top],
            "center": [(left + right) // 2, (top + bottom) // 2]}


def _read_text(path: Path, screenshot: Image.Image) -> tuple[str, list[tuple[str, Box]]]:
    if max(screenshot.size) <= 1800:
        recognized = _ocr(path)
        return recognized["language"], _text_runs(recognized["lines"])
    scaled = screenshot.copy()
    scaled.thumbnail((1800, 1800), Image.Resampling.LANCZOS)
    with tempfile.TemporaryDirectory(prefix="ocr-", dir=path.parent) as directory:
        reduced = Path(directory) / "image.png"
        scaled.save(reduced)
        recognized = _ocr(reduced)
    sx, sy = screenshot.width / scaled.width, screenshot.height / scaled.height
    source_runs = [
        (text, (round(box[0] * sx), round(box[1] * sy),
                round(box[2] * sx), round(box[3] * sy)))
        for text, box in _text_runs(recognized["lines"])
    ]
    return recognized["language"], source_runs


def _recover_labels(path: Path, boxes: list[Box]) -> list[dict]:
    """Read only the selected regions, in one OCR call, at a legible size."""
    padding = 18
    tiles = []
    with Image.open(path) as screenshot:
        for box in boxes:
            tile = screenshot.crop(box).convert("RGB")
            scale = min(360 / tile.width, 88 / tile.height)
            if scale < 0.95 or tile.height < 36:
                size = (max(1, round(tile.width * scale)), max(1, round(tile.height * scale)))
                tile = tile.resize(size, Image.Resampling.LANCZOS)
            tiles.append(tile)
    width = max(tile.width for tile in tiles) + padding * 2
    height = sum(tile.height + padding * 2 for tile in tiles)
    sheet = Image.new("RGB", (width, height), "white")
    regions = []
    top = 0
    for tile in tiles:
        bottom = top + tile.height + padding * 2
        shade = tile.getpixel((tile.width // 2, min(2, tile.height - 1)))
        sheet.paste(shade, (0, top, width, bottom))
        sheet.paste(tile, (padding, top + padding))
        regions.append((padding, top + padding, padding + tile.width, bottom - padding))
        top = bottom
    with tempfile.TemporaryDirectory(prefix="ocr-buttons-", dir=path.parent) as directory:
        filename = Path(directory) / "buttons.png"
        sheet.save(filename)
        recognized = _ocr(filename)

    text_runs = _text_runs(recognized["lines"])
    recovered = []
    for box, region in zip(boxes, regions):
        left, top, right, bottom = region
        labels = [
            text for text, bounds in text_runs
            if _inside(bounds, region)
            and abs(bounds[0] + bounds[2] - left - right) <= (right - left) * .5
            and abs(bounds[1] + bounds[3] - top - bottom) <= (bottom - top) * .6
        ]
        if len(labels) == 1 and len(labels[0]) <= 60 and any(ch.isalnum() for ch in labels[0]):
            recovered.append({"text": labels[0], **_coordinates(box)})
    return recovered


def analyze(path: Path) -> dict:
    language = None
    status = "ok"
    with Image.open(path) as screenshot:
        width, height = screenshot.size
        try:
            language, text_runs = _read_text(path, screenshot)
        except (AppError, OSError, ValueError, subprocess.TimeoutExpired):
            text_runs = []
            status = "unavailable"
        image = screenshot.convert("RGB")
        image.thumbnail((720, 520), Image.Resampling.BILINEAR)
    sx, sy = width / image.width, height / image.height
    buttons = []
    dialogs = []
    button_candidates = {}
    unlabelled = []
    for region in _regions(image):
        left, top, right, bottom = region.box
        w, h = right - left, bottom - top
        if w < 9 or h < 5 or region.pixels < w * h * 0.52:
            continue
        if left == 0 or top == 0 or right == image.width or bottom == image.height:
            continue
        box = (round(left * sx), round(top * sy), round(right * sx), round(bottom * sy))
        labels = [(text, bounds) for text, bounds in text_runs if _inside(bounds, box)]
        button_shape = 1.2 <= w / h <= 12 and w <= image.width * .48 and h <= image.height * .2
        if button_shape and len(labels) == 1:
            text, bounds = labels[0]
            if (bounds[2] - bounds[0] <= (box[2] - box[0]) * .92
                    and len(text) <= 60
                    and abs(bounds[0] + bounds[2] - box[0] - box[2]) <= (box[2] - box[0]) * .4
                    and abs(bounds[1] + bounds[3] - box[1] - box[3]) <= (box[3] - box[1]) * .5):
                candidate = button_candidates.get((text, bounds))
                if candidate is None or candidate["rect"][2] * candidate["rect"][3] > w * h * sx * sy:
                    button_candidates[text, bounds] = {"text": text, **_coordinates(box)}
        elif button_shape and not labels:
            unlabelled.append(box)
        elif (image.width * .23 <= w <= image.width * .88
              and image.height * .15 <= h <= image.height * .88
              and left < image.width * .54 < right
              and len(labels) >= 2):
            dialogs.append({"text": labels[0][0], "rect": _coordinates(box)["rect"]})

    dialogs.sort(key=lambda item: item["rect"][2] * item["rect"][3])
    missing_labels = _missing_buttons(dialogs[:4], unlabelled, list(button_candidates.values()))
    recovered = []
    if status == "ok" and missing_labels:
        try:
            recovered = _recover_labels(path, missing_labels[:4])
        except (AppError, OSError, ValueError, subprocess.TimeoutExpired):
            pass
    buttons = [*button_candidates.values(), *recovered]
    buttons.sort(key=lambda item: (item["rect"][1], item["rect"][0]))
    text = [{"text": value, **_coordinates(box)} for value, box in text_runs
            if (value, box) not in button_candidates]
    ambiguous = len({" ".join(item["text"].casefold().split()) for item in buttons}) < len(buttons)
    return {
        "coordinates": "screenshot_pixels",
        "ocr": status,
        "language": language,
        "buttons": buttons[:16],
        "dialog_candidates": dialogs[:4],
        "text": text[:24],
        "review_image": not buttons or ambiguous or len(recovered) < len(missing_labels) or len(buttons) > 16 or status != "ok",
        "truncated": len(buttons) > 16 or len(text) > 24 or len(dialogs) > 4,
    }


def _missing_buttons(dialogs: list[dict], unlabelled: list[Box], known: list[dict]) -> list[Box]:
    missing = []
    known_boxes = [(x, y, x + width, y + height) for x, y, width, height in (button["rect"] for button in known)]
    largest_first = sorted(unlabelled, key=lambda box: (box[2] - box[0]) * (box[3] - box[1]), reverse=True)
    for dialog in dialogs:
        x, y, w, h = dialog["rect"]
        footer = (x, y + h // 2, x + w, y + h)
        for box in largest_first:
            if not _inside(box, footer) or any(_inside(box, other) for other in missing):
                continue
            if any(_inside(box, button) or _inside(button, box) for button in known_boxes):
                continue
            missing.append(box)
    return missing

