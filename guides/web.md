# Current-page browser experiment

## 携程查票实测

2027 年 1 月 1 日在 Edge 访客窗口测试深圳至北京单程经济舱。每个日期打开一次携程结果页，在同页交替执行 10 次主包 0.4.4 托管 CLI 快照和 Lab 常驻进程的只读请求 `{"op":"read"}`。主包计时包含 CLI 启动，Lab 已预热。Lab 读取当前文档前 12000 个字符，多文档时只接受唯一可辨别的顶层文档。操作路径仍拒绝多文档。

```powershell
pwsh -NoProfile -File tests/web-current.ps1 -Managed -Rounds 10 -FlightWindow 123
```

当前复测只读取已打开且未最小化的航班结果页。将 123 换成窗口编号，默认采样一次。多轮复用同一窗口和文档，不新开、刷新、提交查询或关闭浏览器。前台接入时可对照主包 OCR，失焦后停止。后台接入时绑定窗口、进程和文档，仅允许带 pin 的正文读取，不截图、不激活窗口、不执行操作。检测到文档变化、验证或限流时停止。下表为旧版测试记录，耗时不适用于新的文档核验流程。

本地复测用 `pwsh -NoProfile -File tests/web-current.ps1 -LocalFlight -Tab -Cover`，去掉 `-Cover` 可在无遮挡时复测。

| 出发日 | 从启动 Edge 到首次取得含机场和起价的正文（毫秒） | 主包快照（毫秒） | Lab 正文（毫秒） |
|---|---:|---|---|
| 1 月 29 日 | 4825 | 190 183 456 465 429 446 460 512 526 472 | 45 45 40 70 60 47 44 46 51 47 |
| 1 月 30 日 | 5201 | 445 427 414 482 462 478 477 472 485 500 | 39 42 63 44 43 43 53 53 53 57 |
| 1 月 31 日 | 5747 | 474 494 448 473 505 505 488 478 517 466 | 67 54 43 50 52 44 56 43 52 58 |

主包和 Lab 的读取中位数分别为 472.5 和 48.5 毫秒。连续文本中可匹配两端机场、时刻和起售价的报告分别为 0/30 和 30/30。OCR 结果可能按屏幕列排列，匹配失败不代表所有字段都缺失。首屏耗时包括浏览器启动、会话初始化、固定等待、主包激活和 Lab 预热。未测截图交给模型后的识别耗时、整段订票流程或独立网络加载时间。

## 全中文压力测试

在实验分支根目录运行以下命令。脚本使用临时 Edge 访客窗口、主包托管会话和本地中文工单页，不访问真实业务系统。

```powershell
pwsh -NoProfile -File tests/web-current.ps1 -Chinese -Managed -Rounds 12 -Escape
```

每轮核验 11 次操作，覆盖跨页往返、延迟显示、禁用后恢复、生僻字和中文标点。另检查 18 次拒绝，包含同名项、前 40 项之外的同名项、五个近似名称以及每次操作后的旧请求重放。测试页有 240 条工单，每次扫描都会检查误触标记。

开发机复测 12 轮，132 次操作通过，216 次请求按预期拒绝。热扫描中位数 27 毫秒，操作含核验中位数 90 毫秒，P95 为 994 毫秒。模拟取消后 69 毫秒退出。该组数据只覆盖 .NET UI Automation，未测中文 OCR。

## Persistent .NET UI Automation worker

Use an active Slidehand Windows 0.4.4 CLI session and PowerShell 7.4 or newer. Pass the foreground browser window ID from the main CLI. Use the same ACU_HOME. Keep stdin open for the session.

```powershell
pwsh -NoProfile -File .\web-live.ps1 -Main 'C:\Slidehand' -Window 123
```

Send one JSON object per line. Read each reply before sending the next request. Example for the local fixture

```json
{"op":"scan"}
{"op":"invoke","observation_id":"REPLACE_WITH_SCAN_ID","index":0,"text":"Run test","expect":"Complete"}
```

Use the returned index, exact name and fresh observation ID. Choose a unique enabled button or link. The expected control must be absent before dispatch and appear in the same document afterwards. Rescan after dispatch. The confirmed target can be used immediately when the configured gap is 1000 ms. Other targets respect the main action gap.

For navigation within the current tab, add `expect_title` with the exact destination document title. It must differ from the current title. The worker reacquires the document and waits up to five seconds for the title and unique expected control to match. Ordinary same-document verification waits up to 1.5 seconds. Rescan after each dispatch. Titles alone cannot establish a site's identity.

```json
{"op":"invoke","observation_id":"REPLACE_WITH_SCAN_ID","index":2,"text":"Open order","expect_title":"Slidehand Lab Web Fixture - Order","expect":"Confirm"}
```

The worker checks foreground, identity, position, hit target, desktop and cancellation. Never repeat an action with an unknown outcome. Stop on cancellation. The worker exits on stdin EOF, session end or cancellation. MCP ownership, multiple visible documents and new tabs are outside this prototype. Rust OCR scanning remains a separate option.

Use `pwsh -NoProfile -File tests/web-current.ps1 -Live -Managed -Tab -Navigation -Rounds 5 -Escape` to exercise duplicate labels, delayed controls, navigation, replay rejection and simulated cancellation.

Run `pwsh -NoProfile -File tests/web-current.ps1 -Live -Managed -Tab -Rounds 12 -Escape` with the main ZIP in the sibling checkout. The test uses a temporary limited interactive task, a guest Edge window on a local fixture and a simulated session cancel marker. The worker itself uses the current window.

On the development PC, 24 actions completed with verified results. First scan including process startup took 963 ms. Warm scans had a 16 ms median and 24 ms P95. Actions including verification had a 57 ms median and 64 ms P95. Switching between unrelated controls took 1001 ms. Idle cancellation took 78 ms. These measurements exclude model and network time and cover a small local page.

## Rust CLI path

Development source only. Keep the released add-on and main executables unchanged. Build the experimental executable in this checkout with PowerShell 7.

```powershell
cargo build --release --locked --manifest-path native/Cargo.toml
$lab = "$PWD/native/target/release/cu.exe"
$main = 'C:\Slidehand'
& "$main/cu.exe" session start
& "$main/cu.exe" windows
```

Use a CLI session from an extracted Slidehand Windows 0.4.4 or newer package. Both processes must use the same ACU_HOME. An MCP-owned session is rejected. Keep the intended Chromium window in front. No browser extension, new profile or debugging port is needed for the commands.

```powershell
$id = 123 # Replace with the actual foreground window ID.
& $lab web scan --main $main --window $id
```

Inspect the returned rows [index, role, label]. Choose a verified target and use the exact observation ID and label. Use invoke for UIA buttons and links. Use click-text only when OCR returned a unique text candidate and its purpose is clear. OCR can also return plain text. Do not infer clickability or enabled state from text alone.

```powershell
& $lab web invoke --main $main --window $id --observation-id 'STAMP' --index 0 --text 'Run test' --dry-run
& $lab web click-text --main $main --window $id --observation-id 'STAMP' --index 0 --text 'Run test' --dry-run
& "$main/cu.exe" session stop
```

Remove --dry-run only for an authorized action. Rescan after dispatch to verify the result. Never replay uncertain actions. Stop on user cancellation. The transient web observation contains labels and window information inside the main session directory. IA2 support is currently a capability probe only.

## Rust CLI tests

Run `pwsh -File tests/web-current.ps1 -ReadOnly` for preflight. Omitting -ReadOnly attempts input on the local Edge fixture. The fixture uses a temporary guest profile. In the initial test environment UIA returned access denied, OCR preflight succeeded and Windows blocked physical input. UIA invocation and real click delivery remain unverified.
