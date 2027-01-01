# Windows 历史验证记录

以下命令适用于 `lab-v0.1.1`。在已解锁的 Windows x64 测试桌面上使用 PowerShell 7。将 `$env:SLIDEHAND_MAIN_ARCHIVE` 设为原版 Windows x64 主包 0.4.3 的 ZIP 绝对路径。先构建扩展，再逐个运行桌面测试。测试会打开真实窗口，持续运行测试还会操作实际按钮。

```powershell
.\build-native.ps1 -MainArchive $env:SLIDEHAND_MAIN_ARCHIVE
.\tests\uia-lab.ps1
.\tests\ocr-report.ps1 -Baseline $env:SLIDEHAND_MAIN_ARCHIVE
.\tests\ocr-report.ps1 -Baseline $env:SLIDEHAND_MAIN_ARCHIVE -Small
.\tests\soak.ps1 -Count 300
.\tests\web.ps1 -Engine Code -ReadOnly
.\tests\web.ps1 -Engine Edge -ReadOnly
.\tests\web.ps1 -Engine Edge
```

## 测量方法

在含 107 个节点的 Windows Forms 窗口上，跳过原生普通按钮的子节点查询后，批量生成报告的中位耗时为 179.41 毫秒。此前批量测试为 230.28 毫秒，最终对照组逐项读取为 272.10 毫秒。10 组配对报告均一致。此项优化仅适用于没有虚拟子节点的普通按钮。复杂控件和非批量动作查找仍遍历控件树。

下表比较 WinRT 在原版 0.4.3 和实验版中同时命中文字和中心坐标的次数。

| 样本 | 0.4.3 | 实验版 |
| --- | ---: | ---: |
| 原始 48 个标签 | 32 | 34 |
| 低对比度小字 | 12/32 | 17/32 |
| 高对比度小字 | 7/16 | 7/16 |

小字测试使用 9、11、12 和 14 像素的字体。这些合成样本参与了调优，不能用于估计独立测试集的准确率。

持续运行测试交替修改按钮名称，逐个核对窗口日志中的序号，每执行 20 次操作获取一份完整快照。专用内存和句柄数只统计 MCP 进程。

Edge 和 VS Code 使用各自的测试配置。控件树节点不超过 4 个时标为 `WEB_SPARSE`，此时必须从实际页面或编辑器中读取文字作为证据。OCR 回退成功单独统计。Edge 操作测试还要求单击原标签后页面发生变化。

## 实测结果

最后一轮 300 次操作用时 301.924 秒，日志从 1 到 300 顺序完整。MCP 专用内存从 12,767,232 字节变为 12,730,368 字节，句柄从 260 个变为 261 个。会话目录已清理。样本约 5 分钟，无法推断数小时运行的稳定性。

遍历深度达到 60 时，Edge 和 VS Code 仍只返回 `Window`、`Pane` 和 `Control`。定向 OCR 在两者中均找到了 `LabOpen`。Edge 首次启动时偶发聚焦失败。使用 `-ReuseFixture` 复用测试配置后可以查到文字，但直接执行和 `-Managed` 托管模式下的实际点击都返回 `input_blocked`。网页原生调用和延迟更新均未通过。未修改浏览器安全设置。
