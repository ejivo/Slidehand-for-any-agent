# Slidehand 本地模型加速实验

**0.1.0-beta.1 · Windows x64**　[下载 Beta](https://github.com/ejivo/Slidehand-for-any-agent/releases/tag/local-ai-v0.1.0-beta.1) · [从源码验证](#从源码验证) · [热执行基线](BENCHMARK.md) · [压力测试](STRESS.md)

> [!IMPORTANT]
> **模型选型提醒**
>
> 如果计划让模型结合截图判断界面，建议优先选择原生支持图文输入的多模态模型。纯文本模型也能运行，但在需要辨认图标、布局或控件状态时，仅靠文字摘要可能降低判断准确率。
>
> 当前 Beta 只向模型发送文本，尚未接入截图。即使选用多模态模型，也只能使用它的文本能力。

首次试用请下载发布页中的 `slidehand-local-ai-0.1.0-beta.1-win-x64.zip`，自行准备本地 GGUF。实际操作网页还需要 [Slidehand 主包](https://github.com/ejivo/Slidehand-for-any-agent/tree/main) 和 [Windows Lab](https://github.com/ejivo/Slidehand-for-any-agent/tree/experiment/windows-acceleration)。

外部 Agent 给出目标、摘要和允许的动作。本地模型从当前可见的候选项中挑选一步，Lab 执行并核验，模型根据回执和新控件列表继续选择。遇到不确定的结果时，控制权交回外部 Agent。

目前支持 Windows x64 上的 Chromium 前台网页、文本摘要、按钮和链接。暂不支持截图推理、任意桌面程序、输入密码或自动提权。实验组件独立运行，不会替换 Slidehand 主包或 Lab。

## 本地试用

1. 将 Windows x64 试用包解压到可写的本地目录，例如 `C:\SlidehandAI`，在该目录打开 PowerShell 7.4 或更新版本。试用包包含 .NET 和 llama.cpp b13895 的 Vulkan 运行库。
2. 自行选择和取得可信的 GGUF 指令模型，遵循模型的使用许可。程序不会下载权重。已验证 Gemma 4 E2B IT Q4_K_M，其他模型需要兼容 llama.cpp 聊天模板和结构化输出。
3. 将 `config.example.json` 复制为 `config.json`，把 `model` 改为本地 GGUF 文件路径。支持相对配置文件的路径，Windows 路径可用正斜杠。`device` 默认 `auto`，确认设备后可填写 `Vulkan0`。
4. 运行以下命令。`doctor` 检查配置、文件头和运行库位置，`demo` 会实际加载模型，在模拟控件上做两步选择，不触碰桌面。

```powershell
.\slidehand-ai.exe doctor
.\slidehand-ai.exe test
.\slidehand-ai.exe demo
```

默认使用 `low`，思考预算和输出预算各为 64 个 Token。思考支持取决于模型及模板，可在配置中改为 `off`。两个预算合并为生成上限，运行库另行限制思考。内存中的历史提示缓存上限为 128 MiB，模型权重、当前上下文及 GPU 资源另计。推理仅使用本机文件与本地套接字，不开放 TCP 端口。宿主应在会话结束时关闭标准输入。

## 接入已有会话

实测组合为 Slidehand Windows 0.4.8 和 Lab 0.2.2 的网页执行器。先在主包中安装 Lab、开启标准权限的 CLI 会话并确认目标窗口处于前台。运行脚本的进程和主包须使用相同的 `ACU_HOME`。示例文件只适用于 Lab 的本地测试网页。

```powershell
.\run-lab.ps1 -Main $mainRoot -Window $windowId -Task .\examples\web.json
```

脚本只为当前任务开一条执行链，结束时关闭本地模型和 Lab 子进程。主会话仍归调用方管理。按 Esc、会话变更或目标失焦时应停止操作。收到 `outcome_unknown` 时必须由宿主重新确认界面，不能自动重试。

任务包含 `goal`、`summary`、`allowed` 和 `done_when`。每个动作的 `text` 必须精确匹配唯一可见控件，`expect` 指定预期出现的控件，跨页时加 `expect_title`。用 `after` 指定必须已核验的前置动作，文字摘要本身不强制执行顺序。每个动作至多执行一次。压测中出现过白名单内选错按钮的情况。已知唯一目标时，只把该目标列入当前允许项。只允许已获得用户授权的动作，不要把不可逆操作交给模型自行判断。

## 连续任务协议

宿主可保持 `slidehand-ai.exe serve` 进程运行。通过 UTF-8 标准输入输出传输 JSON，每行一条，顺序收发，单次只处理一个任务。收到 `ready` 后模型已预热。以下是宿主发送的单步示例，两行之间要等待回复并核验实际执行结果。

```jsonl
{"op":"begin","task":{"goal":"运行测试","summary":"本地示例页","allowed":[{"text":"Run test","expect":"Complete"}],"done_when":"Complete"},"scan":{"ok":true,"observation_id":"a","controls":[[0,"Button","Run test"]]}}
{"op":"result","receipt":{"ok":true,"verified":true,"label":"Complete"}}
```

- 收到 `dispatch` 后，宿主须核对动作和观测编号，再将 `request` 交给 Lab。模型只能选择候选编号，不能直接执行系统命令。
- 返回真实的 `receipt`。需要下一步时，在同一条 `result` 里附上新的 `scan`。跨页核验还要求 `navigated=true`。
- `done` 表示核验通过，`handoff` 表示停止并交回。两者之后均可开始下一项任务。
- `{"op":"cancel"}` 丢弃当前任务，`{"op":"stop"}` 或关闭标准输入结束进程。宿主应立即拦截取消后的待执行动作，不能依赖模型响应速度来处理急停。

## 执行时间

主要指标 `active_ms` 从预热后的正式扫描开始，到完成或交回为止，包含扫描、决策、动作执行与核验以及进程通信。Lab 初始化、模型装载、预热请求和退出清理都不计入。演示命令使用模拟控件，演示耗时不能当作桌面实测。

| 字段 | 含义 |
| --- | --- |
| `initial_scan_ms`、`rescans_ms` | 正式首扫和各次重扫 |
| `decisions_ms`、`tokens` | 每次模型往返时间和生成量 |
| `prompt_ms`、`generation_ms` | 运行库报告的提示处理和生成耗时，已包含在决策时间内 |
| `invocations_ms` | 执行、必要间隔及回执核验 |
| `total_ms`、`ready_ms`、`warmup_ms` | 启动和生命周期诊断，不参与热执行排名 |

## 从源码验证

使用支持 .NET 10 的 SDK 和 PowerShell 7.4 以上版本。`prepare-runtime.ps1` 只获取指定版本的运行库，并核对 SHA-256。源码目录同样需要自行准备配置和权重。

```powershell
.\prepare-runtime.ps1
dotnet build -c Release
dotnet run -c Release --no-build -- test
.\tests\measure-test.ps1
.\tests\protocol.ps1 -Rounds 5
.\tests\benchmark.ps1 -Rounds 3
.\measure.ps1 -Batch $batchId
.\pack.ps1
```

协议测试用模拟回执。批量测试会打开独立 Edge 访客窗口并操作本地 HTML，需要未锁定的桌面。默认读取相邻主包目录的 0.4.8 ZIP 和 Lab 源码，可用 `-MainZip` 和 `-LabRoot` 指定。每批会输出批次号，逐次记录在 `target/measurements.jsonl`。统计按场景汇总成功任务，单列未完成记录。P95 采用最近秩法，样本很少时接近最大值。

`pack.ps1` 仅打包程序、运行库、许可说明、示例和接入脚本。推理运行库的许可证见 `licenses/llama.cpp.txt` 和试用包中随附的第三方声明。
