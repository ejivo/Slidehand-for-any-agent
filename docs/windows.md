<img src="../assets/slidehand.png" alt="Slidehand" width="64">

# Slidehand · Windows 操作手册

**主要开发者** [@zxiu210](https://github.com/zxiu210) · **项目协作** [@ejivo](https://github.com/ejivo)

![Slidehand Windows 蓝色覆盖层与窗口坐标观察预览](assets/windows-overlay-preview.jpg)

解压 `slidehand-0.5.0-win-x64.zip` 后，先用 PowerShell 在插件根目录运行下面两条命令。它们不启动桌面控制，也无需安装 GPU 包。

```powershell
.\cu.exe doctor
.\cu.exe analyze --file .\assets\ocr-check.png
```

检查版本是否为 0.5.0，再看 `vision.text` 中是否出现 `TEST 123`。若文字为空，检查 Windows 的英语 OCR 语言组件。测试图只验证文字识别，无法证明桌面输入权限或独显加速可用。

从 Agent Computer Use 升级时，先结束旧会话并停用旧插件。在新的目录导入 Slidehand。手动注册 MCP 时可以保留原服务别名并更新程序路径。若任务使用独立宿主，切换目录后重新执行 `.\cu.ps1 host provision`。

## 页面记忆与更新

默认按应用可执行路径分库，保存在 `ACU_HOME/page-memory`（默认位于插件的 `.acu-state`）。每库按需增长，上限 800 MB，独立于 1.2 GB 会话缓存。永久库保存控件类型、名称指纹和页面关系，不保存截图、正文、输入值或密码原文。指纹并非加密，仍需保护本地目录。用 `cu.exe config set --page-memory off` 停用，已有库保留，改为 `on` 可恢复。

`page.known` 表示结构曾出现过，`seen_next` 是曾经到达的页面 ID。相同结构可能对应不同内容，浏览器按应用归类。每次操作都需核对实时控件。连续快照开启 `delta` 可在同一会话返回之前页面时对比该页。缺少对应报告就重新取完整快照。跨会话保留结构指纹，首帧仍重新扫描。

更新前退出 Slidehand 和 MCP，在独立目录解压并核对可信来源的新版 ZIP。用 PowerShell 7 从新版目录运行 `.\update.ps1 -Main 'C:\Slidehand'`，路径指向原安装目录。脚本按清单替换程序并自检，成功后删除临时备份，普通错误时回滚。保留用户配置、摘要和匹配的 GPU 文件。GPU 文件有变化时，先把清单指定的 GPU 包解压到新版目录。

## 本地输入诊断

配套的 Lab 执行模块安装在主包的 `lab/slidehand_lab.dll`，安装后重启 MCP 或常驻宿主。用 `cu.exe doctor` 查看 `lab.ready` 和 `lab.executor`。执行模块与主包校验值必须匹配。自编译时先构建可信的 Lab，再将 DLL 的 SHA-256 大写十六进制值设为主包构建环境变量 `SLIDEHAND_LAB_BUILD_SHA256`。运行时修改变量不会改变校验值。

普通操作统一走主包，锁覆盖整个执行和回退过程。未安装或校验失败时主包独立运行。已安装时 Lab 优先处理输入和应用启动，主包管理权限、会话、节奏、截图和核验。Lab 明确拒绝且未派发输入才回退，回包损坏、结果不明、光标移动或用户取消时都不重放。

在启动插件的 PowerShell 中设置 `$env:SLIDEHAND_DIAGNOSTICS='1'`，再运行命令。默认关闭。已运行的宿主需要重启才能继承环境变量。排查结束后运行 `Remove-Item Env:SLIDEHAND_DIAGNOSTICS`。

查看主包安装目录的 `.acu-state/diagnostics/main.jsonl`。配套 Lab 桌面命令使用 `--main 主包目录`，记录在同目录的 `lab.jsonl`。设置了 ACU_HOME 时使用其下的 diagnostics 目录。每个文件约 1 MiB，保留上一份。写入失败时通过标准错误流输出诊断。

按 ts_ms 和 pid 对照 stage、ms、code、win32。阶段耗时可能重叠。成功表示接口已返回，页面变化另用截图确认。遇到 Windows 错误 5 先核对执行文件位置和目录权限，用只读命令复查，避免重放输入。

## Windows 权限档位

运行 `./cu.exe config show` 查看 permission。先停止会话，再运行 `./cu.exe config set --permission low` 切换档位。可将 low 换成 standard 或 turbo。档位保存在当前配置目录，管理员授权不会写入注册表。

- `low` 只观察窗口和截图，使用 snapshot 或 state --no-activate。
- `standard` 是默认档位，用普通权限执行桌面任务。
- `turbo` 要求管理员令牌。仅在可信安装目录和可信 Agent 上使用。确认 UAC 后，该 MCP 连接可以操作管理员窗口。

要跨任务复用 Turbo，在平台的 MCP 配置中将启动命令改为 `pwsh.exe`，参数依次为 `-NoProfile`、`-File` 和安装目录下 `turbo-mcp.ps1` 的绝对路径。需要 PowerShell 7.4 以上和平台持有的标准输入管道，不支持自定义 ACU_HOME。重连时会重新请求 UAC。任务结束调用 session stop 收起覆盖层，平台关闭或连接断开时执行器退出。切回普通档位时断开 Turbo 并恢复默认 MCP 配置。

单条命令可用 `./cu.ps1 turbo session start`，每次单独授权。直接在管理员终端中运行 cu.exe 可获取完整 JSON。

## 0.5.0 的 MCP 接入

用户按下实体 Esc 后，Slidehand 中止桌面操作，阻止自动重启，并通过 MCP 的 `notifications/message` 通知宿主。请将 `params.logger=slidehand` 且 `params.data.code=user_cancelled` 的事件接到宿主的停止当前任务接口，取消剩余工具调用并回到待命。宿主只记录日志时无法强制中断模型推理，后续桌面调用会返回不可重试的 `user_cancelled`。CLI 通过命令结果传递取消状态。

仅在用户明确要求继续或发起新桌面任务后，用 `session status` 检查 `session.paused`。暂停时调用 `session resume` 或 `acu_session` 的 `{"action":"resume"}` 解除暂停，再重新启动会话、观察窗口。停止、重连和普通启动都不会清除暂停。

同一输入框可连续发送多条 `type --text` 纯文本。Windows 确认两次输入的焦点都在同一个非密码 Edit 控件时，自动跳过动作间隔。切换输入框、无法确认焦点、包含换行或制表符、单独按回车以及显式指定 `--action-gap-ms` 时均保留间隔。

![Slidehand Windows 原生架构示意图](assets/windows-architecture.jpg)

将整个 ZIP 解压后作为插件导入。通用插件读取根目录 mcp.json，旧版 Codex 插件读取 .mcp.json。同一个宿主只需注册一次。手动配置时用 cu.exe 的绝对路径作为 command，参数为 `["mcp"]`，传输方式为 stdio。无需开放网络端口。只支持命令行的 Agent 继续用 cu.ps1。

MCP 连接支持多次调用。初始化和列举工具均不会启动覆盖层。在桌面任务开始和结束时显式调用 acu_session。默认在 MCP 进程直接执行，无需注册任务。需要独立宿主时，在交互 PowerShell 注册后运行 `.\cu.ps1 host start`，MCP 会通过命名管道连接已启动的宿主。正常关闭标准输入、空闲十分钟或实体 Esc 也会触发清理或停止控制。强行终止进程后重新检查 session status，必要时从 CLI 执行 session stop。

| 工具 | arguments 示例 |
|---|---|
| acu_session | `{"action":"start"}`、`{"action":"status"}`、`{"action":"stop"}` |
| acu_windows | `{}` |
| acu_snapshot | `{"window":123,"activate":true,"delta":true,"local_ocr":true}` |
| acu_batch | `{"steps":[["expect-text","--window","123","--text","详情"],["snapshot","--window","123","--fast","--llm"]]}` |

将示例窗口号替换为实际 ID。快照默认返回精简 OCR，controls 为 true 时也查询 UIA。批次最多 24 步，单次请求最多 1 MiB。所有步骤参数都用字符串。批次内无需临时文件，禁用读取外部文本文件和导出截图。启动应用、配置插件、注册计划任务和文件导出仍使用本地 CLI。遇到 session_in_use 时不要接管另一连接。连接中断或输入结果不确定时先重新观察。

expect-text 和 click-label 在等待时监听目标进程的可访问性事件，收到通知后重新识别。没有事件时约每 100 毫秒复查一次，另计识别耗时。

## Agent 接入

![Windows 解压、自检与可选独显配置三步流程](assets/windows-quickstart-setup.jpg)

解压 Windows x64 包后，在根目录执行 `.\cu.exe gpu-probe`。这一步不启动桌面会话。仅当 `ask_user` 为 true 时，询问是否启用额外的本地独显识别，告知用户显存占用和首次加载开销。未同意则保留 WinRT。明确拒绝时执行 `.\cu.exe config set --gpu-ocr off`。

通过宿主的插件导入接口注册含 `plugin.json` 的完整目录，确认插件栏中出现 Slidehand，再由插件加载内置技能。保留 `bin`、`assets` 和 `skills`。在交互 PowerShell 中使用 `cu.ps1` 入口，插件可为点击和滚动自动选择输入方式。无需 Python、pip 或虚拟环境。

在 Windows 交互桌面使用 `.\cu.ps1 doctor`。需要跨临时 shell 保活时，在交互 PowerShell 中运行一次 `.\cu.ps1 host provision`，注册当前账户的按需计划任务。随后用 `.\cu.ps1 session start --agent-managed` 启动，`.\cu.ps1 host status` 查看状态，`.\cu.ps1 session stop` 结束会话。移动插件目录或升级旧版后重新注册。默认数据目录为插件下的 `.acu-state`，可设置 `ACU_HOME`。直接模式下 `job_bound` 表示宿主可能回收子进程。

## 可选独显组件

原生 GPU 组件独立编号。主包 0.5.0 配套 [`slidehand-0.5.0-win-x64-gpu.zip`](https://github.com/ejivo/Slidehand-for-any-agent/releases/tag/gpu-v0.5.0)。旧主包不能读取新模型，请先升级主包，关闭旧宿主后将附属包解压至新主包根目录。按主包 `package-files.json` 的 `gpu_version` 选包。没有匹配包时继续使用 Windows OCR。

| 主包后缀 | 附属包后缀 | 使用方式 |
|---|---|---|
| Slidehand 的 `win-x64.zip` | `win-x64-gpu.zip` | 按下文操作 |
| 旧版 `win-x64-rust.zip` | `win-x64-gpu.zip` | 按对应版本说明解压 |
| 旧版 `win-x64.zip`（0.3.5、0.4.0 Python 版） | `win-x64-python-gpu.zip` | 预检通过并征得同意后按包内 `gpu-python/README.md` 离线安装，支持常规 CPython 3.11 至 3.14 x64 |

仅在用户同意后将 GPU 附加包解压至插件根目录，确保 `gpu/onnxruntime.dll` 存在。执行 `.\cu.exe config set --gpu-ocr on`，用内置测试图自检。支持 DirectX 12、专用显存至少 2048 MiB 的独显可尝试启用。可用 `off` 关闭，`ask` 重置。

普通快照优先使用 WinRT。启用组件后，`--find`、`expect-text`、`click-label` 或 `snapshot --compare` 会在本机对照 WinRT 和 DirectML。标签来源为 `both`、`winrt`、`directml` 或 `conflict`。冲突保留另一种读法。双路模式只自动点击双方确认的唯一按钮。可用 `cu.exe analyze --file image.png --compare --repeat 5` 离线测试。

## 运行会话

宿主使用本机命名管道，通过进程身份和本次启动标识核对请求，忽略旧版遗留的 request.json。更新前先结束旧会话。解压后在交互 PowerShell 运行一次 `.\cu.ps1 host provision`，再用 `.\cu.ps1 host status` 检查 `task_valid`。直接调用 cu.exe 的 status 只查询注册标记。连接中断会报告 host_disconnected，先核实实际画面，避免重复执行。

- 用插件目录中 `cu.ps1` 的绝对路径调用命令。Agent 需要操作桌面时运行 `session start --agent-managed`，可附加 `--agent-name`。控制时显示蓝色提示条和边框。
- 用 `windows` 定位目标窗口，用 `launch --path <路径>` 打开应用或文档。向 EXE 传参时，每项用一个 `--arg=<值>`。
- 用 `snapshot` 截取当前前台窗口。用 `snapshot --window <ID> --activate` 显式切换目标。截图坐标从图片左上角开始，控件索引来自本次返回的 `state.uia.elements`。
- 按任务使用 `click`、`hold`、`drag`、`scroll`、`type`、`key`、`set-value` 或 `perform`。传入 `--observation-id` 可以检查观察是否过期。输入成功表示 Windows 接收了输入。动作后的快照可以用 `screen_changed` 查看画面是否变化，也可用 `expect-text` 核对具体结果。
- 同一任务复用当前会话。完成或失败后，在回复前执行 `session stop`。实体 Esc 可取消，收到 `user_cancelled` 时停止操作。若 Agent 中断，后台进程空闲 10 分钟后清理会话。

CLI 返回 UTF-8 JSON。`snapshot --save-screenshot <路径.png>` 可把截图保存到会话目录外。相对路径按调用者的工作目录解析。Chromium 若只暴露部分控件，可用截图定位。

会话内快照和识别缓存共用 1.2 GB（1,200,000,000 字节）的磁盘额度，超限时优先清理最旧文件。会话结束后清理临时数据。通过 `--save-screenshot` 导出到会话目录外的副本由调用者管理。

### 快速截图分析

`snapshot --fast --window <ID>` 用 Windows 本机 OCR 和图像边界分析给出文字、按钮候选及对话框候选，并跳过本次 UI Automation 枚举。对话框底部最多有四个漏读的按钮候选会被单独裁出，合并进行一次补识别。结果放在 `state.vision`，`rect` 为 `[x, y, 宽, 高]`，按钮的 `center` 可作为坐标目标。文字识别依赖已安装的 Windows OCR 语言。

先用文字和控件核对目标。精简报告仅在建议看图或显式请求时写入 PNG。查看无文字图标、颜色或复杂布局时，使用完整快照或加上 `--include-image`。

日常操作用 `snapshot --fast --compact` 获取按钮和文字。检查器在写入前按 1.2 GB 额度回收旧缓存。查询遇到缓存缺失会本地重建，窗口身份和控件验证记录单独保存。仅在结果不明确时请模型查看截图。

### 按文字执行本地操作

连续观察推荐 `snapshot --window 123 --fast --delta --local-ocr`。首次返回精简基线，后续仅返回变化的行及 removed 中的旧行。rows_changed 仅表示可见输出行发生了变化。可传 `--base-id <上一次的 observation_id>`，基线丢失或不匹配会返回新的 baseline。阅读基线时也要保留 truncated 和 review_image 提示。窗口切换、条件查询变化或布局变化后，用完整快照核对位置。

直接连接的 MCP 和常驻宿主均可按需启用局部 OCR，保留最近一个窗口的一帧，最多 64 MiB。每次识别最多三段带上下文的变化区域，最多连续复用八次。区域合计超过半屏、边界不可靠、双路比对、`--find` 和文字操作均走完整识别。`partial` 为真时仅用于观察。

MCP 可向 `acu_batch` 传入 `{"summary":true,"steps":[["click-label","--window","123","--text","展开详情","--verify-text","收起详情","--verify-ms","3000"]]}`。`summary` 省略成功时的 `batch.final`。`batch.verified` 记录核验通过的步骤编号。核验只检查文字是否存在，不能证明该动作导致了变化。失败时若 `batch.phase` 为 `verify`，操作可能已经生效，先重新观察，禁止重放。

宿主可用 `notifications/cancelled` 指定原请求的 `requestId`。主包快照和批次在下次检查时停止，返回 `request_cancelled`。已派发的动作无法撤销。阻塞的系统调用可能延迟响应。实体 Esc 仍会暂停会话。

已知目标和预期结果时，用一次 `batch --file steps.json` 在本机完成查找、点击和验证。下例假设前台窗口 ID 为 123，点击“展开详情”后出现“收起详情”。

```json
[
  ["click-label", "--window", "123", "--text", "展开详情"],
  ["expect-text", "--window", "123", "--text", "收起详情"]
]
```

`click-label` 在全部识别结果中查找整条文字，忽略大小写和多余空白。仅当唯一匹配项为按钮且间隔至少 60 毫秒的两次观察位置相同时，才单击一次左键。重名、移动、消失或失去前台焦点时停止。默认等待 1500 毫秒，可用 `--wait-ms 0` 至 `5000` 调整查找的重试时间，识别和第二次确认另计。

单独运行 `click-label --window 123 --text "展开详情" --dry-run` 只检查目标并返回位置。预演仅作用于当前一步。OCR 可能漏读同名文字或误判按钮，仅用于已授权、可撤销的低风险操作。付款、发送、删除等操作须另行确认目标。若验证失败，先观察实际界面，避免重复点击。

### 给模型的精简输出

用 `snapshot --window 123 --fast --llm` 读取画面。已知目标时用 `snapshot --window 123 --fast --find "保存"`，自动启用精简格式，忽略大小写做子串匹配。去掉 `--fast` 可同时查询辅助功能控件。支持在 batch 的最后一步使用。单独执行点击、键入等动作时，可加 `--refresh-llm` 直接取得下一份快速观察。

- `buttons`、`text` 每行是 `[文字, 中心X, 中心Y]`，`dialogs` 是 `[标题, 左, 上, 宽, 高]`。坐标原点为窗口截图左上角，单位见 `coordinates`。
- `controls` 每行是 `[原始编号, 类型, 名称, 状态, 值]`，末尾空字段省略。焦点控件优先。把原始编号传给 `--element`。
- `matches` 是在本次可用的按钮、文字和控件中匹配的行数，同一目标可能来自多个来源。先匹配再限制显示数量，最多展示 16 个按钮、8 行文字和 24 个控件。对话框作为上下文保留。
- 精简报告优先读文字。按 `next` 提示选择 `report`（读行）、`find`（缩小查询）、`controls`（核对控件）或 `image`（查看原图）。报告可能省略图片路径，视觉任务可直接传 `include_image: true` 或 `--include-image`。仅使用最新观察，出现歧义或 `review_image` 时先核实目标再操作。

### 按名称多选

先观察前台窗口，再用 `select --window 123 --names "A.txt" "C.txt" "E.txt"`，可附加 `--observation-id`。支持在 batch 中调用。命令会替换当前列表的选区，逐一核对可见列表项的完整名称，再通过 UI Automation 选择并读回数量。重名、缺项或跨列表时停止。若应用未暴露列表项，重新观察选区，再决定是否按住 Ctrl 逐个点击。

### 批量执行固定步骤

`batch --file <路径.json>` 在当前会话里执行一组桌面命令。每步是一个 CLI 参数数组。支持截图、检查文字、鼠标和键盘动作以及 UI Automation 操作。可以先取快照，再把已确定的窗口和坐标写进批次。

默认输入间隔为 1 秒，按上一动作结束后的剩余时间计算。普通单击命中已聚焦的非密码编辑框后，可立即键入纯文本。批次内移动后原位单击，或按下 Ctrl、Shift 后单击，经窗口、光标或按键状态核验可跳过等待。指定 `--action-gap-ms` 或配置超过 1 秒的间隔时仍会等待。截图、OCR 和松键无需等待。批次的 60 秒执行预算另计强制等待时间。

慢窗口可在下一步加 `--action-gap-ms 3000`，或运行 `.\cu.exe config set --action-gap-ms 2000` 持久设置最小间隔。两者取较大值，均只接受 1000 到 5000 的整数毫秒数。用 `.\cu.exe config set --action-gap-ms 1000` 恢复默认。若下一步依赖加载结果，请先用 `expect-text --window 123 --text "完成" --wait-ms 5000` 验证目标，布局变化后重新定位。

```json
[
  ["expect-text", "--window", "123", "--text", "输入名称"],
  ["click", "--window", "123", "--x", "200", "--y", "120"],
  ["type", "--window", "123", "--text", "测试"],
  ["key", "--window", "123", "--key", "enter"],
  ["expect-text", "--window", "123", "--text", "保存成功"]
]
```

命令返回成功执行的步数和最后一步的结果，中间动作省略自动刷新。失败时停止，返回失败步骤和已完成步数。已执行的操作可能已经改变界面。每次最多 24 步。`expect-text` 使用前台窗口的本地 OCR，忽略大小写和多余空白，按整条文字匹配。默认等待 1500 毫秒，可通过 `--wait-ms` 调整重试时间。

### 批次条件与输入方式

批次内的步骤可以附加 `--if-text <完整文字> --if-wait-ms 500`，只有目标窗口前台出现该文字才执行这一步。默认不等待，最多 5000 毫秒。未出现时仅跳过该步骤，序号记入 skipped，后续步骤照常执行。需要阻断后续操作请用 expect-text。识别冲突会停止批次。失败时会尝试释放本批次新按下的键，release_failed 记录释放失败的键。key-up 不接受条件。

通过 cu.ps1 执行 batch 时，Windows 设置的点击、滚动和适用的 click-label 会用隐藏的 C# 辅助程序调用同一输入库。也可以给批次内的 click 或 scroll 单步指定 `--input desktop`，每轴滚动不超过 24 格。仅在尚未派发点击或滚动事件时允许切换输入方式。键入指定控件时通过 UIA 聚焦，焦点验证失败即停止。

### 键盘输入

- 用 `type --window <ID> --text "你好"` 键入文本。多行内容可保存为 UTF-8 文件，再用 `type --window <ID> --text-file <路径>` 键入。
- 用 `--interval-ms 40` 设置逐字符间隔，范围 0 到 2000 毫秒。也可用 `--element <索引>` 先聚焦指定控件。
- 单键和快捷键用 `key --window <ID> --key enter` 或 `key --window <ID> --key ctrl+a`。
- 长按用 `key-down --window <ID> --key shift`。命令返回后按键仍保持，Agent 可以继续观察同一窗口或执行其他操作，直到调用 `key-up --key shift`。两条命令都支持 batch，一次指定一个键。窗口失去前台焦点、用户按 Esc 或会话结束时会清理仍按住的键。
- 在文件资源管理器中逐个多选时，先用 `key-down --window <ID> --key ctrl`，依次 `click` 目标文件，再用 `key-up --key ctrl`。框选时可从空白处执行 `drag`。

### 鼠标操作

- 单击用 `click --window <ID> --x <X> --y <Y>`，也可用 `--element <索引>`。每次点击按住 50 毫秒后松开。用 `--button right` 或 `--button middle` 点击右键或中键，用 `--count 2` 双击。
- 长按用 `hold --window <ID> --x <X> --y <Y> --duration-ms 800`。支持控件索引，也可指定鼠标键。默认按住 800 毫秒。
- 拖动用 `drag --window <ID> --from-x <X1> --from-y <Y1> --to-x <X2> --to-y <Y2>`。默认用 350 毫秒移动，可用 `--duration-ms` 调整。
- 滚动用 `scroll --window <ID> --x <X> --y <Y> --dy 3`。竖向 `--dy` 的正值向下，横向 `--dx` 的正值向右。

用 `.\cu.ps1 click …` 或 `.\cu.ps1 scroll …` 操作窗口。Windows 设置优先使用交互 PowerShell 的输入方式。其他窗口从原生程序开始，光标定位失败且点击或滚轮尚未发送时可以切换。若动作可能已送达，先观察实际界面再决定下一步。滚动兼容路径支持每轴最多 24 格。需要显式选择该路径时，可使用 `cu.ps1 desktop-input`。

## 光标与覆盖层

### 在外部录屏中显示覆盖层

在新会话开始前运行 `.\cu.exe config set --capture-overlay on`，再用 `.\cu.exe config show` 检查 `capture_overlay`。默认关闭，用 `.\cu.exe config set --capture-overlay off` 恢复。设置保存在当前配置目录，重启控制会话后生效。

在 NVIDIA App 中开启桌面捕获，或在 OBS 中选择显示器采集。单窗口或游戏采集通常不会包含独立的蓝框与提示条。开启后截图也可能包含覆盖层，影响 OCR。关闭时系统会请求排除覆盖层，但部分采集工具可能忽略此设置。录制、音频和停止录制均由外部软件控制，Esc 只停止 Slidehand 控制。

系统光标替换默认关闭。可使用 `config set --replace-system-cursor on` 开启，或用 `config set --edge-glow off` 关闭边框。自定义光标通过 `config set --cursor-icon <PNG 路径>` 指定，图标左上角为点击位置。传入 `default` 可恢复技能内置的图标。

## 构建原生程序

每次只发布一个组件。主包使用 `v<主包版本>`，独显附属包使用 `gpu-v<GPU版本>`，各自发布 ZIP 和对应的 SHA-256 清单。主包发布说明链接到兼容的 GPU 版本。[GPU 0.5.0](https://github.com/ejivo/Slidehand-for-any-agent/releases/tag/gpu-v0.5.0) 配套 Windows 0.5.0，已发布的 0.4.x 原生主包使用 [GPU 0.4.0](https://github.com/ejivo/Slidehand-for-any-agent/releases/tag/gpu-v0.4.0)。

主包用 `.\build-native.ps1 -WindowsOnly -Preview` 预演，输出到 `native/target/preview`。GPU 用 `.\build-gpu.ps1 -Preview` 预演，输出到其 `gpu` 子目录。预演保留正式包。

完整 Windows 包在 PowerShell 7 执行 `.\build-native.ps1 -WindowsOnly`。需要 .NET Framework 4 的 C# 编译器和 System.Web.Extensions。构建包括 desktop-input.dll 与 batch-input.exe。单独更新 cu.exe 时须保证配套文件来自同一构建。

主包仅读取 GPU 版本和文件哈希，无需安装模型构建依赖。独立发布 GPU 时运行 `.\build-gpu.ps1`。脚本按 `gpu-hashes.psd1` 校验文件，依据 `gpu-versions.psd1` 中的内容摘要复用已验证的 GPU 包。仅当文件变化时更新哈希并为新摘要登记独立版本，保留旧记录。仅构建 macOS 时用 `-MacOnly`。

首次构建可用以下命令准备独立依赖目录，仅用于提取 DLL、模型和许可证。也可以用 `-GpuSource` 指定已有的 `site-packages`。默认依次查找 `.gpu-build` 和 `.smoke-gpu-ocr` 下的 `Lib/site-packages`。

```powershell
py -3.14 -m pip install --only-binary=:all: --no-deps --target .gpu-build/Lib/site-packages -r requirements-gpu.txt
python -m pip install --only-binary=:all: --target native/target/gpu-tools onnx==1.24.0
.\build-gpu.ps1
```

如需重建历史 Python 附属包，保留项目根目录中的 0.3.5 和 0.4.0 Python 主包。使用 Windows x64 的常规 CPython 3.14 和新版 pip 下载四种解释器的依赖，再离线检查和打包。每份约 260 MiB，使用 GitHub Release 附件分发。

```powershell
foreach ($minor in 11..14) {
    python -m pip download --only-binary=:all: --python-version "3.$minor" --dest .smoke-gpu-wheels -r requirements-gpu.txt
    if ($LASTEXITCODE) { throw "CPython 3.$minor download failed" }
}
.\build-python-gpu.ps1
```

在插件根目录运行 `cargo build --locked --release --manifest-path native/Cargo.toml`，将 `native/target/release/cu.exe` 放到根目录，将 `native/target/release/cu-host.exe` 放到 `bin` 目录。下方为覆盖层构建流程。

`bin/cu-overlay.exe` 随插件目录提供。若需要从源码构建，在 Windows x64 的 MSVC Rust 工具链中运行以下命令。

```powershell
$env:RUSTFLAGS = '-C target-feature=+crt-static'
cargo build --release --locked --manifest-path overlay-src/Cargo.toml
Copy-Item overlay-src/target/release/cu-overlay.exe bin/cu-overlay.exe
```

<details>
<summary>附录：实验性扩展的安装与卸载</summary>

**Agent 仅在用户主动询问 Slidehand Lab 或实验性扩展时介绍本节。** 常规安装、独显检测和故障排查时不要主动推荐。用户只询问方法时，仅提供说明，收到明确安装请求后再下载和安装。

主包 0.4.4 支持通过独立目录调用 [Lab 0.1.1](https://github.com/ejivo/Slidehand-for-any-agent/releases/tag/lab-v0.1.1) 和 0.1.0。若在 0.4.3 安装过覆盖式 Lab，先从旧扩展目录运行 `.\install.ps1 -Main 'C:\Slidehand' -Uninstall`，然后升级主包。关闭 MCP 和会话，从新版主包目录执行以下命令。

```powershell
.\update.ps1 -Main 'C:\Slidehand' -LabZip '.\slidehand-lab-0.1.1-win-x64-addon.zip'
```

查看 `doctor` 的 `lab.ready`。卸载用 `.\update.ps1 -Main 'C:\Slidehand' -RemoveLab`。主包核验最低版本、接口和已知二进制哈希。只有包含实验命令的 batch 使用兼容执行器，支持 expect-button、invoke-button、button-delta、带 expect-ready 的 key 和同批快照。跨批次不保留旧执行器的进程内缓存，普通动作请单独提交。实验批次内的快照不更新主包摘要。

#### 0.5.0 的浏览器控件接口

主包负责会话、请求调度和输入，Lab 在同一进程内查找浏览器控件并核验结果。常规主包命令不依赖这个组件。使用主包 0.4.4 时请按 Lab 随包说明运行兼容入口，勿替换主包脚本。

把配套 Lab 的 `web-live.ps1` 放到主包的 `lab-web\web-live.ps1`。主包加载前校验脚本内容，缺失时报 `lab_not_installed`，不匹配时报 `lab_incompatible`。关闭调用进程后移走该文件即可卸载此组件。

用 PowerShell 7.4 及以上版本启动主包 CLI 会话，从窗口列表找到前台浏览器的编号，替换 123。

```powershell
.\cu.exe session start
.\cu.exe windows
pwsh -NoProfile -File .\cu.ps1 lab --window 123
```

保持标准输入打开，每行发送一个 JSON 对象，先发 `{"op":"scan"}`。主包接受单步 `invoke` 或 2 至 12 步的 `chain`。请求示例见配套 Lab 的 `guides/web.md`。后台仅允许追加 `--read-only-pid 456` 绑定实际进程后发送 `{"op":"read","pin":true}`。不要复用 MCP 占用的会话。

操作结果不明时停止并重新观察，禁止自动重试。用户按 Esc 后停止任务并待命。结束调用时关闭标准输入，任务完成后用 `.\cu.exe session stop` 结束主包会话。

</details>

