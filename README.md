# Slidehand Lab 0.1.1 · Windows x64

本分支独立研究 Windows 控件定位和本地执行。**实验功能不合并到主分支，也不随稳定版安装或更新。** 想参与测试的用户需单独下载实验包。

## 下载状态

[下载实验源码 ZIP](https://github.com/ejivo/Slidehand-for-any-agent/archive/refs/heads/experiment/windows-acceleration.zip) · [Windows 稳定版](https://github.com/ejivo/Slidehand-for-any-agent/releases/tag/v0.4.3)

**Lab 0.1.1 必须配合 Slidehand 0.4.3 Windows x64 主包使用。** 只注册主包的 slidehand 插件。主包提供覆盖层、托管进程、MCP 清单与 Skill 入口，独显识别沿用主包同版本 GPU 附属包。

## 安装和卸载

先解压主包，再将 `slidehand-lab-0.1.1-win-x64-addon.zip` 解压到另一个目录。关闭主包会话和 MCP 进程。在扩展目录使用 PowerShell 7 执行下列命令，将路径换为主包所在目录。

```powershell
.\install.ps1 -Main C:\Slidehand
C:\Slidehand\cu.exe doctor
```

确认 version 为 0.4.3、lab_version 为 0.1.1 后重新加载主插件。脚本更新 cu.exe、bin/cu-overlay.exe、bin/desktop-input.dll、batch.skill.md 和 keyboard.skill.md，原件保存在主目录的 .slidehand-lab-0.1.1。保留该目录和扩展安装文件。配置、截图和 GPU 文件保持原样。

启用覆盖层时，点击和直接调用按钮等操作会在目标位置显示约半秒的蓝色光圈。它表示已发出操作，页面结果仍需验证。光圈不移动系统光标，沿用覆盖层的录屏设置。已安装旧版 Lab 时，先用原扩展卸载，再安装本包。

升级主包前请关闭会话，用同一份扩展执行 `.\install.ps1 -Main C:\Slidehand -Uninstall`。若哈希不符，脚本会拒绝覆盖，请检查本地修改。

## 从源码构建

使用下文的构建环境，在分支源码根目录运行 `.\build-native.ps1 -MainArchive .\slidehand-0.4.3-win-x64.zip`，生成扩展 ZIP 和 SHA-256 清单。用 `.\tests\addon.ps1 -Archive .\slidehand-0.4.3-win-x64.zip` 检查安装和恢复。

## 最新进展 · 本地连续操作与控件树

批次可按名称定位按钮、等待下一步就绪，并通过 `button-delta` 查询状态变化。简单窗口复用已观察的按钮，复杂布局回退到完整遍历。完整观察批量读取 UIA 属性，执行前仍实时核验目标。

在同一 Windows Forms 测试窗口中，10 组完整报告逐字段一致，中位耗时从 253.57 ms 降到 226.82 ms。热缓存按名定位中位耗时为 7.76 ms。尚未验证 Chromium 和 Electron 能否获得同等收益。

本地 DeepSeek-R1 8B 的 20 组模拟任务中，稳定版成功 19 次，实验版成功 20 次，两者均无误点。实验版模型调用从 40 次减至 20 次，任务中位耗时从 1576.5 ms 降至 1017 ms。详见[实验记录](tests/uia-lookup.md)。

## 历史基准 · 复查已观察的按钮

完整观察后，进程保留最近一次控件树中的至多 400 个按钮对象。批次可用 `expect-button --window ID --observation-id STAMP --text NAME --wait-ms 1500` 复查当时名称唯一的按钮。它校验原控件身份、名称、位置、可见性与启用状态，不发送点击。窗口布局变化后应重新观察。

在独立 Windows Forms 测试窗口中，100 个按钮共返回 107 个节点。首次复查从 143.94 ms 降到 1.14 ms。下表计时不含模型、通信或初始快照。

| 操作 | 中位耗时 | P95 |
| --- | ---: | ---: |
| 重复复查单个按钮，20 次 | 0.80 ms | 1.43 ms |
| 依次复查 100 个不同按钮 | 0.56 ms | 1.04 ms |
| 逐节点读取整棵树，20 次 | 255.18 ms | 259.61 ms |

单控件复查和全树读取的工作量不同。测试覆盖禁用、恢复、改名、移动、删除和后台拦截。首轮使用不同的测试窗体，两轮全树数据不宜直接比较。

## 复现

在已解锁的 Windows x64 桌面使用 PowerShell 7、Rust MSVC 工具链、Visual Studio C++ 构建工具和 .NET Framework 4.x 的 C# 编译器。解压后在仓库根目录执行以下命令。

```powershell
cargo test --release --locked --manifest-path native/Cargo.toml
.\tests\uia-lab.ps1
```

第二条命令会编译覆盖层和测试窗体，在独立状态目录启动测试会话。测试通过 UI Automation 读取窗口，使用测试窗体自己的代码改变按钮状态。结果打印在终端。详见[复查实现](native/src/button.rs)和[基准代码](native/src/uia_lab.rs)。

以下可选测试会在前台操作独立测试窗口，请在隔离桌面逐项运行，期间不要切换窗口。`phase-two.ps1` 测试输入、页面等待和取消，无需模型。`phase-one.ps1` 还需要本机 Ollama 在 11434 端口提供 `deepseek-r1:8b`，并通过 `-Archive` 指定已下载的 Windows 稳定版主包。

```powershell
.\tests\phase-two.ps1
.\tests\phase-one.ps1 -Archive .\slidehand-0.4.3-win-x64.zip
```

## 测试前请读

> [!WARNING]
> 后续实验可能涉及 Windows 底层接口与系统权限。控件识别失误可能把输入发给错误的窗口，控件文本和截图也可能包含敏感信息。Git 分支只隔离代码版本，运行程序时仍能访问当前账户有权限使用的资源。

- 建议在隔离的虚拟机或专用测试账户中运行，使用测试数据，关闭包含敏感信息的窗口。
- 将实验包解压到独立目录，避免覆盖稳定版或共用会话目录。测试前确认 Agent 加载的插件路径。
- 运行前核对该实验包的权限说明和校验值。遇到未说明的提权请求请停止，保留系统安全防护。
- 首轮本地基准仅查询测试窗口中的 UI Automation 控件，没有安装驱动或更改系统安全设置。

## 首轮实验 · UI Automation 批量读取

在同一个 Windows Forms 测试窗口中放置 100 个按钮。预热后交替运行两条读取路径各 20 次，逐轮核对 102 个节点的名称、类型、位置和顺序。

| 读取方式 | 中位耗时 | P95 |
| --- | ---: | ---: |
| 0.4.3 逐节点遍历 | 31.80 ms | 35.53 ms |
| 批量缓存读取并枚举子窗口补全 | 30.39 ms | 40.41 ms |

单用 `FindAllBuildCache` 只返回窗口与标题栏。枚举子窗口并按运行时 ID 去重后，两条路径的结果完全一致。批量方案的中位耗时降低约 4.4%，但 P95 增加了 4.88 ms，因此保留原有遍历路径。

这组数据只反映单个静态窗口的控件读取耗时。模型交互次数、Token 用量和完整任务耗时还需要单独测量。

## 后续实验

1. 扩展前台测试，测量完整批次的耗时。
2. 监听窗口和控件变化，验证局部更新能否及时淘汰失效目标。
3. 在本地完成目标匹配与结果验证。遇到重名、焦点变化或结果不明确时停止操作，交回 Agent 判断。

## 使用范围

> [!WARNING]
> **禁止将 Slidehand 用于游戏自动化。** 本插件用于经用户授权的日常桌面自动化操作。请勿用于自动挂机、代打、刷取资源或其他自动化游戏操作。
>
> 游戏厂商可能将此类行为认定为违规，并限制或永久封禁账号。用户须自行承担由此造成的账号处罚及其他损失。在适用法律允许的范围内，Slidehand 开发者和维护者对此不承担责任。

## 贡献与许可

感谢 [@chronoglow27](https://github.com/chronoglow27) 对项目的贡献。项目采用 [MIT + NO CLAUDE License (MITNC-1.0)](LICENSE)，使用前请阅读第 2 节的排除条款。
