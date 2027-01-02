# Slidehand 本地模型加速实验

**主智能体给出目标后，Windows 上的本地小模型可以根据网页变化决定下一步，减少逐次等待远端回复的时间。**

**0.1.0-rc.1 · Windows x64**　[下载 RC](https://github.com/ejivo/Slidehand-for-any-agent/releases/tag/local-ai-v0.1.0-rc.1) · [从源码验证](#从源码验证) · [热执行基线](BENCHMARK.md) · [压力测试](STRESS.md)

> [!IMPORTANT]
> **模型选型提醒**
>
> 如果计划让模型结合截图判断界面，建议优先选择原生支持图文输入的多模态模型。纯文本模型也能运行，但在需要辨认图标、布局或控件状态时，仅靠文字摘要可能降低判断准确率。
>
> **RC.1 支持按需补图与精确步骤匹配。** 使用视觉功能时，请自行准备兼容的模型与视觉投影文件。

首次试用请下载发布页中的 `slidehand-local-ai-0.1.0-rc.1-win-x64.zip`，自行准备本地 GGUF。实际操作网页还需要 [Slidehand 主包](https://github.com/ejivo/Slidehand-for-any-agent/tree/main) 和 [Windows Lab](https://github.com/ejivo/Slidehand-for-any-agent/tree/experiment/windows-acceleration)。

外部 Agent 给出目标、摘要和允许的动作。本地模型从当前可见的候选项中挑选一步，Lab 执行并核验，模型根据回执和新控件列表继续选择。遇到不确定的结果时，控制权交回外部 Agent。

目前支持 Windows x64 上的 Chromium 前台网页、文本摘要、按钮和链接。RC.1 可结合截图判断候选控件，动作范围仍由任务白名单限定。暂不支持任意桌面程序、输入密码或自动提权。实验组件独立运行，不会替换 Slidehand 主包或 Lab。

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

默认使用 `low`，思考预算和输出预算各为 64 个 Token。思考支持取决于模型及模板，可在配置中改为 `off`。内存中的历史提示缓存上限为 128 MiB，模型权重、当前上下文及 GPU 资源另计。内置推理器仅使用本机文件和本地套接字，不开放 TCP 端口。宿主应在会话结束时关闭标准输入。

## RC.1 执行选项

运行器只在开始决策和成功执行非末步后读取控件。文档暂不可用时等 60 毫秒再读一次。已发出的动作不自动重放。首次扫描计时现在包含等待 Lab 就绪的时间，比较版本时请同时记录总耗时。

- 默认保留 `low`。配置 `"reasoning":"auto"` 时，仅对没有确定答案且不能补图的文本请求追加一次复核。按候选数和提示长度分配 24、48 或 96 个思考 token，受 `max_reasoning_tokens` 限制。具体模型是否支持思考由其对话模板决定。
- `run-lab.ps1 -CompareOcr` 可在提交前核对按钮文字和位置。按主包现有配置使用系统 OCR 或已启用的 DirectML，检查 `timing.ocr_backend` 确认后端。无法核实时停止。独显冷启动可能需要几秒。此选项会采集窗口，即使模型视觉关闭也会本地核验。
- `pixel_only` 和 `focus_buttons` 在边界完整时先裁剪再编码。启用页面记忆时，图片请求按窗口与当前页面指纹区分缓存。页面指纹不能代替实时核验。
- 同一 Windows 用户会话内，模型池按 GGUF 绝对路径防止重复加载。不跨目录共享推理进程。出现 `model_in_use_elsewhere` 时可从原目录运行 `model-unload`，或等待五分钟自动卸载。

开发测试先运行 `dotnet build -c Release` 和 `.\pack.ps1 -Preview`，再执行 `.\tests\model-lease.ps1`。运行 `.\tests\lab-smoke.ps1 -Scene visual-fast -Gpu` 会从与主包相同的目录加载对应 GPU ZIP，在隔离的测试配置中启用双路识别并操作独立 Edge 访客窗口。

## RC.1 图文配置

以 Gemma 4 E2B IT 为例，自行从同一个兼容版本的模型仓库取得主模型和视觉投影 `mmproj-F16.gguf`。将它们放入 `models` 目录，在RC.1 的 `config.json` 中填写实际路径。

```json
{
  "model": "models/gemma-4-E2B-it-Q4_K_M.gguf",
  "mmproj": "auto",
  "device": "auto",
  "reasoning": "low"
}
```

| `mmproj` 设置 | 内置推理器行为 |
| --- | --- |
| `"auto"` | 在主模型目录中查找 `mmproj*.gguf`。只有一个时加载，找不到时只用文本，多个时提示 `choose_mmproj`。 |
| `"models/mmproj-F16.gguf"` | 加载指定文件，支持相对配置文件的路径和本机绝对路径。 |
| 省略该字段 | 仅使用文本，即使目录内存在投影文件。 |

`doctor` 的 `vision_configured` 表示已找到投影配置。启动 `serve` 后查看 `ready.vision`，再用 `tests/vision.ps1` 验证图像判断。文件名匹配不能保证投影兼容。

### 可选的 Ollama 注册

Slidehand 自带的推理器可独立运行。若希望在 Ollama 中另行试用图文模型，先准备上述两份本地 GGUF，并启动本机 Ollama 服务。PowerShell 下可分别执行以下命令。

```powershell
.\register-ollama.ps1 -DryRun
.\register-ollama.ps1
ollama show gemma4:e2b
ollama run gemma4:e2b
```

`-DryRun` 只检查本地配置和文件，不注册模型。正式注册时脚本通过 `127.0.0.1:11434` 将模型和投影交给 Ollama，检查返回能力是否包含 `vision`。默认名称 `gemma4:e2b`，已有同名模型时停止，不覆盖。可用 `-Name slidehand-gemma4:vision` 指定新名称。使用其他模型时请按实际型号命名。脚本不会代为下载权重。

## 接入已有会话

实测组合为 Slidehand Windows 0.4.8 和 Lab 0.2.2 的网页执行器。先在主包中安装 Lab、开启标准权限的 CLI 会话并确认目标窗口处于前台。运行脚本的进程和主包须使用相同的 `ACU_HOME`。示例文件只适用于 Lab 的本地测试网页。

```powershell
.\run-lab.ps1 -Main $mainRoot -Window $windowId -Task .\examples\web.json
```

脚本为当前任务开一条执行链，结束时关闭任务协调器和 Lab 子进程。主会话仍归调用方管理。按 Esc、会话变更或目标失焦时应停止操作。收到 `outcome_unknown` 时必须由宿主重新确认界面，不能自动重试。

### RC.1 模型驻留

首次使用模型时，`serve` 或需要推理的 `serve-task` 会启动本地推理进程，完成预热。最后一次推理结束后空闲 **300 秒** 自动卸载，查询状态不会续期。新任务可在有效期内复用同一份权重，跳过加载和预热。纯规则任务不启动模型。`demo` 单独运行，结束时立即退出。

在相同工作目录下，使用启动任务时的同一入口查询或手动卸载模型。源码运行时可以用以下命令。

```powershell
dotnet .\bin\Release\net10.0-windows\slidehand-ai.dll model-status
dotnet .\bin\Release\net10.0-windows\slidehand-ai.dll model-unload
```

独立程序对应 `.\slidehand-ai.exe model-status` 和 `.\slidehand-ai.exe model-unload`。`loaded`、`pid`、`idle_seconds_left` 分别表示当前范围内的模型状态、进程号和剩余空闲时间。长推理占用管道时可能返回 `model_busy`。手动卸载会影响同一范围内后续需要模型的请求，下次推理会重新加载。

管道限定当前 Windows 用户、登录会话、进程完整性级别、程序目录和工作目录。若 `integrity_sid` 不同，两个入口的模型相互隔离，分别计时。保持同一入口可避免重复占用显存。模型进程可保留推理前缀缓存，任务白名单、操作权限和回执只在各自协调器内有效。程序及权重配置变化后应先卸载旧实例，再启动新版本。

任务包含 `goal`、`summary`、`allowed` 和 `done_when`。每个动作的 `text` 必须精确匹配唯一可见控件，`expect` 指定预期出现的控件，跨页时加 `expect_title`。用 `after` 指定必须已核验的前置动作，文字摘要本身不强制执行顺序。每个动作至多执行一次。压测中出现过白名单内选错按钮的情况。已知唯一目标时，只把该目标列入当前允许项。只允许已获得用户授权的动作，不要把不可逆操作交给模型自行判断。

### RC.1 阶梯执行

单步任务优先检查能否精确匹配。其余任务按文字或图片判断。每一步仍须通过控件匹配、会话检查和执行回执核验。

| `tier` | 何时使用 |
| --- | --- |
| `exact` | `exact_steps` 给出精确顺序，完整扫描中每步目标唯一且满足前置条件时直接调度。该次选择无需模型推理。 |
| `named` | 指令按完整名称选择唯一按钮，例如 `点击“Run test”按钮。`。中文名称使用中文双引号。缺失、重名、扫描不完整时交回。 |
| `semantic` | 对时间和价格排序、翻页、全选、指定设备属性等完整指令做精确匹配。必须在允许项中命中唯一控件。 |
| `pixels` | 指令只指定按钮底色，截图和候选控件框完整。按四个象限采样，只有唯一匹配时才执行。颜色不确定、控件重叠或重复目标会停止。 |
| `text` | 用目标、摘要和候选文字快速选择。 |
| `text_low` | 文字判断不确定、没有可用图片且 `reasoning` 为 `low` 时，增加一次低预算思考复核。 |
| `vision` | 任务明确需要图片，或文字判断不确定且宿主能补图时，结合图片选择。 |

自动匹配的 [名称示例](examples/named.json)、语义匹配与 [底色示例](examples/visual-fast.json) 都要求 `max_steps: 1`、空摘要、没有预设步骤或前置条件，且所有动作使用同一条完成回执、不跨页。指定名称时不会做模糊匹配。指定底色时需要完整的按钮白名单。额外条件写入摘要后会保留模型判断。

单步文字任务可按完整记录编号或明确词组缩小候选集。保留原控件索引，候选数见 `candidates_before` 和 `candidates_after`。编号不存在、出现多个匹配或扫描不完整时停止。多条件任务应在摘要里写明限制。

使用连续 `serve` 时，宿主可以在 `scan.window_scope` 提供由会话、进程和窗口组成的稳定标识。每次仍需提交新观测和截图。仅在按钮框及 128 个采样值都相同时复用上次判色，重新核对本次目标是否唯一。缓存只覆盖该协调器最近一个窗口，不保存截图和动作。不同 `serve-task` 进程之间不共享判色结果。

要单独测试模型，可以设 `verify_with_model: true`，保留原图判色校验。只按底色选择且 `require_image: true` 时，可用 `focus_buttons: true` 试验裁图。模型看到候选框并集区域，最长边最多 512 像素。缩放后任何候选边长不足 16 像素时保留整图。核验和点击均使用原始观测。此项不会替代通用图标或复杂页面判断。

`run-lab.ps1` 使用RC.1  `serve-task`。第一行发送任务 JSON，运行器验证后绑定任务并返回 `ready`。后续 `begin` 只提交扫描，禁止替换任务。纯规则任务会跳过模型加载和预热，`model_loaded` 为假。需要模型时，推理器只生成受语法限制的候选整数，0 代表不操作，外部 JSON 回执协议不变。通用 `serve` 仍为多任务会话预热模型。

在 [精确步骤示例](examples/exact.json) 中，`"exact_steps":["Run test","Check link"]` 指向 `allowed` 内的两个动作。顺序中不能重复名称，前置动作必须排在依赖它的动作之前，只有最后一步的 `expect` 可以匹配 `done_when`。

需要辨认颜色、布局或图标时，参照 [视觉示例](examples/visual.json) 设置 `"require_image":true`。此时图像校验优先于精确匹配，缺图时停止。以下选项仅适用于RC.1  `run-lab.ps1`。

| 参数 | 截图策略 |
| --- | --- |
| `-Vision auto` | 默认先发文字，收到补图请求时采集当前目标窗口。任务明确要求图片时直接传图。 |
| `-Vision required` | 每次正式扫描都附上图片，缺少视觉能力时停止。 |
| `-Vision off` | 不传图片。若任务明确要求图片，返回 `vision_unavailable`。 |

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

RC.1 宿主可在 `ready` 返回 `vision:true` 且能够采集当前窗口时，给每次 `scan` 加上 `"can_image":true`。收到 `need_image` 后，核对返回的 `observation_id` 必须与当前扫描一致，再发送一次 `{"op":"image","image":{...}}`。不要重发原任务、回执或动作。每次观测最多补图一次，失焦、换窗或观测过期时停止。

也可直接在 `scan.image` 中附图。两种形式的图片对象都包含当前 `observation_id`、`mime` 和 `data`。支持 `image/jpeg`、`image/png`，`data` 只填原始 Base64，不传文件路径或 URL。每边最多 1280 像素，解码后文件最大 1 MiB。

## 执行时间

主要指标 `active_ms` 从预热后的正式扫描开始，到完成或交回为止，包含扫描、决策、动作执行与核验以及进程通信。Lab 初始化、模型装载、预热请求和退出清理都不计入。演示命令使用模拟控件，演示耗时不能当作桌面实测。

| 字段 | 含义 |
| --- | --- |
| `initial_scan_ms`、`rescans_ms` | 正式首扫和各次重扫 |
| `tiers`、`images_ms`、`image_bytes` | RC.1 各次判断的层级、截图与编码耗时、传入图片的字节数。精确匹配不计入模型决策次数。 |
| `decisions_ms`、`tokens` | 每次模型往返时间和生成量 |
| `prompt_ms`、`generation_ms` | 运行库报告的提示处理和生成耗时，已包含在决策时间内 |
| `invocations_ms` | 执行、必要间隔及回执核验 |
| `model_loaded`、`model_reused`、`model_pid` | 本任务是否接入模型、是否复用了模型和对应进程号。纯规则任务的 `model_start_ms` 只含工作进程启动与握手。 |
| `pixel_ms`、`reused_regions`、`analyzed_regions` | 判色耗时及每次判色回执里的复用、重算区域数。 |
| `early_ready`、`gap_wait_ms` | RC.1  Lab 的各步提前放行标记和等待耗时。同页操作需复查上一条回执和当前控件，跨页仍保留动作间隔。 |
| `total_ms`、`ready_ms`、`warmup_ms` | 启动和生命周期诊断，不参与热执行排名 |

## 从源码验证

发布前可运行 `.\pack.ps1 -Preview`，将单文件预演包和校验值写入 `target/preview`。预演沿用源码版本号，不覆盖 `dist` 中的正式包。

使用支持 .NET 10 的 SDK 和 PowerShell 7.4 以上版本。`prepare-runtime.ps1` 只获取指定版本的运行库，并核对 SHA-256。源码目录同样需要自行准备配置和权重。

```powershell
.\prepare-runtime.ps1
dotnet build -c Release
dotnet run -c Release --no-build -- test
.\tests\measure-test.ps1
.\tests\frame-bridge.ps1
.\tests\model-idle.ps1
.\tests\model-idle.ps1 -AppHost -WaitExpiry
.\tests\protocol.ps1 -Rounds 5
.\tests\guard-pressure.ps1
.\tests\choice-speed.ps1
.\tests\choice-speed.ps1 -ModelOnly
.\tests\choice-speed.ps1 -Expanded -Cycles 4 -Seed 8431
.\tests\vision.ps1
.\tests\lab-smoke.ps1 -Scene exact
.\tests\lab-smoke.ps1 -Scene named
.\tests\lab-smoke.ps1 -Scene visual-fast
.\tests\lab-smoke.ps1 -Scene visual
.\tests\benchmark.ps1 -Rounds 3
.\measure.ps1 -Batch $batchId
.\pack.ps1
```

协议测试用模拟回执。`guard-pressure.ps1` 检查异常请求拦截与恢复。`vision.ps1` 用合成色块检验直接传图和按需补图，需有可用的视觉投影。`model-idle.ps1` 要求当前入口无已加载的实例，检查跨命令复用、状态查询和手动卸载。`-WaitExpiry` 会真实等待 5 分钟自动卸载。

`lab-smoke.ps1` 和批量测试会打开独立 Edge 访客窗口并操作本地 HTML，需要未锁定的桌面。`exact` 应完成两步且不调用模型做选择，`visual` 要求加载视觉投影并根据截图选择蓝色按钮。默认读取相邻主包目录的 0.5.0 ZIP 和 Lab 源码，可用 `-MainZip` 和 `-LabRoot` 指定。每批会输出批次号，逐次记录在 `target/measurements.jsonl`。统计按场景汇总成功任务，单列未完成记录。P95 采用最近秩法，样本很少时接近最大值。

`pack.ps1` 仅打包程序、运行库、文档、许可说明、示例和接入脚本（含可选 Ollama 注册脚本）。不包含本机配置、主模型、视觉投影或测试日志。推理运行库的许可证见 `licenses/llama.cpp.txt` 和试用包中随附的第三方声明。
