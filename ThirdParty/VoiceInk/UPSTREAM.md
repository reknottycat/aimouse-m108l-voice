# VoiceInk 粘贴实现来源

- 上游：Beingpax/VoiceInk
- 固定提交：`5c95ff971687f71655a26b0c531833ac4414011b`
- 原文件：`VoiceInk/Infrastructure/SystemIntegration/Paste/CursorPaster.swift`
- 采用部分：`pasteFromClipboard(sessionID:)` 的 Command-V 事件构造与显式修饰键设置。
- 上游源地址：`https://github.com/Beingpax/VoiceInk/blob/5c95ff971687f71655a26b0c531833ac4414011b/VoiceInk/Infrastructure/SystemIntegration/Paste/CursorPaster.swift`
- 上游许可证原文随附于 `LICENSE`。本项目的派生代码明确保留来源说明，没有把 GPL 代码改标成其他许可证。

适配范围：复用现成 Swift 代码；不引入 VoiceInk 完整应用、识别引擎、界面或自动发送功能。既有轻声输入适配层负责前台应用、剪贴板、权限与按键释放检查。事件投递保留本机实测有效的会话级路径，避免模拟 Command 污染硬件修饰键状态。
