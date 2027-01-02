# 当前页面的浏览器操作实验

## 单次扫描批量取值

源码实验入口 `web-cached.ps1` 依赖已启动的普通权限主包 CLI 会话，限前台窗口。沿用下文独立进程的请求格式，扫描时使用 Windows UI Automation 的 CacheRequest 批量获取按钮和链接属性，单次扫描内有效。执行前重新读取文档、标签、运行时标识、位置和命中目标。直接执行仅支持 UIA。主包调度和正式包继续使用原有的 `web-live.ps1`。

在 Lab 源码根目录对照测试，分别运行以下命令。密集页核验前 40 个结果、顺序和截断标记，首轮计时包含启动开销。

```powershell
$main = '../Slidehand-for-any-agent/slidehand-0.4.8-win-x64.zip'
./tests/web-current.ps1 -MainZip $main -Accessible -Dense -ReadOnly -Rounds 12
./tests/web-current.ps1 -MainZip $main -Accessible -Dense -ReadOnly -Rounds 12 -Cached
./tests/web-current.ps1 -MainZip $main -Accessible -Cached -Chinese
```

用当前前台浏览器的实际窗口编号替换 123。一次只启动一个执行器。

```powershell
pwsh -NoProfile -File ./web-cached.ps1 -Main 'C:\Slidehand' -Window 123
```

## 等待控件出现

仅限源码实验入口 `web-cached.ps1`。在同一目录保留 `WebChangeSignal.cs` 和 `web-live.ps1`。向运行中的实验入口发送一行 JSON。

```json
{"op":"scan","wait_for":"加载完成","timeout_ms":1500}
```

先按完整名称查询可见、可用且支持调用的按钮或链接。目标存在时立即返回，目标缺失时订阅当前窗口的 UIA 结构、名称、启用和可见性变化。订阅后立即复查，事件只唤醒等待，仍需查询确认。没有通知时约每 150 毫秒检查一次。等待结束释放监听器。普通 scan 和 invoke 不启用事件订阅。

返回的 `controls` 只含唯一目标，`partial=true`，可用新的 `observation_id` 和索引 0 单独发起 invoke。wait 中的 checks、events、ms、wake 分别表示查询次数、事件唤醒次数、等待耗时和最后一次查询的触发来源。计数不包含被合并的事件。

名称区分大小写，最长 160 字符。等待预算为 0 至 5000 毫秒，默认 1500，0 只检查一次。同步 UIA 调用可能使实际耗时稍长。超时返回 `target_timeout`，同名冲突返回 `ambiguous_label`。每次 scan 都会使上次的观察编号失效。发生取消时停止整个任务。

用隔离的本地 Edge 页面复测。第二条命令禁用事件以检查定时兜底。

```powershell
./tests/web-current.ps1 -MainZip $main -Accessible -EventWait
./tests/web-current.ps1 -MainZip $main -Accessible -EventWait -TimerOnly
```

## Lab 0.2.1 的主包调度

主包 0.4.4 在 Lab 解压目录运行 `pwsh -NoProfile -File .\host-0.4.4.ps1 -LegacyMain 'C:\Slidehand' -Window 123`，后台只读时追加 `-ReadOnlyPid 456`。替换主包路径和窗口、进程编号。此入口只接受 0.4.4。

将配套 Lab 的 `web-live.ps1` 放入主包的 `lab-web` 子目录。主包控制器必须已登记该脚本的 SHA-256。启动主包 CLI 会话后，用 PowerShell 7.4 或更高版本运行以下命令。123 需换成前台浏览器窗口编号。

```powershell
pwsh -NoProfile -File .\cu.ps1 lab --window 123
```

主包验证并加载组件，管理连续操作的顺序和输入方式。Lab 查找和核验当前页面的按钮、链接，不另开会话。保持标准输入打开，逐行发送 JSON，每次等回复后再发下一条。下面对应本地 `tests/web-input.html`，用扫描结果替换快照编号和首步索引。

```jsonl
{"op":"scan"}
{"op":"chain","observation_id":"替换为扫描返回值","index":0,"steps":[{"text":"开始核验","input":"mouse","expect":"确认回车"},{"text":"确认回车","input":"enter","expect":"确认空格"},{"text":"确认空格","input":"space","expect":"三步通过"}]}
```

单步 `invoke` 和连续操作的每一步都支持 `input`。默认 `auto` 在控件支持 InvokePattern 时使用 UIA，缺少该模式时选择鼠标。可指定 `uia` 或 `mouse`。仅当目标已有键盘焦点时可指定 `enter` 或 `space`，空格仅限按钮。需要 UIA 能定位目标，窗口失焦、目标被遮挡或无法核实时停止。已派发的操作不会改用其他方式重试。

连续操作允许 2 至 12 步，下一步的 `text` 必须完整匹配上一步的 `expect`。跨页时填写 `expect_title`。主包先检查整组请求，每步核验通过才继续，执行期间检查 30 秒时限、取消和连接状态。成功返回 `completed` 和实际输入方式 `inputs`。中途失败时查看 `step`、`completed` 和 `dispatched`。收到 `outcome_unknown` 时重新观察，禁止重放。按 Esc 或断开输入流后停止后续操作。

后台读取需追加 `--read-only-pid 456`，将 456 换成目标进程编号。此时只接受 `{"op":"read","pin":true}`。下文旧版独立入口仍支持单步 UIA，键鼠和连续操作需要主包入口。

构建后在 Lab 源码目录或解压目录运行以下测试。默认使用同级主仓库的原版 0.4.4 压缩包，可用 `-MainZip` 指定配套主包的预演 ZIP。脚本使用隔离的 Edge 访客窗口，键鼠测试会移动光标并发送按键。

```powershell
pwsh -NoProfile -File tests/web-current.ps1 -Controller -Chain -Managed -Rounds 2 -Escape
pwsh -NoProfile -File tests/web-current.ps1 -Physical -Managed
pwsh -NoProfile -File tests/web-current.ps1 -Controller -LocalFlight -Tab -Cover -Managed
```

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

## 常驻执行器与 .NET 界面自动化

先用 Windows 主包 0.4.4 启动命令行会话，执行器需要 PowerShell 7.4 或更高版本。两个进程应使用相同的 `ACU_HOME`。从主包窗口列表取得前台浏览器的编号，替换示例中的 123。会话期间保持标准输入打开。

```powershell
pwsh -NoProfile -File .\web-live.ps1 -Main 'C:\Slidehand' -Window 123
```

每行发送一个 JSON 对象，收到回复后再发下一条。以下示例对应本地英文测试页，第二条请求需填入首次扫描返回的编号。

```json
{"op":"scan"}
{"op":"invoke","observation_id":"REPLACE_WITH_SCAN_ID","index":0,"text":"Run test","expect":"Complete"}
```

按扫描结果填写索引、完整名称和最新快照编号。选择名称唯一且已启用的按钮或链接。同一文档内执行操作时，预期控件应在执行前不存在、执行后出现。操作后重新扫描。若配置的间隔为 1000 毫秒，可立即操作已核验的下一目标。其他目标遵循主包的操作间隔。

在当前标签页跳转时，用 `expect_title` 指定目标文档的完整标题，且须与当前标题不同。执行器会重新定位文档，最多等待 5 秒，确认标题匹配且预期控件唯一。同页核验最多等待 1.5 秒。每次执行后重新扫描。仅凭标题无法确认网站身份。

```json
{"op":"invoke","observation_id":"REPLACE_WITH_SCAN_ID","index":2,"text":"Open order","expect_title":"Slidehand Lab Web Fixture - Order","expect":"Confirm"}
```

执行器会检查前台窗口、控件身份和位置、点击位置实际命中的控件、桌面状态及取消信号。结果不明时禁止重试。用户取消后立即停止。标准输入关闭、会话结束或收到取消信号时，执行器退出。当前不支持由 MCP 占用的会话、多文档操作和新标签页操作。也可单独使用 Rust 的 OCR 扫描。

运行 `pwsh -NoProfile -File tests/web-current.ps1 -Live -Managed -Tab -Navigation -Rounds 5 -Escape`，测试重名控件、延迟加载、跨页跳转、旧请求拦截和模拟取消。

主包 ZIP 位于同级主仓库目录时，运行 `pwsh -NoProfile -File tests/web-current.ps1 -Live -Managed -Tab -Rounds 12 -Escape`。测试会创建普通权限的临时交互任务，用 Edge 访客窗口打开本地页面，并模拟会话取消。日常使用时，执行器直接操作当前窗口。

开发机实测 24 次操作均完成核验。含进程启动的首次扫描耗时 963 毫秒。预热后扫描中位数为 16 毫秒，P95 为 24 毫秒。操作含核验中位数为 57 毫秒，P95 为 64 毫秒。切换到无关控件耗时 1001 毫秒，空闲时取消耗时 78 毫秒。样本来自小型本地页面，不含模型和网络耗时。

## Rust 命令行入口

以下示例用于从源码构建。在实验分支根目录用 PowerShell 7 运行，保留已发布的附属包和主包可执行文件。已解压 0.2.1 附属包时，可直接将 `$lab` 指向包内的 `lab.exe`。

```powershell
cargo build --release --locked --manifest-path native/Cargo.toml
$lab = "$PWD/native/target/release/cu.exe"
$main = 'C:\Slidehand'
& "$main/cu.exe" session start
& "$main/cu.exe" windows
```

使用已解压的 Windows 主包 0.4.4 或更高兼容版本启动命令行会话。两个进程应使用同一个 `ACU_HOME`。若 MCP 已占用会话，执行器会拒绝接入。目标 Chromium 窗口须在前台。无需浏览器扩展、新配置文件或调试端口。

```powershell
$id = 123 # 替换为实际的前台窗口编号。
& $lab web scan --main $main --window $id
```

返回行格式为 `[index, role, label]`，依次表示索引、角色和标签。确认目标后，使用对应的快照编号和完整标签。对 UIA 按钮和链接使用 `invoke`。只有 OCR 找到唯一文本且用途明确时才使用 `click-text`。正文也可能被识别为候选，不能仅凭文字判断控件能否点击或是否启用。

```powershell
& $lab web invoke --main $main --window $id --observation-id 'STAMP' --index 0 --text 'Run test' --dry-run
& $lab web click-text --main $main --window $id --observation-id 'STAMP' --index 0 --text 'Run test' --dry-run
& "$main/cu.exe" session stop
```

仅在操作获授权后移除 `--dry-run`。执行后重新扫描核实结果。结果不明时禁止重复操作，用户取消时立即停止。临时网页快照包含标签和窗口信息，保存在主包会话目录中。IA2 目前仅检测接口是否可用。

## Rust 命令行测试

在源码目录执行 `.\tests\web.ps1 -TreeOnly` 可以独立检查 Edge 测试页，无需旧版安装包。Rust 只读到外层节点时会报告 `WEB_SPARSE`，随后用 PowerShell UIA 在同一窗口核对按钮、输入框和重名项。若仅第二条路径通过，不能据此认定 Rust 能完整解析该页面。日常网页操作使用 PowerShell 的 `web-live.ps1`。

运行 `pwsh -File tests/web-current.ps1 -ReadOnly` 进行预检。省略 `-ReadOnly` 会尝试在本地 Edge 测试页执行输入。测试使用临时访客配置。初次测试中 UIA 返回访问被拒绝，OCR 预检通过，Windows 拦截了物理输入。Rust 路径的 UIA 调用和实际点击仍未验证。
