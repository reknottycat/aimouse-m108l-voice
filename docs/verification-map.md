# aimouse-m108l-voice 验证地图（Verification map）

本文件记录本仓当前可执行的验证入口、固定正例/负例与尚未验证的边界，供改动前后定位回归范围。
它是文档，不改变既有行为、验收合同或授权；如与源码/测试不一致，以仓库当前实现与独立审查为准。

## 1. 版本绑定

| 项 | 值 |
| --- | --- |
| 仓库 | `reknottycat/aimouse-m108l-voice`（github） |
| 默认分支 | `main` |
| 地图绑定 commit | `76c1313947d9cba10041bee8129dcf9b01885d4b` |
| 采集日期（UTC） | 2027-01-01 |

## 2. 核心行为、入口与可观察结果

| 核心行为 / 模块 | 具体入口 | 可观察结果 / 已验证事实 | 错误 / 取消 / 边界 |
| --- | --- | --- | --- |
| HID 音频包解码（合法/静音/非法包） | PYTHONPATH=. python3 -m unittest discover -s tests -p 'test_mouse_audio.py' -v | Ran 2 tests — OK | 非法包必须被拒绝/忽略，静音输出保持正确 |
| 鼠标数据流状态机：reset/reuse、大流量、包边界 | swiftc -warnings-as-errors Sources/MouseStream.swift tests/MouseStreamTest.swift；运行生成的测试二进制 | MouseStream tests passed (8 suites)；2048 reset/reuse 周期、98304 accepted + 98304 invalid packets | 无效包不得污染有效音频；reset 后状态清零 |
| 鼠标报告缓冲/ACK 门控（含连续语音、尾包 ACK、重启） | swiftc Sources/MouseStream.swift Sources/MouseReportBuffer.swift tests/MouseReportBufferTest.swift；运行二进制 | MouseReportBuffer tests passed (14 suites) | 无输入保持空闲；time-zero 待处理工作不得丢；单调 ACK；连续投递后的尾包 ACK 与重启 |
| 焦点/可编辑性读取、按键时序、自动粘贴、应用状态生命周期（未运行） | test.sh 其余 swiftc 目标：FocusSession/FocusReader/FocusEditability/PasteKeySender/AutoPasteController/InputDiagnostics/AppState/AppFocusLifecycle | 仓库称回归测试不打开真实鼠标、不向其他应用输入文字 | 需要 Cocoa/AVFoundation/Carbon/ApplicationServices/IOKit 框架；本批未编译/运行 |
| 真实端到端（用户可感） | README：点好输入框→按住语音键→说话→松开→等待文字出现 | 历史实机验收在 0.3.2 记录（README），本批未重做 | 不自动按回车/不发送消息；不自动改固件；仅匹配型号与已验证环境 |

## 3. 已执行的验证（隔离副本；精确绑定上述 commit）

| 命令（隔离副本） | 退出码 | 结果 | 说明 |
| --- | ---: | --- | --- |
| `PYTHONPATH=. python3 -m unittest discover -s tests -p test_mouse_audio.py -v` | 0 | Ran 2 tests in 0.000s — OK | 正例/常规检查 |
| `swiftc -warnings-as-errors Sources/MouseStream.swift tests/MouseStreamTest.swift -o <path>` | 0 | swiftc exit 0（Swift 6.4.2，-warnings-as-errors） | 正例/常规检查 |
| `<compiled-test-binary>` | 0 | MouseStream tests passed (8 suites)；stress 2048 cycles, 98304 accepted + 98304 invalid packets | 正例/常规检查 |
| `swiftc -warnings-as-errors Sources/MouseStream.swift Sources/MouseReportBuffer.swift tests/MouseReportBufferTest.swift -o <path>` | 0 | swiftc exit 0 | 正例/常规检查 |
| `<compiled-test-binary>` | 0 | MouseReportBuffer tests passed (14 suites)；10000 pending polls；2048 continuous deliveries + final ACKed tail | 正例/常规检查 |

环境：macOS arm64，Python 3.13.17 / Node v26.13.1 / Apple Swift 6.4.2（按各检查需要）；所有命令在隔离副本内运行，不写远端。

## 4. 固定负例与边界预期

- 非法 HID 包 → decode_packet 必须拒绝/忽略（test_invalid_packet 实测通过）
- MouseStream 大流量中混入非法包或 reset/reuse → 不得污染有效流（8 suites 实测通过）
- 缓冲无输入时不应误触发；连续投递边界与 ACK 必须单调（14 suites 实测通过）
- 错误环境（Intel Mac/其他鼠标/Windows）或未授权辅助功能 → 不得宣称可用；不自动发送消息

## 5. 未验证 / 限制（必须保留，不得当作通过）

- 真实 AiMouse M108L 硬件/BLE/麦克风、Qwen3-ASR MLX 模型下载与推理、系统辅助功能权限、自动粘贴到聊天框
- GitHub Actions（仓库无 workflows）
- 非 Fast 档位回执未核
- CI 状态：本文件所在 PR 的 checks 以平台实时读回为准；若仓库没有相应 workflow，则不存在 CI 结果，不能声称满足「必需 CI 绿」。
- 真实外部系统/生产/模型/设备/支付或交易等环境均未因本文件而获得授权或验证。

## 6. 维护

- Sources/MouseStream.swift、MouseReportBuffer.swift、mouse_audio.py、tests/*.swift、test.sh 或模型清单变化时；main head 变化时。
- 维护触发：默认分支 head 变化，或本文件列出的入口/脚本/测试/策略发生变化时，重新运行并更新绑定 commit 与实测记录。
- 维护者：仓库所有者/维护者；请勿把本文件当作生产验收或合并授权。
