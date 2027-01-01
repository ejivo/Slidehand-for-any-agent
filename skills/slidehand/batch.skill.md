# 批量执行

动态背景上有固定按钮时，用 `acu_snapshot` 的 `page_region` 或 `snapshot --window 123 --no-text --page-region 10,20,80,32`。参数依次为原图左上角 x、y、宽、高，最小 12×8。选择包含按钮文字或图标的稳定区域，避开动画、倒计时和透明边缘。确认目标后，将返回的 `page.verify` 原样传给切页动作的 `--verify-page`。只检查选区内的外观，不能据此判断整页或操作结果。

开启页面摘要后，使用 `snapshot --window 123 --no-text` 或稳定的动作预览，确认目标页后记下 `state.page.id` 或 `preview.page.id`。只用 `kind=visual` 且保存成功的编号。再次进入该页时，在切页动作上附加 `--verify-page 编号`，可同时加 `--verify-color`。主包会在批次开始前查本应用的摘要库，执行后连续两帧符合才继续。历史跳转记录 seen_next 仅供参考。

适合尺寸固定、背景稳定的页面。动画、滚动、计时器或分辨率变化可能导致超时。采样也可能漏掉小弹窗或文字变化，涉及提交或消耗资源时另行核实目标。校验超时后重新观察，不重发已执行动作。

已知下一页的固定色块时，在切页动作上加 `--verify-color`，由本机检查成功后再执行后续步骤。以下坐标和颜色仅为示例，须从已核实的目标页面原图取样，不要直接使用缩图坐标或猜测颜色。

```json
{"steps":[
  ["click","--window","123","--x","80","--y","60","--verify-color","160,90,339CFF;380,120,102030","--verify-ms","2000"],
  ["scroll","--window","123","--x","250","--y","240","--dy","-1","--preview","800"]
]}
```

适用于 click、type、hold、scroll、key。支持 1 至 8 个不同像素，建议使用多个独立色块。每个 RGB 通道允许偏差 16，连续两帧全部符合才放行。等待范围 100 至 5000 毫秒，默认 1500。与同一步的 verify-text 互斥。失败时如返回 phase=verify，动作可能已经完成，先重新观察，禁止重放。颜色不能证明交易、发送或资源消耗已成功。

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
