# Agent Computer Use for Windows

这个插件让支持本地命令的 Agent 操作 Windows 桌面。

## Agent 接入

1. 解压完整 ZIP，找到含 `plugin.json` 的目录。Agent 应使用当前宿主的**插件导入或注册接口**，将该目录作为 `agent-computer-use` 插件导入并启用。DSH、Dola Work 等宿主的接口及参数以各自文档为准。Codex 可通过[本地插件市场](https://developers.openai.com/codex/plugins/build)将此目录加入插件栏。
2. 在宿主的**插件栏**确认显示 **Agent Computer Use**，再确认宿主已从该插件加载 `skills/agent-computer-use/SKILL.md`。由插件管理内置技能的启用和卸载。跳过单独导入技能的流程。若宿主仅提供技能注册，向用户说明该宿主缺少插件导入能力。

## 准备运行环境

1. 在可访问用户交互桌面的 Windows 11 x64 本地终端准备 Python 3.10 或更新版本。可复用已有的 Python 环境，设置 `ACU_PYTHON` 为其 `python.exe` 的绝对路径。否则从插件目录运行以下命令。

   ```powershell
   py -3 -m venv .venv
   .\.venv\Scripts\python.exe -m pip install -r .\requirements.txt
   .\cu.ps1 doctor
   ```

2. 如需 Agent 跨命令使用按需后台会话，在用户的本地 PowerShell 中运行一次 `.\cu.ps1 host provision`。这一步为当前 Windows 账户注册按需计划任务，返回的 `host.registered` 应为 `true`。再执行 `.\cu.ps1 doctor` 和 `.\cu.ps1 windows` 验证启动器和窗口枚举。只有需要控制桌面时才启动会话。

宿主需要执行 PowerShell 的能力，且实际运行环境需要访问已安装的插件目录和交互桌面。

默认运行状态保存在插件目录的 `.acu-state\` 下。可用 `ACU_HOME` 指定独立的可写目录。运行注册、检查和后续命令时使用同一个目录。移动插件目录、切换 Python 或变更状态目录后，在新位置重新运行 `host provision`。

## 运行会话

- 用插件目录中 `cu.ps1` 的绝对路径调用命令。Agent 需要操作桌面时运行 `session start --agent-managed`，可附加 `--agent-name`。控制时显示蓝色提示条和边框。
- 用 `windows` 定位目标窗口，用 `launch --path <路径>` 打开应用或文档。向 EXE 传参时，每项用一个 `--arg=<值>`。
- 用 `snapshot` 截取当前前台窗口。用 `snapshot --window <ID> --activate` 显式切换目标。截图坐标从图片左上角开始，控件索引来自本次返回的 `state.uia.elements`。
- 按任务使用 `click`、`hold`、`drag`、`scroll`、`type`、`key`、`set-value` 或 `perform`。传入 `--observation-id` 可以检查观察是否过期。动作成功但刷新失败时，先重新观察，再判断是否需要下一步。
- 同一任务复用当前会话。完成或失败后，在回复前执行 `session stop`。实体 Esc 可取消，收到 `user_cancelled` 时停止操作。若 Agent 中断，后台进程空闲 10 分钟后清理会话。

CLI 返回 UTF-8 JSON。`snapshot --save-screenshot <路径.png>` 可把截图保存到会话目录外。相对路径按调用者的工作目录解析。Chromium 若只暴露部分控件，可用截图定位。

会话内保留的快照最多占用 1 GB。达到上限时按时间先清理最旧的快照，会话结束时清理临时图片。通过 `--save-screenshot` 导出的副本保存在指定路径，由调用者管理。

### 快速截图分析

`snapshot --fast --window <ID>` 用 Windows 本机 OCR 和图像边界分析给出文字、按钮候选及对话框候选，并跳过本次 UI Automation 枚举。对话框底部最多有四个漏读的按钮候选会被单独裁出，合并进行一次补识别。结果放在 `state.vision`，`rect` 为 `[x, y, 宽, 高]`，按钮的 `center` 可作为坐标目标。文字识别依赖已安装的 Windows OCR 语言。

Agent 先判断匹配的按钮标签和上下文能否唯一确定目标。目标缺失、标签重复或返回 `review_image: true` 时，打开 `state.screenshot.path` 的原图。无文字图标、透明控件和复杂自绘界面可能需要看原图。普通 `snapshot` 同时提供 UI Automation 和本地图像分析。用 `--no-vision` 可关闭额外图像分析。

日常操作用 `snapshot --fast --compact` 获取精简的按钮坐标及最多八条文字。动作可加 `--refresh-fast`，一次调用就执行动作并返回精简观察。若结果显示截断，可按需调用完整快照。连续两次快照的 PNG 内容一致且上次无需人工看图时，复用本会话内的识别结果。

### 批量执行固定步骤

`batch --file <路径.json>` 在当前会话里执行一组桌面命令。每步是一个 CLI 参数数组。支持截图、检查文字、鼠标和键盘动作以及 UI Automation 操作。可以先取快照，再把已确定的窗口和坐标写进批次。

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

### 键盘输入

- 用 `type --window <ID> --text "你好"` 键入文本。多行内容可保存为 UTF-8 文件，再用 `type --window <ID> --text-file <路径>` 键入。
- 用 `--interval-ms 40` 设置逐字符间隔，范围 0 到 2000 毫秒。也可用 `--element <索引>` 先聚焦指定控件。
- 单键和快捷键用 `key --window <ID> --key enter` 或 `key --window <ID> --key ctrl+a`。

### 鼠标操作

- 单击用 `click --window <ID> --x <X> --y <Y>`，也可用 `--element <索引>`。每次点击按住 50 毫秒后松开。用 `--button right` 或 `--button middle` 点击右键或中键，用 `--count 2` 双击。
- 长按用 `hold --window <ID> --x <X> --y <Y> --duration-ms 800`。支持控件索引，也可指定鼠标键。默认按住 800 毫秒。
- 拖动用 `drag --window <ID> --from-x <X1> --from-y <Y1> --to-x <X2> --to-y <Y2>`。默认用 350 毫秒移动，可用 `--duration-ms` 调整。
- 滚动用 `scroll --window <ID> --x <X> --y <Y> --dy 3`。竖向 `--dy` 的正值向下，横向 `--dx` 的正值向右。

## 光标与覆盖层

系统光标替换默认关闭。可使用 `config set --replace-system-cursor on` 开启，或用 `config set --edge-glow off` 关闭边框。自定义光标通过 `config set --cursor-icon <PNG 路径>` 指定，图标左上角为点击位置。传入 `default` 可恢复技能内置的图标。

## 构建提示条

`bin/cu-overlay.exe` 随插件目录提供。若需要从源码构建，在 Windows x64 的 MSVC Rust 工具链中运行以下命令。

```powershell
$env:RUSTFLAGS = '-C target-feature=+crt-static'
cargo build --release --locked --manifest-path overlay-src/Cargo.toml
Copy-Item overlay-src/target/release/cu-overlay.exe bin/cu-overlay.exe
```

