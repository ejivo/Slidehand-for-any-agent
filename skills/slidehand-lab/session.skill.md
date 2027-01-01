# Sessions on Windows

Esc pauses the task across restarts. Stop all work immediately and wait for the user. Only after the user explicitly requests new or continued desktop work, check status. If paused, use `acu_session` with `{"action":"resume"}` or CLI `session resume`, then start a fresh session and observe again. Never replay a cancelled batch.

Only on user request, run `cu.exe config set --capture-overlay on` before starting a session to allow the overlay in external display recordings. Use `off` to restore the default. This persistent preference may affect screenshots too. Slidehand does not start or stop an external recorder.

Resolve the plugin root two directories above this file. Register the complete plugin in the host's plugin panel and let it load the bundled skill. See the [README](../../README.md) for setup and permissions.

Run `cu.ps1 doctor` from interactive PowerShell. During setup check `cu.exe gpu-probe` and follow [OCR setup](./ocr.skill.md) before enabling any optional GPU components.

## MCP

The bundled server runs `cu.exe mcp` over stdio. Use the host's registered tools. Each tool result contains JSON text in `content[0].text`. Check `isError`, then the decoded `ok` and `error.code`.

1. Call `acu_session` with `{"action":"start"}` when desktop control is needed. Reuse that connection for the task. Use `{"action":"status"}` for diagnostics.
2. Call `acu_windows` with `{}`. Match the app and title and verify the window ID. Choose one unambiguous window.
3. Observe with `acu_snapshot`, then use `acu_batch` even for a single input step.
4. Call `acu_session` with `{"action":"stop"}` for the session you started. Never stop another client's session after `session_in_use`.

## CLI

Use the absolute path to `cu.ps1` for CLI examples in these guides. Use one lifecycle for the whole task. Do not start a second CLI session when MCP already owns one.

For short-lived shells, run `cu.ps1 host provision` once from interactive PowerShell and after moving or upgrading. Check `host status` for `task_valid`. For a managed MCP session, run `host start` before MCP start. Direct MCP needs no scheduled task.

- Run `session start --agent-managed`, optionally with `--agent-name NAME`. Check `session status`. Use `apps` or `windows` to locate the target. Run `session stop` when finished or on failure.
- Launch an authorized app or document with `launch --path PATH`. For an EXE use one `--arg=VALUE` per argument. Refresh the window list after launch.
- Inspect preferences with `config show`. For requested changes use `config set --edge-glow on|off` or `config set --cursor-icon PATH` for a PNG. `default` restores the built-in icon. System cursor replacement defaults to off. Change `--replace-system-cursor` only on explicit request.
