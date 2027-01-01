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
- 同一会话内输入至少间隔 1 秒，跨调用也适用。观察、松键及[同一输入框续写](./keyboard.skill.md)可立即执行。用 `expect-text` 核验必要结果，布局改变后重新定位。需要延时可在下一步加 `"--action-gap-ms","3000"`，范围 1000 至 5000 毫秒，受配置下限约束。
- 步骤可读取界面、检查文字、发送输入或操作控件。新快照会替换旧编号。第一步使用最新编号。后续操作依赖新布局时，先读取结果，再开新批次。
- 可选步骤要明确指定窗口，并加 `"--if-text","Details","--if-wait-ms","500"`。等待范围 0 至 5000 毫秒，默认 0。未命中只跳过该步。松键不能附加条件。若余下步骤都依赖某个标签，用 `expect-text`。
- 检查 `batch.completed`、`batch.skipped` 和 `batch.final`。只返回最后一步的结果。需要 `batch.final.state` 时以快照结束。仅在支持的独立输入命令中使用 `--refresh-llm` 和 `--refresh-fast`。
- 失败时查看从 1 开始的 `batch.step`、`batch.command` 和可能出现的 `release_failed`。先前步骤可能已生效。插件会尝试释放本批次新按住的键。[重试前重新观察](./recovery.skill.md)。
