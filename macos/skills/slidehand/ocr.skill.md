# OCR on macOS

## Start recognition

Vision runs locally with the first screenshot. No extra engine, GPU probe or model download is needed. When fast recognition misses a query, Vision can retry that frame in accurate mode.

After starting a session, replace 123 with the live window ID. Call `acu_snapshot` with the following arguments.

```json
{"window":123,"activate":true,"find":"Save"}
```

For CLI run `snapshot --window 123 --activate --fast --find "Save"`. Omit `find` in MCP or use `--fast --llm` in the CLI for a compact overview. A query matches substrings before truncation. Set `"controls":true` in MCP or omit `--fast` in the CLI to include accessible controls.

For local updates use `{"window":123,"delta":true,"local_ocr":true}` or `snapshot --window 123 --fast --delta --local-ocr`. Reuse the same MCP process or CLI batch. Independent CLI processes do not share the in-memory frame.

`partial:true` indicates a regional scan. Large changes and label queries use full recognition. For ambiguous, partial or low-contrast results inspect a fresh full screenshot or accessible controls before acting.

## Exact labels

- `expect-text --window 123 --text "Save" --wait-ms 1500` waits for a full line, ignoring case and extra whitespace. Wait range is 0 to 5000 ms.
- `click-label --window 123 --text "Save" --dry-run` previews one unique button. Remove `--dry-run` only for an authorized, reversible action. It checks position twice at least 60 ms apart. Verify the result with a fresh observation or `expect-text`.
- Preview applies only to that label step. Never rely on OCR alone for payment, sending or deletion. Stop on ambiguity, conflicting readings or movement.
