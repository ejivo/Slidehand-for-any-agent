# Recovery

Read the returned error code and the latest state. A successful input response means dispatch succeeded. Check the resulting UI before assuming the task succeeded.

| Signal | Next action |
|---|---|
| Physical Esc or `user_cancelled` | Stop input, close only your own session and wait for the user to resume. |
| `session_in_use` or a busy command lock | Leave the existing owner in control. Check `acu_session` with `{"action":"status"}`. |
| `no_active_session` or session stopped | Check for cancellation. Restart only for an ongoing authorized task. Observe again. |
| `desktop_locked` or an OS permission prompt | Stop desktop input. Leave unlocking and permission changes to the user. |
| `activation_failed` or `focus_changed` | List windows again. Check for an owned dialog and confirm the exact ID. Request activation on a fresh observation. Stop if focus cannot be verified. |
| `stale_observation`, `no_observation` or obscured point | Discard the old coordinates, element and observation ID. Reobserve the target. |
| `text_not_found`, `unstable_label`, `ambiguous_label` or `ocr_unconfirmed` | Inspect the current screenshot or accessible controls. Do not guess a click. |
| Disconnect, timeout, failed refresh or uncertain delivery | Check the actual UI and pending keys. Do not replay the batch or issue a second click without verification. |

Use `bin/acu-mac doctor` for permission diagnostics. Check the final executable path after a rebuild. See [session setup](./session.skill.md).
