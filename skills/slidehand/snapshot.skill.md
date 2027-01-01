# 读取窗口快照

可能返回旧页面时，从首次快照起启用 `delta`。仅当已保存对应的 `base_id` 时合并差异，否则请求完整快照。`page.known` 和 `seen_next` 仅提示跨会话的页面结构，即使页面熟悉，操作前也要核验当前控件。

使用 `acu_windows` 返回的实际窗口编号。MCP 中窗口编号用数字，开关用布尔值，`find` 和 `base_id` 用字符串。

```json
{"window":123,"activate":true,"controls":true}
```

普通快照不会主动切换焦点。切换到已知窗口时用 `activate:true`。默认使用快速 OCR，设置 `controls:true` 可同时获取 UIA 节点。操作方法见[控件指南](./controls.skill.md)。

| 命令行请求 | 用途 |
|---|---|
| `snapshot --window 123 --activate --fast --llm` | 聚焦并读取精简报告 |
| `snapshot --window 123` | 获取完整视图，包含可读取的无障碍控件 |
| `state --window 123` | 默认请求聚焦，可用 `--no-activate` 关闭 |
| `snapshot --window 123 --no-screenshot` | 只检查无障碍控件 |
| `snapshot --window 123 --save-screenshot PATH.png` | 在会话清理前将截图导出到会话目录之外 |

精简报告中，`buttons` 和 `text` 每行为 `[label,x,y]`，`dialogs` 每行为 `[title,left,top,width,height]`。以截图左上角为原点，单位为截图像素，直接使用返回的坐标。

当前报告足够时直接使用。证据不足时缩小查询范围或请求控件。`next` 是建议，`review_image` 是提醒。输入前核验不确定的目标。若目标仍不明确、图标无文字或需要视觉对比，报告又没有截图路径，可在 MCP 中传入 `include_image: true`，或在命令行加 `--include-image` 获取新图。

每次观察最多读取一次 `state.screenshot.path`。同一路径可能写入新画面，需同时跟踪窗口和 `observation_id`。超时后先核实当前状态再决定是否重试，仅在必要时导出。

同时使用 `find` 和 `controls: true` 时，若 OCR 文字与控件唯一匹配，结果只返回一次控件行。控件支持目标操作时，配合当前快照编号使用 `matched_control`。

## 合并差异

首次使用 `{"window":123,"delta":true}`。后续加 `"base_id":"PREVIOUS_ID"` 或使用 `snapshot --window 123 --fast --delta --base-id PREVIOUS_ID`。按窗口和查询分别保存基线，收到 `baseline:true` 时重置。

若 `base_id` 一致，先将 `removed` 中的每一行各移除一次，再添加返回的行。始终保存最新的 `observation_id`。`rows_changed` 为假仅表示报告中的行未变。基线不匹配时重新获取完整视图。`local_ocr` 用法见 [OCR 指南](./ocr.skill.md)。
