# Observe a window

Use delta from the first snapshot when revisiting pages. Apply changes only to the matching base_id you retained, otherwise request a full snapshot. page.known and seen_next are structural hints across sessions. Verify current controls before acting even on a familiar page.

Use the actual ID from `acu_windows`. For MCP use a numeric ID, boolean flags and a string for `find` or `base_id`.

```json
{"window":123,"activate":true,"controls":true}
```

A plain snapshot does not request a focus switch. Use `activate:true` when switching to a known window. The default is fast OCR. Set `controls:true` to include UI Automation nodes. See [controls](./controls.skill.md) for actions.

| CLI request | Purpose |
|---|---|
| `snapshot --window 123 --activate --fast --llm` | Focus and read a compact observation |
| `snapshot --window 123` | Full view with accessible controls when available |
| `state --window 123` | Request focus by default. Use `--no-activate` to suppress it |
| `snapshot --window 123 --no-screenshot` | Inspect accessible controls only |
| `snapshot --window 123 --save-screenshot PATH.png` | Export outside the session before cleanup |

In the compact state, `buttons` and `text` rows are `[label,x,y]`, `dialogs` rows are `[title,left,top,width,height]`. Use the top-left of the screenshot as the origin, in screenshot pixels. Pass the returned x and y directly.

Use the current report if it answers the task. If evidence is missing, narrow the query or request controls. Treat `next` as a hint and `review_image` as a warning. Verify any uncertain target before input. For unresolved targets, unlabeled icons or visual comparisons, request `include_image: true` in MCP or `--include-image` in the CLI to get a fresh image when the report omits the path.

Read `state.screenshot.path` at most once per observation. Track the window and `observation_id`, since the same file path can hold a new frame. After a timeout, check current state before retrying any action. Export only when needed.

With `find` and `controls: true`, a unique OCR and control match returns the control row once. Use `matched_control` with the current observation ID when the control supports the action.

## Deltas

Start with `{"window":123,"delta":true}`. On later calls add `"base_id":"PREVIOUS_ID"` or use `snapshot --window 123 --fast --delta --base-id PREVIOUS_ID`. Keep one baseline per window and query. Reset on `baseline:true`. If `base_id` matches, remove each row in `removed` once before adding returned rows. Always store the newest `observation_id`. A false `rows_changed` covers only the reported rows. Reobserve the full view on a mismatch. See [OCR](./ocr.skill.md) for `local_ocr`.
