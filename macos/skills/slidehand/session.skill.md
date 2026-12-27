# Sessions on macOS

Only on user request, run `./bin/acu-mac config set --capture-overlay on` before starting a session to allow the overlay in external display recordings. Use `off` to restore the default. This persistent preference may affect screenshots too. Slidehand does not start or stop an external recorder.

Resolve the plugin root two directories above this file. Register the complete plugin in the host's plugin panel and let it load the bundled skill. See the [README](../../README.md) for setup and permissions.

Build the source package once with `sh verify.sh` in the root on macOS before registration. Check `bin/acu-mac doctor` for Accessibility, Screen Recording and Input Monitoring. The user grants permissions. Keep the executable path stable. Vision is built in.

## MCP

The bundled server runs `bin/acu-mac mcp` over stdio. Use the host's registered tools. Each tool result contains JSON text in `content[0].text`. Check `isError`, then the decoded `ok` and `error.code`.

1. Call `acu_session` with `{"action":"start"}` when desktop control is needed. Reuse that connection for the task. Use `{"action":"status"}` for diagnostics.
2. Call `acu_windows` with `{}`. Match the app and title and verify the window ID. Choose one unambiguous window.
3. Observe with `acu_snapshot`, then use `acu_batch` even for a single input step.
4. Call `acu_session` with `{"action":"stop"}` for the session you started. Never stop another client's session after `session_in_use`.

## CLI

Use the absolute path to `bin/acu-mac` for CLI examples in these guides. Use one lifecycle for the whole task. Do not start a second CLI session when MCP already owns one.

The overlay is managed by the user GUI launchd domain.

- Run `session start --agent-managed`, optionally with `--agent-name NAME`. Check `session status`. Use `apps` or `windows` to locate the target. Run `session stop` when finished or on failure.
- Launch an authorized app or document with `launch --path PATH`. Pass app arguments with `--args-json` and a JSON string array. Refresh the window list after launch.
- Inspect preferences with `config show`. For requested changes use `config set --edge-glow on|off` or `config set --cursor-marker on|off`. The marker leaves the system cursor intact.
