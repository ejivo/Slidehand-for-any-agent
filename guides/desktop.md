# Windows 本地应用执行预览

需要支持 `--verify-text` 的 Windows 0.4.5 主包。Lab 复用主包会话、输入、OCR、覆盖层和 Esc。浏览器入口继续兼容 0.4.4。使用范围为已授权的普通桌面应用。项目禁止游戏自动化。

## 命令行

收到 `input_blocked` 时立即停止并告知用户，不要切换工具重放动作。报告失败步骤、`error.stage`（如有）和总耗时 `elapsed_ms`。`block_ms` 是当前执行块耗时，多步批处理时包含块内各步。不要仅凭错误码推断权限不足。

在纯图形界面需要看图确认时，给 `desktop run` 加上 `--preview 840`（宽度 320 至 1920）。最后一步成功后，主包截取一次目标窗口，跳过文字识别，Lab 返回 `preview.path`、`preview.observation_id` 和 `preview_ms`。同一窗口的预览会被覆盖。默认流程保持不变。

下一次操作使用新观察编号。预览坐标按 `round(x * source_width / width)` 和 `round(y * source_height / height)` 换算为原图坐标。预览是即时截图，转场中可重新观察。若 `preview.ok` 为假而动作已完成，只重新截图，禁止重放点击。

在 Lab 目录用 PowerShell 7.4 运行。主包和 Lab 使用同一 ACU_HOME。示例中的窗口编号、文字和位置必须与实际窗口一致。启动会话后可以连续提交多份计划，任务结束时关闭会话。

```powershell
$main = 'C:\Slidehand'
& "$main\cu.exe" session start
& "$main\cu.exe" windows
$window = 123
$s = & "$main\cu.exe" snapshot --window $window --fast --llm | ConvertFrom-Json
if (!$s.ok) { throw $s.error.code }
$p = @{window=$window; observation_id=$s.state.observation_id; steps=@(
  @{op='seek'; text='显示设置'; x=320; y=260; dy=2; limit=4}
)}
$p | ConvertTo-Json -Depth 6 -Compress | .\lab.exe desktop run --main $main
& "$main\cu.exe" session stop
```

`seek` 先查找整行文字，命中即停，不自动点击。否则向指定位置滚动一轮再查，最多 10 轮。检查的是整个前台窗口。重名文字需重新观察。若已知目标是唯一按钮，可以在下一步使用 `button`。普通文字、识别冲突和不稳定的按钮不会自动降级为坐标点击。

## 操作格式

在 `desktop run` 中，普通坐标 `move` 和 `click` 先由主包检查窗口和快照，再按距离平滑加减速。按约 4 毫秒间隔推进，调度延迟时不跳过中间点。检测到光标被移动、焦点丢失或取消时停止。含修饰键、文字核验、拖动或 OCR 定位的动作以及 MCP 批次仍沿用主包原有节奏。

默认 `--pointer auto`。主包返回尚未执行的指针计划，或起步受阻且光标未离开起点时，可以交给 PowerShell 7 和主包的 `desktop-input.dll` 执行。已派发的点击不会重试。仅由普通坐标移动和点击组成的计划可用 `--pointer powershell` 指定备用派发路径。两种模式都保留主包的会话检查。若仍返回 `input_blocked`，请先停止并重新观察。

每份 JSON 计划最多展开为 24 个主包步骤。位置使用主包截图像素。键鼠步骤必须携带最新快照的 observation_id。滚动、拖动、文字检查或切换窗口后，后续坐标输入需重新观察并另开计划。请勿将密码或敏感输入写入计划，主包批次参数可能出现在本机进程命令行中。

| op | 参数 |
| --- | --- |
| move | x、y |
| click | x、y，可选 button 为 left、right、middle，count 为 1 或 2，modifier 为 ctrl 或 shift，自动松开 |
| hold | x、y、ms，50 至 5000 毫秒 |
| drag | from_x、from_y、to_x、to_y、ms，50 至 5000 毫秒 |
| scroll | x、y、dy，可选 dx，每轴最多 24 格 |
| seek | 同 scroll，另需 text 和 limit |
| type | text，单行纯文本 |
| key | key，例如 shift+home |
| button | text，可选 wait_ms，按主包规则确认按钮后单击 |
| wait | text，可选 wait_ms，仅检查文字是否存在 |
| activate | window、expect，明确切换目标窗口并核对文字 |

普通动作可加 `expect` 和 `timeout_ms` 核验结果，默认 1500 毫秒，上限 5000 毫秒。带修饰键的点击完成后另用 wait。文字出现不代表操作一定成功。失焦、取消或结果不明时停止并检查实际界面，不重放已发出的操作。

## MCP

把无 seek 的计划传给 `.\lab.exe desktop plan`，该命令只生成参数，交由 Agent 向主包的 `acu_batch` 提交返回的 `arguments`。主包负责执行和取消。此模式不注册新工具，也不启动第二个会话。已有 MCP 会话时勿使用 desktop run。示例输入如下。

```json
{"window":123,"steps":[{"op":"button","text":"展开详情","expect":"收起详情","timeout_ms":3000}]}
```

## 自测

从解压目录运行 `pwsh -NoProfile -File tests/desktop.ps1 -MainZip C:\Downloads\slidehand-0.4.5-win-x64.zip`。使用临时 Windows Forms 窗口，会移动光标和输入测试文字。
