---
name: agent-computer-use
description: Observe and operate Windows desktop app windows through a local CLI. Use for user-authorized GUI tasks that need screenshots, UI Automation, or mouse and keyboard input.
---

# Agent Computer Use

Use the absolute path to `cu.ps1` in the installed plugin root (two directories above this skill). See the [plugin README](../../README.md) for runtime setup and command examples. The host loads this skill after the Agent Computer Use plugin is installed.

1. Start only when the user requests a task that needs desktop control. Run `session start --agent-managed` once per task. Reuse the session across separate commands.
2. Find the requested app with `windows`, or open it with `launch --path <path>`. Run `snapshot --window <ID> --fast --compact` to get local OCR and likely button or dialog coordinates. Add `--activate` to switch focus. Use a button's `center` when its label and context uniquely match the intended target. Open the PNG at `state.screenshot.path` when the target is missing, ambiguous, or `state.vision.review_image` is true. Use a regular snapshot for UI Automation elements if needed.
3. Act on the observed window. Pass the latest `--observation-id` and use `--element <index>` or coordinates measured from the screenshot's top left. Use `--refresh-fast` on an action to get the next compact screenshot observation in the same call. If the app needs time to update, take a new snapshot before deciding what to do next.
4. Run `session stop` when the task ends or fails. Use `--save-screenshot <PNG path>` for captures that need to survive cleanup. If the user presses Esc or the CLI returns `user_cancelled`, stop desktop actions and wait for the user to resume.

For a known sequence within one session, use `batch --file <JSON>` to send the steps together. Use `expect-text` for visible labels that must appear before the next action. Read the failed step before deciding how to recover.

Keep actions within the user's request. Leave password entry, UAC prompts, and secure desktops to the user.

