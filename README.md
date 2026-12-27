<p align="center">
  <img src="assets/agent-computer-use.png" alt="Agent Computer Use" width="88">
</p>

# Agent Computer Use for Windows

**让 AI 智能体看懂 Windows 窗口，动手操作，再检查结果。**

Agent Computer Use 是一款 Windows 桌面插件。接入能执行本地命令的智能体后，你可以用自然语言描述任务，让智能体通过窗口控件、截图和文字识别找到操作位置，再使用鼠标和键盘完成步骤。操作期间，桌面会显示控制提示。按实体键盘上的 **Esc** 即可取消当前会话。

**0.3.5** · Windows 11 x64 · Python 3.10+ · [安装与命令手册](docs/USAGE.md) · [MIT + NO CLAUDE](LICENSE)

## 可以让智能体做什么

| 场景 | 示例任务 |
| --- | --- |
| 桌面应用 | 在当前窗口找到「项目名称」，填入「测试项目」并保存。看到「保存成功」后再告诉我。 |
| 界面检查 | 打开设置页，读取当前选中的选项，遇到同名按钮先停下来让我确认。 |
| 重复操作 | 按固定顺序填写字段，每一步都检查预期提示，遇到错误就停止并报告进度。 |
| 游戏辅助 | 在允许自动化的游戏里，让智能体读取画面提示、选择菜单、操作角色，或帮你完成一段回合制对局。 |

游戏操作依赖客户端对截图和模拟输入的支持，也受智能体响应速度影响。请遵守相应游戏的使用规则。

## 工作方式

1. **读取界面**。列出窗口，获取 Windows UI Automation 控件及窗口截图，也可以用本机 OCR 快速识别文字和按钮位置。
2. **执行动作**。按控件编号或坐标定位目标，执行点击、长按、拖动、滚动、文字输入和快捷键操作。
3. **检查结果**。刷新界面或等待指定文字出现。命令以 JSON 返回结果，智能体据此判断是否完成。
4. **批量处理**。目标和步骤确定后，每批可执行最多 24 步。中途失败会停止并报告进度，已经完成的操作不会自动撤销。

## 快速开始

下载并解压本仓库，或使用 Git 克隆。打开包含 `plugin.json` 和 `cu.ps1` 的项目根目录。

```powershell
git clone https://github.com/ejivo/agent-computer-use-0.3.5-win-x64.git
cd agent-computer-use-0.3.5-win-x64
py -3 -m venv .venv
.\.venv\Scripts\python.exe -m pip install -r .\requirements.txt
.\cu.ps1 doctor
.\cu.ps1 windows
```

在智能体宿主中导入并启用整个插件目录。宿主需要能执行 PowerShell 命令并访问当前交互桌面。本机文字识别需要相应的 Windows OCR 语言。

需要跨命令维持后台会话时，请先阅读[会话配置与操作示例](docs/USAGE.md)。其中的 `host provision` 会为当前 Windows 账户注册按需启动的计划任务。

## 使用提示

- 控制会话会读取屏幕并向真实窗口发送输入。请先收起敏感信息，首次试用可从记事本等简单应用开始。
- 运行状态默认保存在 `.acu-state`。会话结束时会清理临时截图，手动导出的图片需要自行管理。
- 如需自行编译桌面提示条，参见[构建说明](docs/USAGE.md#构建提示条)。

## 贡献者

[@zxiu210](https://github.com/zxiu210) · [@xj910210](https://github.com/xj910210)

## License

**[MIT + NO CLAUDE License (MITNC-1.0)](LICENSE)**

本项目按上述许可公开源码。具体授权范围与排除条款见 [LICENSE 第 2 节](LICENSE)。第三方组件沿用各自的许可，详见[第三方声明](THIRD_PARTY_NOTICES.md)和[许可文件](licenses/)。
