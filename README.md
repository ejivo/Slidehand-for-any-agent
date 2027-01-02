# Slidehand 底层加速计划 · Windows

**Slidehand Lab 让智能体在 Windows 上一次交代多个步骤，由本机连续操作桌面应用和网页，逐步核对结果。**

本分支独立研究 Windows 控件定位和本地执行。**实验功能不合并到主分支，也不随稳定版安装或更新。** 想参与测试的用户需单独下载实验包。

## 下载与使用

[桌面应用执行预览](guides/desktop.md) 支持命令行执行与生成主包 MCP 批次，需具备批次文字核验的 Windows 0.4.5。运行 `.\build-web.ps1 -DesktopPreview` 构建独立预览包。

当前分支版本为 [Lab 0.2.3](docs/releases/0.2.3.md)。使用 Windows 主包 0.4.9 可启用 Lab 优先执行。

[Lab 0.2.3 附属包与校验清单](https://github.com/ejivo/Slidehand-for-any-agent/releases/tag/lab-v0.2.3) · [Windows 主包 0.4.9](https://github.com/ejivo/Slidehand-for-any-agent/releases/tag/v0.4.9)

在已打开的 Edge 页面上读取正文、定位按钮和链接，执行后核验页面变化。后台模式仅支持读取指定窗口，不抢焦点。详见[中文接入指南](guides/package-web.md)和[接口与测试记录](guides/web.md)。

使用 Windows x64、PowerShell 7.4 及以上版本和完整的 Slidehand 0.4.4 或更高兼容主包。核验 ZIP 的 SHA-256 后解压至独立目录，运行 `.\lab.exe doctor`。只注册主包，使用 CLI 会话。当前不支持 MCP 已占用的会话。不要用旧版 install.ps1 覆盖主程序，也不要将新版 ZIP 交给 0.4.4 主包的旧版扩展安装入口。

## 从源码构建

准备 Rust MSVC 工具链、Windows SDK 和 PowerShell 7.4。先在同级主仓库执行 `.\build-native.ps1 -WindowsOnly -Preview`，再在本仓库执行 `.\build-web.ps1 -Preview`。两边的预演产物分别写入各自的 `native/target/preview`。正式构建时去掉两边的 `-Preview`。仓库不在同级目录时，使用 `-MainArchive` 指向可信的配套主包 ZIP。

构建需要主包控制器的 `trustedProviderHashes` 清单包含当前网页脚本。脚本经人工审查后，以去掉 CR 的 UTF-8 内容计算 SHA-256，登记在主仓库的 `lab-host.ps1`，再构建主包。未经登记的脚本无法通过构建和运行时校验。原版 0.4.4 使用随包兼容入口，其他版本请核对控制器与脚本是否配套。

## 历史实验 · 本地连续操作与控件树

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

## 历史实验复现（使用 lab-v0.1.1 标签）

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

感谢 [@chronoglow27](https://github.com/chronoglow27) 对项目的贡献。Slidehand（原名 Agent Computer Use）采用 [MIT 许可证](LICENSE)。
