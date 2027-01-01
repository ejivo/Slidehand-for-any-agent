# OCR on Windows

## Start recognition

Windows OCR (WinRT) runs locally with the first screenshot. The optional DirectML engine is separate from regional OCR. Standard recognition needs no GPU setup.

After starting a session, replace 123 with the live window ID. Call `acu_snapshot` with the following arguments.

```json
{"window":123,"activate":true,"find":"Save"}
```

For CLI run `snapshot --window 123 --activate --fast --find "Save"`. Omit `find` in MCP or use `--fast --llm` in the CLI for a compact overview. A query matches substrings before truncation. Set `"controls":true` in MCP or omit `--fast` in the CLI to include accessible controls.

## Optional GPU comparison

Run `cu.exe gpu-probe` at setup. Ask about the optional GPU archive only when `ask_user` is true. Explain local VRAM use and first-load time. Enable only with explicit consent. Read the version from `plugin.json`. Extract `slidehand-lab-<version>-win-x64-gpu.zip` beside `cu.exe` as described in the [README](../../README.md). Skip the legacy `python-gpu` archive. If the matching archive is unavailable, keep WinRT. Otherwise verify `gpu/onnxruntime.dll` and run `cu.exe config set --gpu-ocr on` for the self-test. Use `off` if declined or `ask` to reset. With GPU enabled, `--find`, `expect-text`, `click-label` and `snapshot --compare` request cross-checking. Inspect `both`, `winrt`, `directml` or `conflict` evidence. For offline diagnosis run `cu.exe analyze --file image.png --compare --repeat 5`.

## Local updates

Regional OCR requires the separate running host. Provision once, then use `cu.ps1 host start` before MCP start, or use a provisioned CLI session. Direct MCP can return deltas but cannot reuse a cropped frame. Request `{"window":123,"delta":true,"local_ocr":true}` or `snapshot --window 123 --fast --delta --local-ocr`.

`partial:true` indicates a regional scan. Large changes and label queries use full recognition. For ambiguous, partial or low-contrast results inspect a fresh full screenshot or accessible controls before acting.

## Exact labels

- `expect-text --window 123 --text "Save" --wait-ms 1500` waits for a full line, ignoring case and extra whitespace. Wait range is 0 to 5000 ms.
- `click-label --window 123 --text "Save" --dry-run` previews one unique button. Remove `--dry-run` only for an authorized, reversible action. It checks position twice at least 60 ms apart. Verify the result with a fresh observation or `expect-text`.
- Preview applies only to that label step. Never rely on OCR alone for payment, sending or deletion. Stop on ambiguity, conflicting readings or movement.
