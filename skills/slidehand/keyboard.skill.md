# Keyboard input

Consecutive plain `type --text` calls can continue immediately when Windows confirms the same focused Edit control. A newline, Tab, separate key command, changed or unverifiable field, or explicit `--action-gap-ms` keeps normal spacing. Prefer one call per text block.

Confirm the intended field and window before typing. Use a recent control index when available. Replace the example ID and index with values from the current observation.

| Intent | CLI step |
|---|---|
| Focus and type | `type --window 123 --element 4 --text "Example" --observation-id ID` |
| Type into the focused field | `type --window 123 --text "Example" --interval-ms 40` |
| Read UTF-8 text from a file, CLI only | `type --window 123 --text-file PATH` |
| Tap or chord | `key --window 123 --key enter` or `key --window 123 --key ctrl+a` |
| Hold a modifier | `key-down --window 123 --key ctrl` |
| Release it | `key-up --key ctrl` |

Use `type` for Unicode text and `key` for physical key names. Interval is 0 to 2000 ms. Newlines and tabs can submit or move focus. Check the user's intended effect before entering multiline text. Leave credentials to the user.

For MCP use [acu_batch](./batch.skill.md) with one string array per step. Hold one key at a time per command. A held key persists across calls in the same session. Release it immediately after the intended clicks. Release is not conditional. Focus loss can clear a hold. Reobserve before continuing. If release fails, stop the session and inspect `release_failed`.
