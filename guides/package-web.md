# Slidehand Lab · Windows 浏览器加速

0.2.1 实验附属包，适用于 Windows x64、PowerShell 7.4 及以上版本和完整的 Slidehand Windows 主包 0.4.4 或更高兼容版本。已测试 Edge。只注册主包。此版通过 CLI 接入，不支持接管 MCP 已占用的会话。

## 部署

按随包校验清单核对 ZIP 的 SHA-256。解压至独立目录，例如 `C:\Slidehand-Lab`。不要覆盖主包，也不要交给主包的旧版 Lab 安装入口。升级时退出旧版并完整替换 Lab 目录。主包配置与页面记忆保留在主包的状态目录中。GPU 识别沿用主包清单指定的独立组件。主包 0.4.5 使用原生 GPU 0.4.0，已安装的 0.4.4 原生 GPU 包可直接复用。

在 Lab 目录运行以下命令，将主包路径替换为实际目录。各进程使用相同的 ACU_HOME，未设置时使用主包默认状态目录。

```powershell
$main = 'C:\Slidehand'
.\lab.exe doctor
& "$main\cu.exe" doctor
& "$main\cu.exe" session start
& "$main\cu.exe" windows
```

## 连续操作

启动主包 CLI 会话后，从 Lab 目录按主包版本选择入口，将 123 替换为浏览器窗口编号。保持标准输入打开，请求示例见 [接口指南](guides/web.md)。

**主包 0.4.4** 使用随包兼容入口。保留主包原文件，不需要升级或覆盖脚本。

```powershell
pwsh -NoProfile -File .\host-0.4.4.ps1 -LegacyMain $main -Window 123
```

**主包 0.4.5** 首次接入时把本包的 `web-live.ps1` 放在主包的 `lab-web\web-live.ps1`，然后使用主包入口。

```powershell
pwsh -NoProfile -File "$main\cu.ps1" lab --window 123
```

后台只读时，兼容入口追加 `-ReadOnlyPid 456`，主包入口追加 `--read-only-pid 456`。将 456 替换为目标进程编号。

## 独立单步入口

将 123 换成目标窗口编号。保持窗口在前台，启动常驻执行器。每行发送一个 JSON 对象，收到结果后再发下一条。

```powershell
pwsh -NoProfile -File .\web-live.ps1 -Main $main -Window 123
```

```json
{"op":"read","pin":true}
{"op":"scan"}
```

读取正文最多返回 12000 个字符，可能包含个人信息。使用 scan 返回的最新编号和标签执行操作。接口和核验规则见项目或解压包根目录下的 `guides/web.md`。结果不明时禁止重放，用户按 Esc 时停止任务。

后台读取时追加 `-ReadOnlyPid 456`，456 替换为该窗口对应的进程号。仅支持未最小化窗口和带 pin 的 read 请求。不会切换焦点。换页后重新核验目标并重新连接。

Rust 备用入口为 `.\lab.exe web scan --main $main --window 123`。OCR 候选只提供文字线索。结束任务时关闭执行器标准输入并运行 `& "$main\cu.exe" session stop`。

## 本地自测

以下测试在临时 Edge 窗口使用本地页面，需要指定未解压的主包 ZIP。请在桌面空闲时运行。

```powershell
$zip = 'C:\Downloads\slidehand-0.4.4-win-x64.zip'
.\tests\web-current.ps1 -MainZip $zip -LocalFlight -Tab -Cover
.\tests\web-current.ps1 -MainZip $zip -Rare -Rounds 2 -Escape
```

仅用于已获授权的桌面自动化，禁止用于游戏自动化。使用者自行承担违规操作导致的账号风险。
