<img src="assets/slidehand.png" alt="Slidehand" width="76">

# Slidehand

**One hand for any agent.**

Slidehand 由 **[@zxiu210](https://github.com/zxiu210)** 主导开发，[@ejivo](https://github.com/ejivo) 参与协作并发布了早期的 Windows 版本。

通过 MCP 或本地命令，Agent 可以在 Windows 和 macOS 上读取窗口内容、操作键鼠，并检查执行结果。

> [!WARNING]
> **禁止将 Slidehand 用于游戏自动化。** 本插件用于经用户授权的日常桌面自动化操作。请勿用于自动挂机、代打、刷取资源或其他自动化游戏操作。
>
> 游戏厂商可能将此类行为认定为违规，并限制或永久封禁账号。用户须自行承担由此造成的账号处罚及其他损失。在适用法律允许的范围内，Slidehand 开发者和维护者对此不承担责任。

[选择发行包](#041-发行包) · [接入 Agent](#接入-agent) · [数据和控制权](#数据和控制权)

## 第一次试用

> 帮我看看 Windows 设置里当前显示的已安装应用。只列出看得见的名称和版本，不滚动，也不要点卸载。读完就退出。

在 Windows 上打开「设置 → 应用 → 已安装的应用」，把上面这句话交给已接入 Slidehand 的 Agent。蓝框亮起时，Agent 正在控制桌面。任务结束后蓝框会消失，你也可以随时按 **Esc** 中止操作。

在 Mac 上，可以打开「系统设置 → 通用 → 关于本机」，让 Agent 只读出 macOS 版本，忽略序列号和其他设备信息。

## 0.4.1 发行包

当前主分支是 0.4.1 源码。请先查看 [Releases](https://github.com/ejivo/Slidehand-for-any-agent/releases) 的版本号。若尚未发布 0.4.1，可按下方开发说明从源码构建。以下是各平台的构建产物。

| 文件 | 适用场景 |
| --- | --- |
| `slidehand-0.4.1-win-x64.zip` | Windows x64 主程序，使用系统 OCR，无需安装 Python |
| `slidehand-0.4.1-win-x64-gpu.zip` | 可选的 DirectML 模型和运行库，供同版 Windows 主程序交叉核对文字 |
| `slidehand-0.4.1-macos-source.zip` | macOS 13 及以上版本，在 Mac 上编译，使用系统 Vision |

[Windows 操作手册](docs/windows.md) · [在 Mac 上编译和授权](macos/README.md) · [升级说明](docs/releases/0.4.1.md)

## 先试一次本地识别

在 Windows 主包解压目录打开 PowerShell，运行以下命令。它只读取随包提供的测试图，不会截取桌面。

```powershell
.\cu.exe analyze --file .\assets\ocr-check.png
```

![随包提供的 OCR 测试图](assets/ocr-check.png)

这张图在开发机上读出了 `TEST 123`，文字中心位于图内 `[195, 75]`。结果里的 `buttons` 为空，`review_image` 为 `true`。这三个信息各有用途。Agent 可以直接回答图上写了什么，但不能据此断定那行字可以点击。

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

感谢 [@chronoglow27](https://github.com/chronoglow27) 对项目的贡献。项目采用 [MIT + NO CLAUDE License (MITNC-1.0)](LICENSE)，使用前请阅读第 2 节的排除条款。
