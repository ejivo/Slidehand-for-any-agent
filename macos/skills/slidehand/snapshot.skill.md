# Observe a window

Use the actual ID from `acu_windows`. For MCP use a numeric ID, boolean flags and a string for `find` or `base_id`.

```json
{"window":123,"activate":true,"controls":true}
```

A plain snapshot does not request a focus switch. Use `activate:true` when switching to a known window. The default is fast OCR. Set `controls:true` to include Accessibility nodes. See [controls](./controls.skill.md) for actions.

| CLI request | Purpose |
|---|---|
| `snapshot --window 123 --activate --fast --llm` | Focus and read a compact observation |
| `snapshot --window 123` | Full view with accessible controls when available |
| `state --window 123` | Request focus by default. Use `--no-activate` to suppress it |
| `snapshot --window 123 --no-screenshot` | Inspect accessible controls only |
| `snapshot --window 123 --save-screenshot PATH.png` | Export outside the session before cleanup |

In the compact state, `buttons` and `text` rows are `[label,x,y]`, `dialogs` rows are `[title,left,top,width,height]`. Use the top-left of the window in logical points. For Retina screenshots convert PNG pixels using `x * window_size[0] / screenshot.width` and `y * window_size[1] / screenshot.height`.

Check `state.screenshot.path` or a full observation if the target is missing, duplicated, truncated or marked `review_image`. Temporary screenshots can be replaced by later observations. Export only when needed. A fresh snapshot replaces the previous observation ID for that window.

## Deltas

Start with `{"window":123,"delta":true}`. On later calls add `"base_id":"PREVIOUS_ID"` or use `snapshot --window 123 --fast --delta --base-id PREVIOUS_ID`. Keep one baseline per window and query. Reset on `baseline:true`. If `base_id` matches, remove each row in `removed` once before adding returned rows. Always store the newest `observation_id`. A false `rows_changed` covers only the reported rows. Reobserve the full view on a mismatch. See [OCR](./ocr.skill.md) for `local_ocr`.
