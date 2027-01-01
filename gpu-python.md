# Windows x64 旧版独显 OCR 离线依赖

适用于 0.3.5 和 0.4.0 的 `win-x64.zip` Python 主包，支持常规 CPython 3.11 至 3.14 x64。Rust 主包请使用主包清单或对应发布说明指定的 `win-x64-gpu.zip`。

先按主包 README 完成硬件预检与基础环境安装。仅在预检通过且用户明确同意后，将此包解压到插件根目录，保留 `gpu-python` 文件夹。在插件根目录运行以下命令。使用 ACU_PYTHON 时替换为对应解释器。

```powershell
.\.venv\Scripts\python.exe -m pip install --no-index --find-links .\gpu-python\wheels -r .\gpu-python\requirements-gpu.txt
.\cu.ps1 config set --gpu-ocr on
```

预期自检返回 `DmlExecutionProvider`。失败时执行 `.\cu.ps1 config set --gpu-ocr off`，继续使用 Windows OCR。依赖和模型的许可证随各自的原始 wheel 文件提供。
