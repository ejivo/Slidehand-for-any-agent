# Pointer input

Start from a fresh observation. Replace 123 and the sample positions with the actual window ID and screenshot pixel coordinates. For MCP send each command as one string array in [acu_batch](./batch.skill.md).

| Intent | CLI step |
|---|---|
| Move | `move --window 123 --x 160 --y 90` |
| Click | `click --window 123 --x 160 --y 90 --observation-id ID` |
| Double-click | `click --window 123 --x 160 --y 90 --count 2` |
| Context menu | `click --window 123 --x 160 --y 90 --button right` |
| Middle-click | `click --window 123 --x 160 --y 90 --button middle` |
| Long press | `hold --window 123 --x 160 --y 90 --duration-ms 800` |
| Drag | `drag --window 123 --from-x 160 --from-y 90 --to-x 260 --to-y 180 --duration-ms 350` |
| Scroll down | `scroll --window 123 --x 160 --y 90 --dy 3` |
| Scroll left | `scroll --window 123 --x 160 --y 90 --dx -2` |

The default click lasts 50 ms. Positive dy scrolls down, positive dx right. Use `--element INDEX` instead of x and y for an observed visible control. Keep drags inside the target window. Add `--foreground-only` to refuse a focus switch. Reobserve after scrolling, opening a menu or changing selection.

For Windows Settings, use interactive `cu.ps1` for standalone click and scroll. In a batch, `--input desktop` selects the C# compatibility helper for click or scroll, up to 24 wheel steps per axis. Use `cu.ps1 desktop-input click` or `cu.ps1 desktop-input scroll` with the normal arguments for explicit standalone compatibility input. If delivery is uncertain, check the result before retrying.
