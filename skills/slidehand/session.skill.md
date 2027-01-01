# Windows 会话管理

按 Esc 后，即使重启也保持暂停。立即停止全部工作并等待用户。仅在用户明确要求开始或继续桌面操作时检查状态。若仍暂停，调用 `acu_session` 并传入 `{"action":"resume"}`，或执行 `session resume`。随后启动新会话并重新观察。禁止重放已取消的批次。

仅在用户要求时，于启动会话前运行 `cu.exe config set --capture-overlay on`，让外部录屏包含覆盖层。设为 `off` 恢复默认值。此偏好长期保存，也可能影响截图。Slidehand 不会启停外部录屏程序。

插件根目录位于本文件上两级。先在宿主的插件栏注册完整插件，再由宿主加载内置技能。安装和权限设置见[说明文档](../../README.md)。

在交互式 PowerShell 中执行 `cu.ps1 doctor`。安装时运行 `cu.exe gpu-probe`，启用可选显卡组件前先阅读 [OCR 设置](./ocr.skill.md)。

## MCP 接入

内置服务通过标准输入输出运行 `cu.exe mcp`。使用宿主已注册的工具。每个结果的 `content[0].text` 包含 JSON 文本。先检查 `isError`，再检查解析后的 `ok` 和 `error.code`。

1. 需要操作桌面时，调用 `acu_session` 并传入 `{"action":"start"}`，整个任务复用该连接。诊断时使用 `{"action":"status"}`。
2. 用 `{}` 调用 `acu_windows`，核对应用、标题和窗口编号，选定唯一目标。
3. 先用 `acu_snapshot` 观察，再用 `acu_batch` 操作，即使只有一步输入也一样。
4. 调用 `acu_session` 并传入 `{"action":"stop"}` 关闭自己启动的会话。收到 `session_in_use` 时不得停止其他客户端的会话。

## 命令行接入

使用 `cu.ps1` 的绝对路径执行指南中的命令。整个任务复用一个会话。若 MCP 已占用会话，不要另开命令行会话。

若宿主每次命令结束后都会退出，请先在交互式 PowerShell 中执行一次 `cu.ps1 host provision`，移动或升级后重新执行。用 `host status` 检查 `task_valid`。使用托管模式时，在启动 MCP 前运行 `host start`。直接启动 MCP 无需计划任务。

- 运行 `session start --agent-managed`，可加 `--agent-name NAME`。用 `session status` 检查状态，再用 `apps` 或 `windows` 定位目标。完成或失败时运行 `session stop`。
- 用 `launch --path PATH` 打开已获授权的应用或文档。启动 EXE 时，每个参数分别传入 `--arg=VALUE`。启动后刷新窗口列表。
- 用 `config show` 查看偏好。按用户要求使用 `config set --edge-glow on|off` 设置边框，或用 `config set --cursor-icon PATH` 指定 PNG 光标。`default` 恢复内置图标。默认不替换系统光标，仅在用户明确要求时更改 `--replace-system-cursor`。
