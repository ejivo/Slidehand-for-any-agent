# 故障恢复

检查返回的错误码和最新界面。输入请求成功只表示已发出操作，仍须核实界面结果。独立命令行操作刷新后，`screen_changed` 只提示画面变化，应核验预期标签或控件。

| 信号 | 处理方法 |
|---|---|
| 实体 Esc、`paused:true` 或 `user_cancelled` | 立即停止整个任务，包括其他工具。禁止重试。等待用户明确发出新指令后再[恢复会话](./session.skill.md)。 |
| `session_in_use` 或命令锁被占用 | 保留现有客户端的控制权。调用 `acu_session` 并传入 `{"action":"status"}` 查看状态。 |
| `no_active_session` 或会话已停止 | 检查是否已取消。仅在获授权的任务仍需继续时重新启动并观察。 |
| `desktop_locked` 或系统权限提示 | 停止桌面输入，解锁和权限调整由用户处理。 |
| `activation_failed` 或 `focus_changed` | 重新列出窗口，检查应用的对话框并核对编号。获取新快照时请求聚焦，无法核验焦点时停止。 |
| `stale_observation`、`no_observation` 或目标点被遮挡 | 弃用旧坐标、控件和快照编号，重新观察目标。 |
| `text_not_found`、`unstable_label`、`ambiguous_label` 或 `ocr_unconfirmed` | 查看当前截图或无障碍控件，不猜测点击位置。 |
| 断开连接、超时、刷新失败或操作结果不明 | 检查实际界面和仍按住的键。未经核实不要重放批次或再次点击。 |

收到 `ocr_conflict` 时对照完整截图核实候选文字。遇到 `host_unavailable` 时检查 `cu.ps1 host status` 和安装路径。任务过期时在交互式 PowerShell 中用 `cu.ps1 host provision` 重新注册。收到 `host_disconnected` 时先核实实际会话。详见[会话设置](./session.skill.md)。
