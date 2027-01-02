# Windows 文字识别

## 启动识别

首次截图时，Windows OCR（WinRT）会在本地运行。常规识别无需配置显卡。可选的 DirectML 引擎与局部识别互相独立。

启动会话后，将 123 替换为实际窗口编号，再用以下参数调用 `acu_snapshot`。

```json
{"window":123,"activate":true,"find":"Save"}
```

命令行使用 `snapshot --window 123 --activate --fast --find "Save"`。需要精简概览时，在 MCP 中省略 `find`，或在命令行使用 `--fast --llm`。查询会在截断前匹配子串。需要无障碍控件时，在 MCP 中设置 `"controls":true`，或在命令行省略 `--fast`。

## 可选的 GPU 交叉核验

安装时运行 `cu.exe gpu-probe`。仅当 `ask_user` 为真时询问用户是否使用显卡附属包，说明显存占用和首次加载耗时，得到明确同意后才启用。

1. 读取 `package-files.json` 的 `gpu_version`。从 `https://github.com/ejivo/Slidehand-for-any-agent/releases/tag/gpu-v<gpu_version>` 获取对应附属包和校验清单。按[安装说明](../../README.md)将 `slidehand-<gpu_version>-win-x64-gpu.zip` 解压到 `cu.exe` 所在目录。已安装文件符合清单的 `gpu` 哈希时直接复用。旧主包无此字段时按原发布说明选择。跳过旧版 `python-gpu` 包。缺少匹配版本时继续使用 WinRT。
2. 确认 `gpu/onnxruntime.dll` 存在，执行 `cu.exe config set --gpu-ocr on` 自检。用户拒绝时设为 `off`，恢复询问时设为 `ask`。
3. 启用后，`--find`、`expect-text`、`click-label` 和 `snapshot --compare` 会请求交叉核验。检查识别来源 `both`、`winrt`、`directml` 或冲突标记 `conflict`。离线诊断用 `cu.exe analyze --file image.png --compare --repeat 5`。

## 局部识别

直接连接 MCP 或使用托管进程时可按需启用局部识别。用 `{"window":123,"delta":true,"local_ocr":true}` 或托管命令 `snapshot --window 123 --fast --delta --local-ocr`。局部报告仅用于观察。点击前请核验实时目标。

`partial:true` 表示仅扫描了部分区域。大范围变化和标签查询使用完整识别。遇到歧义、局部结果或低对比度时，操作前先查看最新完整截图或无障碍控件。

## 精确匹配标签

- `expect-text --window 123 --text "Save" --wait-ms 1500` 等待完整行出现，忽略大小写和多余空白。等待范围为 0 至 5000 毫秒。
- `click-label --window 123 --text "Save" --dry-run` 预览唯一匹配的按钮。只有已获授权且可撤销的操作才能移除 `--dry-run`。执行器间隔至少 60 毫秒核验两次位置。用新快照或 `expect-text` 核实结果。
- 预览仅对当前标签步骤生效。付款、发送或删除时禁止仅凭 OCR 操作。存在歧义、读数冲突或目标移动时停止。
