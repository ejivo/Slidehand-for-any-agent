<img src="assets/slidehand.png" alt="Slidehand" width="76">

# Slidehand

**Slidehand 让 AI 智能体在 Windows 和 macOS 上操作桌面应用，帮你查找文件、填写表单并核对结果。**

Slidehand 由 **[@zxiu210](https://github.com/zxiu210)** 主导开发，[@ejivo](https://github.com/ejivo) 参与协作并发布了早期的 Windows 版本。

通过 MCP 或本地命令，Agent 可以在 Windows 和 macOS 上读取窗口内容、操作键鼠，并检查执行结果。

> **已确认执行器极强。**
>
> 在 WindowBench 的两组动态背景压力测试中，Windows 主包 0.4.8 的 `desktop-input` 执行了 152 次真实鼠标点击。测试窗口逐次确认，**152 次都点中了模型指定的按钮，零点偏、零重复**。
>
> 这项成绩只衡量鼠标落点。模型能否选对目标另行计分，本次也未覆盖 Lab 的完整调度流程。

> [!WARNING]
> **禁止将 Slidehand 用于游戏自动化。** 本插件用于经用户授权的日常桌面自动化操作。请勿用于自动挂机、代打、刷取资源或其他自动化游戏操作。
>
> 游戏厂商可能将此类行为认定为违规，并限制或永久封禁账号。用户须自行承担由此造成的账号处罚及其他损失。在适用法律允许的范围内，Slidehand 开发者和维护者对此不承担责任。

[选择发行包](#发行包) · [Slidehand Lab](#slidehand-lab) · [Windows 快速上手](#windows-快速上手) · [macOS 快速上手](#macos-快速上手) · [双端对比](#windows-与-macos-对比) · [接入 Agent](#接入-agent) · [数据和控制权](#数据和控制权)

## 第一次试用

> 帮我看看 Windows 设置里当前显示的已安装应用。只列出看得见的名称和版本，不滚动，也不要点卸载。读完就退出。

在 Windows 上打开「设置 → 应用 → 已安装的应用」，把上面这句话交给已接入 Slidehand 的 Agent。蓝框亮起时，Agent 正在控制桌面。任务结束后蓝框会消失，你也可以随时按 **Esc** 中止操作。

![Slidehand Windows 蓝色覆盖层与窗口坐标观察预览](docs/assets/windows-overlay-preview.jpg)

在 Mac 上，可以打开「系统设置 → 通用 → 关于本机」，把下面这句话交给已接入 Slidehand 的 Agent：

> 帮我看看「关于本机」窗口里显示的 macOS 版本和内存大小，忽略序列号和其他设备信息，读完后结束会话。

会话开启后，屏幕四周会亮起柔和的蓝色边框并在顶部显示控制提示条，任务结束后自动消失，你也可以随时按实体 **Esc** 立即中止。

![Slidehand macOS 蓝色覆盖层与窗口坐标观察预览](docs/assets/macos-overlay-preview.jpg)

## 发行包

当前 Windows 版本为 [0.5.0](docs/releases/0.5.0.md)，默认使用普通权限。可选的 GPU 0.5.0 将字符筛选移入识别模型，适合文字密集的页面。

跨任务复用管理员授权请查看 [Turbo MCP 接入说明](docs/windows.md#Windows-权限档位)。

下载发行包与校验清单：[Windows 0.5.0](https://github.com/ejivo/Slidehand-for-any-agent/releases/tag/v0.5.0) · [macOS 0.4.2](https://github.com/ejivo/Slidehand-for-any-agent/releases/tag/v0.4.2)。

Windows 0.5.0 默认给连续动作留出 1 秒，同一输入框可连续键入。按实体 Esc 会暂停桌面控制并通知 MCP 宿主。重新开始前需要用户明确要求继续。能否同步中断模型推理取决于宿主。

| 文件 | 适用场景 |
| --- | --- |
| `slidehand-0.5.0-win-x64.zip` | Windows x64 主程序，使用系统 OCR，无需安装 Python |
| [`slidehand-0.5.0-win-x64-gpu.zip`](https://github.com/ejivo/Slidehand-for-any-agent/releases/tag/gpu-v0.5.0) | 可选的 DirectML 模型和运行库，请先升级 Windows 主包至 0.5.0 |
| `slidehand-0.4.2-macos-source.zip` | macOS 13 及以上版本，在 Mac 上编译，使用系统 Vision |

[Windows 操作手册](docs/windows.md) · [在 Mac 上编译和授权](macos/README.md) · [0.5.0 更新日志](docs/releases/0.5.0.md) · [0.4.4 升级说明](docs/releases/0.4.4.md)

## Slidehand Lab

Slidehand Lab 是面向各类 Windows 应用窗口的实验性附属包，目标是加快桌面自动化操作。它在本地查找控件、执行连续动作并核验结果，减少智能体反复截图和判断的时间。

以 0.2.3 支持的 Edge 为例，Lab 通过 Windows 无障碍接口操作已打开的网页，**无需安装浏览器扩展**。它可以在前台点击按钮或链接，也可以在后台读取未最小化窗口中的网页内容，不打断你在前台的操作。

Lab 0.2.3 需单独下载，解压到 Windows 主包 0.5.0 的 `lab` 子目录。重启宿主后主包在 CLI 和 MCP 操作中优先调用校验通过的 Lab。

[了解实验分支](https://github.com/ejivo/Slidehand-for-any-agent/tree/experiment/windows-acceleration) · [下载 Lab 0.2.3](https://github.com/ejivo/Slidehand-for-any-agent/releases/tag/lab-v0.2.3) · [中文接入指南](https://github.com/ejivo/Slidehand-for-any-agent/blob/experiment/windows-acceleration/guides/package-web.md)

## 先试一次本地识别

在 Windows 主包解压目录打开 PowerShell，运行以下命令。它只读取随包提供的测试图，不会截取桌面。

```powershell
.\cu.exe analyze --file .\assets\ocr-check.png
```

![随包提供的 OCR 测试图](assets/ocr-check.png)

这张图在开发机上读出了 `TEST 123`，文字中心位于图内 `[195, 75]`。识别到文字不代表该位置可以点击。为命令加上 `--llm` 可直接查看精简报告。

## Windows 快速上手

Windows 版采用 **Rust + C# + PowerShell** 原生实现，**开箱即用、无需安装 Python 或虚拟环境**。主程序 `cu.exe` 默认调用系统内置的 **WinRT OCR** 与 **UI Automation（UIA）**，配合 Win32 / C# 键鼠输入和 Rust 蓝色覆盖层完成安全可控的桌面操作；具备 DirectX 12 独显（≥ 2 GB 显存）时还可按需启用 DirectML 双路复核。

![Slidehand Windows 原生架构示意图](docs/assets/windows-architecture.jpg)

### 三步解压、自检与接入

1. **解压并本地自检**。下载并解压 `slidehand-0.4.4-win-x64.zip`，在插件根目录的 PowerShell 运行 `.\cu.exe doctor` 与 `.\cu.exe analyze --file .\assets\ocr-check.png`，确认版本为 `0.4.4` 且能识别出 `TEST 123`。
2. **按需检查独显加速（可选）**。运行 `.\cu.exe gpu-probe`。仅当需要双路文字复核且硬件支持时，按主包 `package-files.json` 中的 `gpu_version` 选择原生 GPU 包，解压到主程序根目录，并运行 `.\cu.exe config set --gpu-ocr on` 自检。旧版主包没有此字段时按当时的发布说明选包。
3. **导入插件或连接 MCP**：通过宿主插件栏导入含 `plugin.json` 的完整目录，确认显示 **Slidehand**；或手动配置 stdio MCP（`command` 指向 `cu.exe` 绝对路径，`args` 填 `["mcp"]`）。需要跨临时终端保活会话时，可在交互 PowerShell 运行 `.\cu.ps1 host provision`。

![Windows 解压、自检与可选独显配置三步流程](docs/assets/windows-quickstart-setup.jpg)

完整的 CLI 参数、独立宿主保活、自定义光标与外部录屏开关说明，请查看 [Windows 操作手册](docs/windows.md)。

### Windows 执行权限

用户可以直接切换，也可以明确要求 Agent 代改。先结束旧会话，再选择一档。设置保存在当前安装的配置目录。

```powershell
./cu.exe config show
./cu.exe config set --permission standard
```

| 档位 | 行为 |
|---|---|
| low | 普通权限，只观察窗口和截图。使用 snapshot 或 state --no-activate，禁用键鼠、控件操作、启动应用和 Lab。 |
| standard | 默认。普通用户执行控件和键鼠操作。 |
| turbo | 执行控件、键鼠和覆盖层的进程要求 Windows 管理员令牌。Lab 需在相同权限下运行。 |

选择 turbo 后，可在已授权的管理员终端中直接运行 cu.exe 获取完整 JSON。普通终端可通过 PowerShell 7 运行 `./cu.ps1 turbo session start`，由 Windows 为单条命令请求 UAC，返回退出状态。后续操作也需要授权。使用相同 Windows 账户，安装目录和二进制文件须可信。已启动的普通 MCP 不会自动提升。取消授权后停止。切回 standard 后使用普通终端。权限档位属于插件执行策略，不能替代操作系统对其他程序的访问控制。

## macOS 快速上手

macOS 版采用纯 **Swift 5** 原生实现，**无需 Python、无需额外下载 OCR 模型或 GPU 扩展包**。在 Apple Silicon（统一内存）和受支持的 Intel Mac 上，均直接调用系统内置的 **Apple Vision** 在本机完成文字识别，并结合 **Accessibility**、**Core Graphics** 与 **AppKit / `launchd`** 实现控件操作、键鼠输入与安全覆盖层。

![Slidehand macOS 原生架构示意图](docs/assets/macos-architecture.jpg)

### 三步编译、授权与接入

1. **编译并自检**：确保系统为 macOS 13 或更新版本并已安装 Xcode Command Line Tools（`xcode-select --install`）。解压 `slidehand-0.4.2-macos-source.zip`（或进入仓库 `macos/` 目录），执行：

   ```sh
   sh verify.sh
   ```

   脚本会编译生成原生可执行文件 `bin/acu-mac`，并在独立临时目录完成 `doctor`、配置项、MCP 握手、4 个工具清单与无会话拦截自检。

2. **授予三项系统隐私权限**：打开「系统设置 → 隐私与安全性」，依次在**辅助功能**、**屏幕与系统音频录制**、**输入监控**中添加并开启：
   - 编译生成的 `bin/acu-mac`（会话覆盖层和物理 `Esc` 监听由用户 GUI `launchd` 独立拉起）
   - 负责运行命令或托管 MCP 的宿主应用（如终端、Codex、Antigravity 等）

   > [!TIP]
   > 请保持 `bin/acu-mac` 路径稳定（重新编译或移动目录后需复查权限）。如果文件选择器看不到隐藏目录，可按 `Cmd + Shift + G` 输入 `bin` 文件夹路径，或直接从访达把 `acu-mac` 拖入权限列表；开启屏幕录制与输入监控后，请彻底退出并重新打开宿主应用（`Cmd + Q`）使权限生效。

3. **验证权限并接入宿主**：运行 `./bin/acu-mac doctor`，确认 `accessibility`、`screen_recording`、`input_monitoring` 均为 `true` 后，按下方说明将含 `plugin.json` 的整个目录作为 `slidehand` 插件导入宿主，或手动配置 stdio MCP（`command` 指向 `bin/acu-mac` 绝对路径，`args` 为 `["mcp"]`）。

![macOS 编译与隐私授权三步流程](docs/assets/macos-permissions-setup.jpg)

更多 CLI 命令、局部 OCR、Retina 坐标换算、按键保持（`key-down` / `key-up`）与批处理用法，请查看完整的 [macOS 操作手册](macos/README.md)。

## Windows 与 macOS 对比

| 维度 | Windows 版 | macOS 版 |
| --- | --- | --- |
| 运行形态 | 预编译原生程序 `cu.exe`（Rust + C# + PowerShell） | 本地编译单文件二进制 `bin/acu-mac`（纯 Swift 5） |
| 系统要求 | Windows 10/11 x64 | macOS 13 及以上（Apple Silicon / Intel） |
| 本地 OCR 引擎 | 系统 WinRT OCR（可选 DirectML 独显双路复核） | 系统内置 Apple Vision（快速 + 精确自动复核，免装组件） |
| 控件树接口 | UI Automation（UIA） | macOS Accessibility（AX API） |
| 覆盖层与取消 | 蓝色边框 + 顶部提示条 + 可选自定义光标，按 `Esc` 中止 | 蓝色边框 + 顶部提示条 + 可选蓝点标记，按 `Esc` 中止 |
| 快捷键与多选 | `ctrl+...`、`select` / `key-down ctrl` | `cmd+...`、`select` / `key-down cmd` |
| MCP 工具接口 | `acu_session` / `acu_windows` / `acu_snapshot` / `acu_batch` | 完全一致（与 Windows 共享同一套 MCP 协议） |

## 接入 Agent

1. 解压对应平台的完整插件。macOS 先在解压目录运行 `sh verify.sh`。
2. 通过宿主的插件入口导入含 `plugin.json` 的目录，确认插件栏里出现 **Slidehand**。插件会提供配套技能。
3. 如果宿主只支持 MCP，选择标准输入输出模式。程序填 `cu.exe` 或 `bin/acu-mac` 的绝对路径，参数填 `["mcp"]`。同一宿主只需注册一次。

连接成功后，Agent 可以调用四个工具。仅连接或列出工具不会启动桌面控制。

| 工具 | 什么时候用 |
| --- | --- |
| `acu_session` | 开始任务、查看状态，或在任务结束时退出 |
| `acu_windows` | 找到目标应用的窗口 ID，区分同名窗口 |
| `acu_snapshot` | 读窗口里的文字和控件，需要时查看原图 |
| `acu_batch` | 将确定的步骤交给本机执行，例如展开详情后检查是否出现「收起详情」 |

## 数据和控制权

要在 NVIDIA App 或 OBS 的桌面录制中显示蓝框和提示条，请在**开始会话前**运行 Windows 的 `.\cu.exe config set --capture-overlay on` 或 macOS 的 `./bin/acu-mac config set --capture-overlay on`。默认关闭，将 `on` 换为 `off` 可恢复。实际效果取决于系统和采集方式。Slidehand 不会启动录制，Esc 只停止桌面控制。

文字识别在本机完成。宿主可能把窗口标题、识别文本或截图传给模型，具体取决于它的配置。第一次试用建议选择不含敏感信息的窗口。

点击后如果没有看到预期变化，让 Agent 重新查看窗口。尤其是发送、付款或删除操作，先确认上一步是否已经生效，避免重复执行。

## 开发

Windows 使用 Rust、PowerShell 和 C#，macOS 使用 Swift。构建 Windows 发行包前，请按[构建说明](docs/windows.md#构建原生程序)准备覆盖层和独显依赖。第三方组件的授权信息见[许可说明](THIRD_PARTY_NOTICES.md)。

## 贡献与许可

感谢 [@chronoglow27](https://github.com/chronoglow27) 对项目的贡献。Slidehand（原名 Agent Computer Use）采用 [MIT 许可证](LICENSE)。
