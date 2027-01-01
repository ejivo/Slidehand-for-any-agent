# 鼠标操作

先获取新快照。将 123 和示例坐标换成实际窗口编号和截图像素坐标。使用 MCP 时，在 [acu_batch](./batch.skill.md) 中把每条命令写成一个字符串数组。

| 操作 | 命令行步骤 |
|---|---|
| 移动 | `move --window 123 --x 160 --y 90` |
| 单击 | `click --window 123 --x 160 --y 90 --observation-id ID` |
| 双击 | `click --window 123 --x 160 --y 90 --count 2` |
| 右键菜单 | `click --window 123 --x 160 --y 90 --button right` |
| 中键单击 | `click --window 123 --x 160 --y 90 --button middle` |
| 长按 | `hold --window 123 --x 160 --y 90 --duration-ms 800` |
| 拖动 | `drag --window 123 --from-x 160 --from-y 90 --to-x 260 --to-y 180 --duration-ms 350` |
| 向下滚动 | `scroll --window 123 --x 160 --y 90 --dy 3` |
| 向左滚动 | `scroll --window 123 --x 160 --y 90 --dx -2` |

默认单击持续 50 毫秒。`dy` 为正时向下滚动，`dx` 为正时向右滚动。已识别的可见控件可用 `--element INDEX` 代替坐标。拖动范围应在目标窗口内。加 `--foreground-only` 可禁止切换焦点。滚动、打开菜单或改变选择后重新观察。

操作 Windows 设置时，通过交互式 PowerShell 中的 `cu.ps1` 执行单独的点击和滚动。批次内用 `--input desktop` 选择 C# 兼容输入，每轴最多滚动 24 格。单独调用兼容输入时，使用 `cu.ps1 desktop-input click` 或 `cu.ps1 desktop-input scroll` 加常规参数。结果不确定时先核验再决定是否重试。
