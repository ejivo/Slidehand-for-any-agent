# 界面自动化控件

调用 `acu_snapshot` 时传入 `{"window":123,"activate":true,"controls":true}`，或执行 `snapshot --window 123 --activate --llm`。省略 `--llm` 可在 `state.uia.elements` 中查看完整控件。筛选后仍使用返回的索引。仅执行快速 OCR 的快照不含控件树。

精简行格式为 `[index,role,name,flags?,value?]`。检查标志位以确认焦点和可用性。避开密码框。把下一步操作绑定到最新的 `observation_id`，替换示例中的编号。

- 设置可编辑控件的值用 `set-value --window 123 --element 4 --value "Example" --observation-id ID`。只有命令行支持用 `--value-file PATH` 读取 UTF-8 文件。
- 聚焦控件用 `perform --window 123 --element 4 --action focus --observation-id ID`。按控件支持的操作选择 `invoke`、`toggle`、`select`、`expand`、`collapse` 或 `scroll_into_view`。
- 替换列表选中项用 `select --window 123 --names "A.txt" "C.txt" --observation-id ID`。名称须完整且在同一可见列表内唯一。检查返回的数量。若控件不支持，先重新观察，再考虑按住 Ctrl 单击或拖选。

界面变化后重新观察。若控件树不完整，使用 [OCR](./ocr.skill.md) 并核验可见目标。操作可能已经生效时，不要换一种输入方式重复执行。
