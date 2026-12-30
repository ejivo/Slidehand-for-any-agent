<img src="assets/slidehand.png" alt="Slidehand" width="64">

# Slidehand for macOS

**One hand for any agent.**

**主要开发者** [@zxiu210](https://github.com/zxiu210) · **项目协作** [@ejivo](https://github.com/ejivo)

[核心特性与架构](#核心特性与架构) · [Agent 接入](#agent-接入) · [在 Mac 上编译与授权](#在-mac-上编译) · [MCP 接入](#mcp-接入) · [会话与观察](#会话与观察) · [鼠标、键盘与控件](#鼠标键盘与控件) · [批处理](#批处理) · [常见问题](#常见问题)

从 Agent Computer Use 切换时，先结束旧会话并停用旧插件，再按下文导入 Slidehand。插件、技能和默认 MCP 服务名均为 `slidehand`。手动配置可保留原服务别名，更新程序路径即可。`bin/acu-mac` 和四个 `acu_*` 工具名保持不变。

0.4.2 macOS 原生源码版。通过 AppKit、Core Graphics、Accessibility 和 Vision 实现桌面会话、蓝色覆盖层、截图和本地 OCR、鼠标键盘、辅助功能控件以及批处理。支持 MCP 标准输入输出和 CLI。

![Slidehand macOS 蓝色覆盖层与窗口坐标观察预览](../docs/assets/macos-overlay-preview.jpg)

## 核心特性与架构

- **原生零外部依赖**：使用 Swift 5 与 macOS 系统框架编译为单个可执行文件 `bin/acu-mac`，无需 Python 环境，也无需下载第三方 OCR 模型或 GPU 扩展包。
- **双模式 Apple Vision 本地 OCR**：默认在本机运行快速识别；执行 `--find`、`expect-text` 或稀疏画面仅命中 0–1 行时，自动在同一张截图上以高精度模式复核，支持连续观察的 `--delta` 差量输出与 `--local-ocr` 局部复用。
- **辅助功能控件 + 窗口坐标双路径**：既可通过 `Accessibility` 直接读写控件值（`set-value`）、触发动作（`perform`）和列表多选（`select`），也可基于窗口左上角逻辑点坐标执行点击、长按、拖拽、滚动和键入。
- **可见且可中断的控制边界**：会话激活期间由当前用户的 GUI `launchd` 独立维护蓝色屏幕边框与顶部提示条，按实体键盘 **Esc** 即可随时中止控制并自动释放仍按住的修饰键；空闲 10 分钟自动退出。

![Slidehand macOS 原生架构示意图](../docs/assets/macos-architecture.jpg)

| 运行条件 | 说明 |
| --- | --- |
| 操作系统 | macOS 13（Ventura）或更新版本 |
| 芯片架构 | Apple Silicon（M 系列统一内存）与受支持的 Intel Mac |
| 构建依赖 | Xcode Command Line Tools（`xcode-select --install`） |
| 隐私权限 | 辅助功能、屏幕与系统音频录制、输入监控（共 3 项） |

## Agent 接入

macOS 版默认使用系统自带的 Vision 在本机识别截图。Apple 芯片 Mac 采用统一内存，由系统调度计算资源。支持的 Intel Mac 也直接使用 Vision。安装时跳过 Windows 独显和显存预检，无需询问是否启用 GPU OCR，也无需安装额外的 OCR 组件。系统隐私权限仍按下文授权。

1. 解压完整 ZIP，在含 `plugin.json` 的目录运行 `sh verify.sh` 编译并自检，然后使用当前宿主的**插件导入或注册接口**，将整个目录作为 `slidehand` 插件导入并启用。若宿主将源码复制到其他目录，确认其最终安装目录中有可执行的 `bin/acu-mac`，必要时在该目录重新运行自检并重载插件。Codex 可通过[本地插件市场](https://developers.openai.com/codex/plugins/build)注册。
2. 在宿主的**插件栏**确认显示 **Slidehand**，再确认宿主已从该插件加载 `skills/slidehand/SKILL.md`。由插件管理内置技能的启用和卸载。跳过单独导入技能的流程。若宿主仅提供技能注册，向用户说明该宿主缺少插件导入能力。

## 在 Mac 上编译

需要 macOS 13 或更新版本和 Xcode Command Line Tools。开发工具安装命令为 `xcode-select --install`。在源码包根目录运行 `sh verify.sh`。脚本在独立临时目录中检查 MCP 握手、版本、工具列表和无会话拦截，随后删除测试数据。只需手动编译时可执行下面的命令。

```sh
mkdir -p bin
xcrun swiftc -swift-version 5 -O -framework AppKit -framework ApplicationServices -framework CoreGraphics \
  -framework ImageIO -framework Vision -framework CryptoKit *.swift -o bin/acu-mac
./bin/acu-mac doctor
```

在「系统设置 → 隐私与安全性」授予负责运行命令的程序「辅助功能」「屏幕与系统音频录制」和「输入监控」权限。优先为编译后的 `acu-mac` 授权，因为会话覆盖层由当前用户的 GUI `launchd` 单独启动。保持可执行文件路径稳定。工具重新编译或移到别处后，可用 `doctor` 检查权限。

![macOS 编译与隐私授权三步流程](../docs/assets/macos-permissions-setup.jpg)

### 隐私权限说明与检查

| 权限项（系统设置 → 隐私与安全性） | 用途 | 建议授权对象 |
| --- | --- | --- |
| **辅助功能（Accessibility）** | 启动会话、提升窗口焦点、读取与操作 AX 控件、发送键鼠事件 | `bin/acu-mac` 与宿主应用 |
| **屏幕与系统音频录制** | 截取目标窗口画面并送入本地 Apple Vision OCR | `bin/acu-mac` 与宿主应用 |
| **输入监控（Input Monitoring）** | 在独立覆盖层进程中监听实体 **Esc** 中止键 | `bin/acu-mac` 与宿主应用 |

- 运行 `./bin/acu-mac doctor` 返回如下 JSON 且三项均为 `true` 即表示就绪：
  ```json
  {"accessibility":true,"input_monitoring":true,"ok":true,"platform":"macOS","screen_recording":true,"version":"0.4.2"}
  ```
- 如果在文件选择器中看不到隐藏目录（如 `~/.gemini`、`~/.codex`），可在弹窗按 `Cmd + Shift + G` 输入 `bin` **文件夹路径**后选中 `acu-mac`，或在访达中直接将 `acu-mac` 拖入系统设置的权限列表。
- 首次勾选「屏幕与系统音频录制」或「输入监控」后，请按 `Cmd + Q` 完全退出并重新打开宿主应用，使 macOS TCC 权限生效。

Agent 使用已安装插件中的绝对路径调用 `bin/acu-mac`。

## MCP 接入

通用插件配置位于 `mcp.json`，兼容配置位于 `.mcp.json`。同一宿主只需加载一次。手动配置 stdio 时，command 填编译后的 `bin/acu-mac` 绝对路径，args 填 `["mcp"]`。工具初始化和列表查询不会开启桌面控制。返回内容是 JSON 文本。

| 工具 | arguments 示例 |
|---|---|
| acu_session | `{"action":"start"}`、`{"action":"status"}`、`{"action":"stop"}` |
| acu_windows | `{}` |
| acu_snapshot | `{"window":123,"activate":true,"delta":true,"local_ocr":true}` |
| acu_batch | `{"steps":[["expect-text","--window","123","--text","详情"],["snapshot","--window","123","--fast","--llm"]]}` |

将 123 换成实际窗口 ID。快照默认启用快速 Vision 识别，传 `controls:true` 同时获取辅助功能控件。每条消息最多 1 MiB。批次参数均为字符串，最多 24 步，时限 60 秒。文件输入、导出、启动程序和配置插件通过 CLI 完成。连接只能接管自己启动的会话，遇到 `session_in_use` 时先检查其他客户端。任务结束显式调用 stop。关闭标准输入时会尝试释放所属会话，异常中断可用 CLI 检查和停止。

## 会话与观察

如需在外部录屏中显示蓝框、提示条和已启用的光标标记，在开始会话前运行 `./bin/acu-mac config set --capture-overlay on`，用 `./bin/acu-mac config show` 查看。默认为关闭，运行 `./bin/acu-mac config set --capture-overlay off` 恢复。设置从下一次会话开始生效。请选择整个显示器采集。部分 macOS 版本和采集工具会忽略窗口共享偏好，请先看预览。录制由外部软件控制，Esc 不会停止外部录制。

```sh
./bin/acu-mac session start --agent-managed --agent-name "Agent"
./bin/acu-mac windows
./bin/acu-mac snapshot --window 123 --activate --fast --compact
./bin/acu-mac session status
./bin/acu-mac session stop
```

把示例的 `123` 换成实际窗口 ID。会话按需在当前登录用户的图形桌面启动。蓝色提示条和边框会持续到会话结束，按实体 Esc 可取消当前控制。空闲十分钟时后台进程退出。状态默认保存在 `~/Library/Application Support/Agent Computer Use`，也可通过 `ACU_HOME` 指定独立目录。用 `--no-overlay` 启动时可以保留会话和 Esc 监听。

`snapshot --fast --compact` 保留本地 OCR，返回精简的文字、按钮和对话框候选。需要完整辅助功能树时使用 `snapshot`。仅本次跳过文字识别可加 `--no-ocr`。界面保持一致时，窗口和同尺寸截图可复用本会话的 OCR 结果。候选不明确时查看返回路径上的 PNG。

`snapshot --save-screenshot ./window.png` 可把截图保存到会话目录外。截图坐标以窗口左上角为原点，单位为 macOS 逻辑点。若从 Retina PNG 手工测量像素，分别乘以窗口逻辑宽高与 PNG 像素宽高的比值。

会话内快照和识别缓存共用 1.2 GB（1,200,000,000 字节）的磁盘额度，超限时优先清理最旧文件。会话结束后清理临时数据。通过 `--save-screenshot` 导出到会话目录外的副本由调用者管理。

### 给模型的精简输出

用 `snapshot --window 123 --fast --llm` 读取画面。已知目标时用 `snapshot --window 123 --fast --find "保存"`，自动启用精简格式，忽略大小写做子串匹配。去掉 `--fast` 可同时查询辅助功能控件。支持在 batch 的最后一步使用。单独执行点击、键入等动作时，可加 `--refresh-llm` 直接取得下一份快速观察。

`--find` 和 `expect-text` 会先搜索全部 OCR 结果，再限制返回条数。快速识别找不到指定文字时，Vision 会在同一张截图上用高精度模式复核。文字等待同时监听辅助功能变化事件，未收到通知时约每 100 毫秒复查一次，另计识别开销。

连续观察可用 `snapshot --window 123 --fast --delta --local-ocr`。首次返回 baseline，后续从上次结果中移除 removed 各行，再加入新增行。传入 `--base-id` 或 MCP 的 `base_id` 校验上一份 observation_id。缺失或不匹配时自动重建。差量、PNG 和 Vision 记录共用 1.2 GB 额度。

局部 OCR 在同一个 MCP 进程或同一个 CLI 批次内复用上一帧，最多 64 MiB。最多连续复用八次，变化超过半幅、裁切穿过文字、查找标签或执行文字操作时使用完整识别。收到 partial、review_image 或 ocr_unconfirmed 时先用完整快照或控件核对目标。

- `buttons`、`text` 每行是 `[文字, 中心X, 中心Y]`，`dialogs` 是 `[标题, 左, 上, 宽, 高]`。坐标原点为窗口截图左上角，单位见 `coordinates`。
- `controls` 每行是 `[原始编号, 类型, 名称, 状态, 值]`，末尾空字段省略。焦点控件优先。把原始编号传给 `--element`。
- `matches` 是在本次可用的按钮、文字和控件中匹配的行数，同一目标可能来自多个来源。先匹配再限制显示数量，最多展示 16 个按钮、8 行文字和 24 个控件。对话框作为上下文保留。
- 精简报告优先读文字。按 `next` 提示选择 `report`（读行）、`find`（缩小查询）、`controls`（核对控件）或 `image`（查看原图）。报告可能省略图片路径，视觉任务可直接传 `include_image: true` 或 `--include-image`。仅使用最新观察，出现歧义或 `review_image` 时先核实目标再操作。

## 鼠标、键盘与控件

先获取快照，再用最新的 `--observation-id` 把操作绑定到当前观察。工具先尝试通过 AppKit 激活应用，必要时通过 AXRaise 提升目标窗口，核对窗口 ID、进程和位置后发送输入。传入 `--foreground-only` 时只允许当前前台窗口。锁屏、失焦或身份变化时停止，重新观察后再决定是否继续。

```sh
./bin/acu-mac click --window 123 --x 140 --y 80 --button right
./bin/acu-mac hold --window 123 --x 140 --y 80 --duration-ms 800
./bin/acu-mac drag --window 123 --from-x 140 --from-y 80 --to-x 250 --to-y 140
./bin/acu-mac scroll --window 123 --x 180 --y 150 --dy 3
./bin/acu-mac type --window 123 --text "你好，macOS" --interval-ms 40
./bin/acu-mac type --window 123 --text-file ./message.txt
./bin/acu-mac key --window 123 --key cmd+a
./bin/acu-mac key-down --window 123 --key shift
./bin/acu-mac key-up --key shift
./bin/acu-mac set-value --window 123 --element 4 --value "测试"
./bin/acu-mac perform --window 123 --element 5 --action invoke
```

`key-down` 返回后，按键跨命令保持。Agent 可继续观察同一窗口，再用 `key-up` 松开。两条命令都支持 batch，一次指定一个键。窗口失去前台焦点、用户按 Esc 或会话结束时会清理仍按住的键。

在 Finder 中逐个多选时，先用 `key-down --window <ID> --key cmd`，依次 `click` 目标文件，再用 `key-up --key cmd`。框选时可从空白处执行 `drag`。

控件索引来自当前 `state.uia.elements`，支持直接设置值，以及由应用提供的按下、聚焦、选择、展开、收起和滚动到可见区域。滚动正值向下或向右。键入文件使用 UTF-8。字母快捷键采用美式键位。单击默认按住 50 毫秒。动作可加 `--refresh-fast`，返回下一份精简观察。

用 `config set --edge-glow off` 隐藏边框。用 `config set --cursor-marker on` 开启跟随指针的蓝色圆点。macOS 版用圆点提示控制状态，系统指针保持原样。

应用支持辅助功能列表选择时，先观察前台窗口，再用 `select --window 123 --names "A.txt" "C.txt" "E.txt"` 替换选区并读回数量。可传 `--observation-id`，支持 batch。名称必须唯一，且属于同一个可见列表。若应用拒绝选择，重新观察选区后再决定是否使用 Command 点击。精简和完整快照共享同一窗口的 OCR 缓存。

## 按文字执行本地操作

已知目标和预期结果时，用一次 `batch --file steps.json` 在本机完成查找、点击和验证。下例假设前台窗口 ID 为 123，点击“展开详情”后出现“收起详情”。

```json
[
  ["click-label", "--window", "123", "--text", "展开详情"],
  ["expect-text", "--window", "123", "--text", "收起详情"]
]
```

`click-label` 在全部识别结果中查找整条文字，忽略大小写和多余空白。仅当唯一匹配项为按钮且间隔至少 60 毫秒的两次观察位置相同时，才单击一次左键。重名、移动、消失或失去前台焦点时停止。默认等待 1500 毫秒，可用 `--wait-ms 0` 至 `5000` 调整查找的重试时间，识别和第二次确认另计。

单独运行 `click-label --window 123 --text "展开详情" --dry-run` 只检查目标并返回位置。预演仅作用于当前一步。OCR 可能漏读同名文字或误判按钮，仅用于已授权、可撤销的低风险操作。付款、发送、删除等操作须另行确认目标。若验证失败，先观察实际界面，避免重复点击。

## 批处理

单个可选步骤支持 `--if-text <完整文字> --if-wait-ms 500`。未出现时只跳过当前步骤，序号记入 skipped。需要阻断后续步骤时使用 expect-text。失败时尽量释放本批次新按下的键，失败键名记录在 release_failed。key-up 不接受条件。CLI 可用 `--steps` 直接传入 JSON 数组。

`batch --file ./steps.json` 执行一组固定步骤，中途遇错即停，返回已完成步数和失败位置。每步使用 JSON 参数数组。命令的输出为 JSON。

```json
[
  ["snapshot", "--window", "123", "--activate", "--fast"],
  ["expect-text", "--window", "123", "--text", "Name"],
  ["click", "--window", "123", "--x", "140", "--y", "80"],
  ["type", "--window", "123", "--text", "测试"],
  ["expect-text", "--window", "123", "--text", "测试"]
]
```

`expect-text` 按 OCR 整条文字匹配，默认等待 1500 毫秒。确定哪些坐标或控件适合连续执行后再加入批次。Agent 在任务结束、出错或用户取消时运行 `session stop` 清理。

## 常见问题

- **`doctor` 显示三项权限仍为 `false`**：检查列表中是否同时添加了宿主应用（例如 Terminal / Codex / Antigravity）与当前实际路径下的 `bin/acu-mac`；若此前在其他目录编译过同名 `acu-mac`，可在系统设置列表右键条目选择「在访达中显示」核对路径，必要时移除旧条目后重新添加并重启宿主。
- **启动会话时返回 `session_in_use`**：说明已有其他客户端持有当前桌面会话。先用 `acu_session({"action":"status"})` 或 `./bin/acu-mac session status` 检查归属，避免强行接管其他正在运行的任务。
- **Retina 屏幕截图与点击坐标偏差**：`acu_snapshot` 返回的 `buttons` / `text` 坐标均已换算为以窗口左上角为原点的 macOS 逻辑点，直接传入 `click` 即可；仅当手工从 2x PNG 图片像素测量坐标时，才需要乘以 `window_size / screenshot_size`。

