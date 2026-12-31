# Recovery

Read the returned error code and the latest state. A successful input response means dispatch succeeded. Check the resulting UI before assuming the task succeeded. For a standalone refreshed CLI action, `screen_changed` is a hint. Verify the expected label or control.

| Signal | Next action |
|---|---|
| Physical Esc, `paused:true` or `user_cancelled` | Stop the entire task, including other tools. No retries. Wait for an explicit new instruction before [resuming](./session.skill.md). |
| `session_in_use` or a busy command lock | Leave the existing owner in control. Check `acu_session` with `{"action":"status"}`. |
| `no_active_session` or session stopped | Check for cancellation. Restart only for an ongoing authorized task. Observe again. |
| `desktop_locked` or an OS permission prompt | Stop desktop input. Leave unlocking and permission changes to the user. |
| `activation_failed` or `focus_changed` | List windows again. Check for an owned dialog and confirm the exact ID. Request activation on a fresh observation. Stop if focus cannot be verified. |
| `stale_observation`, `no_observation` or obscured point | Discard the old coordinates, element and observation ID. Reobserve the target. |
| `text_not_found`, `unstable_label`, `ambiguous_label` or `ocr_unconfirmed` | Inspect the current screenshot or accessible controls. Do not guess a click. |
| Disconnect, timeout, failed refresh or uncertain delivery | Check the actual UI and pending keys. Do not replay the batch or issue a second click without verification. |

For `ocr_conflict` compare the alternative text with the full screenshot. For `host_unavailable` verify `cu.ps1 host status` and the installation path. Re-register an outdated task with `cu.ps1 host provision` from interactive PowerShell. For `host_disconnected` check the actual session before continuing. See [session setup](./session.skill.md).
