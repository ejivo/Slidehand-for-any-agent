# Accessibility controls

Use `acu_snapshot` with `{"window":123,"activate":true,"controls":true}` or CLI `snapshot --window 123 --activate --llm`. Omit `--llm` for full elements under `state.uia.elements`. Use the returned index even after filtering. A fast OCR-only observation does not contain the control tree.

Compact rows use `[index,role,name,flags?,value?]`. Inspect flags for focus and availability. Avoid password fields. Bind the next action to the latest `observation_id`. Replace the example IDs.

- Set an editable value with `set-value --window 123 --element 4 --value "Example" --observation-id ID`. Use `--value-file PATH` for a UTF-8 file via CLI only.
- Use `perform --window 123 --element 4 --action focus --observation-id ID`. Choose an action supported by that control. Other names are `invoke`, `toggle`, `select`, `expand`, `collapse` and `scroll_into_view`.
- Replace a list selection with `select --window 123 --names "A.txt" "C.txt" --observation-id ID`. Use unique exact names in one visible list. Check the returned count. If unsupported, reobserve before using Command-click or dragging.

Reobserve after changes. If the control tree is incomplete, use [OCR](./ocr.skill.md) and a verified visible target. Do not repeat a possibly delivered action through a second input method.
