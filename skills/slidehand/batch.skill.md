# 批量执行

已知步骤用一次 `acu_batch` 提交，单次输入也适用。外层对象使用 `steps`，每步都是命令行参数组成的字符串数组，窗口编号和坐标也要写成字符串。顶层 `acu_snapshot.window` 使用数字。

将 123 和示例标签替换为当前观察到的目标。以下 `acu_batch` 参数适用于已获授权且可撤销的页面操作。

```json
{"steps":[
  ["click-label","--window","123","--text","Show details"],
  ["expect-text","--window","123","--text","Hide details","--wait-ms","1500"],
  ["snapshot","--window","123","--fast","--llm"]
]}
```

使用 `batch --file steps.json` 时，文件中只写 `steps` 对应的数组。使用 `batch --steps` 时，把数组序列化为一个 JSON 字符串参数。启动应用、文件输入、截图导出和配置均使用命令行。MCP 批次拒绝文件参数。

- 每批 1 至 24 步，限时 60 秒，强制输入间隔另计。每个 MCP 请求或命令行批次文件不超过 1 MiB。
- 默认间隔 1 秒。点击后核实编辑框焦点、同批移到原位后单击、按住 Ctrl 或 Shift 后单击，可跳过等待。显式指定 `"--action-gap-ms","3000"` 或配置超过 1 秒的间隔时保留等待。
- 步骤可读取界面、检查文字、发送输入或操作控件。新快照会替换旧编号。第一步使用最新编号。后续操作依赖新布局时，先读取结果，再开新批次。
- 可选步骤要明确指定窗口，并加 `"--if-text","Details","--if-wait-ms","500"`。等待范围 0 至 5000 毫秒，默认 0。未命中只跳过该步。松键不能附加条件。若余下步骤都依赖某个标签，用 `expect-text`。
- 检查 `batch.completed` 和 `batch.skipped`。不需要最后一步结果时用 `summary: true`，需要 `batch.final.state` 时省略该参数并以快照结束。
- 需要确认目标文字出现时，在对应步骤追加 `"--verify-text","完成","--verify-ms","3000"`，等待范围 0 至 5000 毫秒。`batch.verified` 列出通过核验的步骤。`batch.phase` 为 `verify` 时动作可能已生效，禁止重放。文字已存在时不能据此判断状态变化。
- `request_cancelled` 表示该请求已取消，停止后续操作并重新观察。`user_cancelled` 表示实体 Esc，停止整个任务并等待用户新指令。
- 失败时查看从 1 开始的 `batch.step`、`batch.command` 和可能出现的 `release_failed`。先前步骤可能已生效。插件会尝试释放本批次新按住的键。[重试前重新观察](./recovery.skill.md)。
