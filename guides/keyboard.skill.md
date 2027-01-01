# 键盘输入

左键单击或按 Ctrl+L 后，若 Windows 确认编辑框已聚焦，可立即键入。同一编辑框内连续编辑和按回车无需固定等待。提交时单独发送回车。跳转后用 `key --window 123 --key enter --expect-ready "Show details"` 等待目标页特有的按钮，或用 `expect-text` 核对文字。提交结果不明时禁止重复提交。

输入前确认窗口和输入框。优先采用新快照中的控件索引，并替换示例中的窗口编号和索引。

| 操作 | 命令行步骤 |
|---|---|
| 聚焦后输入 | `type --window 123 --element 4 --text "Example" --observation-id ID` |
| 在当前输入框键入 | `type --window 123 --text "Example" --interval-ms 40` |
| 读取 UTF-8 文件（仅命令行） | `type --window 123 --text-file PATH` |
| 单键或组合键 | `key --window 123 --key enter` 或 `key --window 123 --key ctrl+a` |
| 按住修饰键 | `key-down --window 123 --key ctrl` |
| 松开修饰键 | `key-up --key ctrl` |

用 `type` 输入 Unicode 文本，用 `key` 发送实体按键名称。逐字输入间隔为 0 至 2000 毫秒。换行和制表符可能提交内容或切换焦点，输入多行文本前先核对预期效果。凭据由用户自行输入。

MCP 通过 [acu_batch](./batch.skill.md) 发送，每步使用一个字符串数组。每条按住命令只指定一个键，按住状态可在同一会话中跨调用保持。完成目标点击后立即无条件松键。失焦可能清除按住状态，继续前重新观察。若松键失败，停止会话并检查 `release_failed`。
