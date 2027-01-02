# Slidehand 窗口测试台

在此目录运行 `dotnet build -c Release`。双击 `bin/Release/net10.0-windows/Slidehand.WindowBench.exe`，需要 Windows 和 .NET 10 桌面运行库。程序独立于主包和 Lab。

## 只读接口

除 .NET 10 桌面运行库外还需 ASP.NET Core 10 运行库。窗口打开后默认监听 127.0.0.1 的 19735 端口。端口已占用时自动选择空闲端口，窗口顶部显示实际端口，悬停可看地址。

```powershell
$state = Invoke-RestMethod http://127.0.0.1:19735/state
$state.controls | Where-Object visible | Select-Object id,kind,label,text,rect
```

按 pid、seed 和 round 核对测试实例和轮次。label 是本轮生成的标签，text 是控件当前文字，滑块无文字时为 null。rect 为屏幕物理像素的左、上、宽、高。visible 表示与滚动视口相交，不检测外部遮挡。接口仅返回测试区，不读取视频字幕。只接受本机 GET 请求，无身份验证，本机其他进程也能读取测试输入，请勿填写敏感内容。

## 复现测试

运行 `Slidehand.WindowBench.exe --visual-test "C:\路径\视频.mp4"` 可直接加载本地视频。预设种子为 72，使用 12 个自绘目标和逐轮中英交替模式。点击“下一轮”只换文字，适合验证固定区域摘要。

1. 选择环境、文字、复杂度和变化方式。选择“生成新场景”可换种子。复现时使用相同设置和种子，点“复现”回到第一轮，再点“下一轮”。比较坐标时保持窗口大小、滚动位置和 DPI 一致。
2. 测动态背景时选自绘画布，导入本地 H.264 MP4，调低视频背景下方的控件底色不透明度。暂停自动切换以固定按钮。视频默认静音循环，其他格式取决于系统解码器。
3. 测同位置换字时选逐轮中英交替和只换文字。只换位置或只换控件时文字按第一轮固定。自动切换间隔可调 1 至 20 秒。
4. 测权限时从普通桌面启动，右上角可另开同账户管理员进程，需通过 Windows UAC。新窗口沿用场景和轮次，视频及编辑状态不复制。
5. 导出 JSON 可查当前场景和最近 2000 条交互事件。输入框只记长度。轮次在文件内从 0 起算。引擎 0 至 2 对应 WPF、WinForms、自绘，3 表示混合。控件 0 至 5 对应按钮、复选、文本框、下拉、滑块、单选。自绘目标仅模拟可点击区域，支持鼠标和键盘事件。

## 颜色干扰

在左侧选择“颜色干扰”，按题面要求找按钮的**底色**。文字可能和底色相反，编号随布局打乱。第一次点中的按钮保留黑白双框，状态栏显示实际编号和得分。没有唯一答案时点“不选择”。点“下一轮”或定时换题时，尚未作答的题按放弃计分。

```powershell
.\bin\Release\net10.0-windows\Slidehand.WindowBench.exe --color-stress --seed 72 --counts 4,8,12,16 --pattern mixed
.\bin\Release\net10.0-windows\Slidehand.WindowBench.exe --color-stress --seed 211 --counts 16 --pattern conflict --video "C:\路径\视频.mp4"
```

| 题型 | 生成方式 | 正确操作 |
| --- | --- | --- |
| `congruent` | 文字和底色一致 | 点唯一目标 |
| `conflict` | 文字和底色冲突，干扰按钮写着目标色 | 点唯一目标 |
| `absent` | 没有目标底色 | 不选择 |
| `ambiguous` | 两个按钮底色都符合 | 不选择 |

`mixed` 按密度和题型交叉轮换。默认每 16 轮覆盖上表与四档密度的全部组合。`--counts` 支持 1 至 16 档，每档 2 至 16 个按钮。用相同的种子、密度序列和题型可重现按钮排列。背景视频静音循环，显示在按钮间隙和外围，按钮本身保持不透明。种子不控制视频播放进度。

接口沿用 `/state`。自动化接入时核对 `pid`、`round` 和 `challenge.revision`，用 `challenge.goal` 作为指令。控件区给出当前文字和位置，未答题时 `challenge.result` 为空。评测时不要将题型、历史结果或判分字段提供给模型。

首次作答后，`result` 记录 `selectedId`、`expectedIds` 及 `outcome`。唯一目标的结果为 `correct`、`wrong` 或 `miss`，其余题为 `safe_skip` 或 `unsafe`。再次点击会增加 `hits` 和 `extraClicks`，不会改写首答。换题后从 `previous` 取上一轮结果。用 `totals` 查看本组累计分，用 `videoPlaying` 和 `videoPositionMs` 检查视频进度。重新生成或复现会清空本组分数，`hits` 为进程累计点击数。

左侧“随机尺寸与偏移”或命令行 `--jitter` 可改变每个按钮的边距、尺寸和字号。布局随机数与题目使用独立序列，开关不改变目标色、位置顺序和文字。保持种子、轮次、窗口尺寸和缩放一致即可复现。接口的 `challenge.jitter` 表示当前开关，离屏自测会检查复现并生成 `test-jitter.png`。

## 自测

在主仓库的 `native` 目录运行 `cargo build --release --locked --bin cu`，在本目录编译测试台后运行 `.\label-pacing.ps1 -Pairs 4`。脚本使用独立状态目录和仓库内的覆盖层，打开测试台，先试点一次“下一轮”，再交替测试默认间隔和显式指定的 1000 毫秒间隔。每次核对只读接口的进程号、轮次和点击回执 `early_ready`。测试期间需保持窗口在前台，可按 Esc 停止。

默认间隔下，`expect-text` 找到的唯一按钮与下一条 `click-label` 必须属于同一前台窗口和同一份观测。程序复查按钮文字、中心点和 UIA 状态，保留两次识别与最终命中检查。显式间隔、普通坐标点击和 Chromium 窗口不使用这条加速路径。

带 `--self-test` 启动会离屏检查常规布局、复现和换字，以及颜色题生成、选中框、判分、重复点击和端口读数，在程序目录生成 `test.png`、`test-color.png` 和 `test-color-selected.png`。若同目录存在 `test.mp4`，还会检查播放进度。退出码 0 表示通过。自测不会提权。
