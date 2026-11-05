import Cocoa
import AVFoundation
import Carbon
import ApplicationServices
import IOKit.hid

// The installed menu bar app points to the accompanying local model/environment.
private let project = (Bundle.main.object(forInfoDictionaryKey: "VoiceProjectPath") as? String)
    .map { URL(fileURLWithPath: $0, isDirectory: true) }
    ?? URL(fileURLWithPath: Bundle.main.bundlePath).deletingLastPathComponent()
private let python = project.appendingPathComponent(".venv/bin/python").path
private let worker = project.appendingPathComponent("transcribe.py").path

class App: NSObject, NSApplicationDelegate {
    var item: NSStatusItem!
    var status = NSMenuItem(title: "准备就绪", action: nil, keyEquivalent: "")
    var toggleItem = NSMenuItem(title: "开始录音", action: #selector(toggle), keyEquivalent: "")
    var recorder: AVAudioRecorder?
    var file: URL?
    var busy = false
    var hotKey: EventHotKeyRef?
    var hotKeyHandler: EventHandlerRef?
    var mouseInput: MouseHIDInput?
    let focusReader: FocusReading
    let inputDiagnostics = InputDiagnostics(url: project.appendingPathComponent(".build/自动填字诊断.jsonl"))
    let pasteKeySender = PasteKeySender(initialDelay: 0)
    var mouseSession: FocusSession?
    var recordingSession: FocusSession?
    var activeSession: FocusSession?
    var mouseFocusQueryPending = false
    var mouseNextFocusCheck: TimeInterval = 0
    var mouseEndingSegment = false
    var mouseFinishPending: (() -> Void)?
    let mouseStream = MouseStream()
    var foregroundObserver: NSObjectProtocol?
    lazy var autoPaster = AutoPasteController(reader: focusReader,
        frontmostPID: { [weak self] in self?.frontmostPID() },
        clipboardChangeCount: { NSPasteboard.general.changeCount },
        isTrusted: { AXIsProcessTrusted() },
        sendPaste: { [weak self] safe, verify, completion in
            guard let self else { completion(.cancelled); return }
            self.pasteKeySender.paste(while: safe, verifyTarget: verify, completion: completion)
        })
    init(focusReader: FocusReading = FocusReader()) { self.focusReader = focusReader; super.init() }
    func frontmostPID() -> pid_t? { NSWorkspace.shared.frontmostApplication?.processIdentifier }
    func foregroundApplicationDidChange() {
        let current = frontmostPID()
        mouseSession?.observeFrontmost(current)
        recordingSession?.observeFrontmost(current)
        activeSession?.observeFrontmost(current)
    }
    var mouseDropping = false
    var mouseLastSeen: TimeInterval = 0
    var mouseMenu = NSMenuItem(title: "启用鼠标语音输入…", action: #selector(toggleMouseInput), keyEquivalent: "")

    func applicationDidFinishLaunching(_ notification: Notification) {
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        setIcon("🎙")
        let menu = NSMenu()
        menu.addItem(status); menu.addItem(.separator())
        toggleItem.target = self; menu.addItem(toggleItem)
        mouseMenu.target = self; menu.addItem(mouseMenu)
        let help = NSMenuItem(title: "使用说明", action: #selector(openHelp), keyEquivalent: "")
        help.target = self; menu.addItem(help)
        let inputLog = NSMenuItem(title: "查看自动填字诊断", action: #selector(openInputDiagnostics), keyEquivalent: "")
        inputLog.target = self; menu.addItem(inputLog)
        let privacy = NSMenuItem(title: "打开辅助功能设置", action: #selector(openPrivacy), keyEquivalent: "")
        privacy.target = self; menu.addItem(privacy)
        let inputPrivacy = NSMenuItem(title: "打开输入监控设置", action: #selector(openInputPrivacy), keyEquivalent: "")
        inputPrivacy.target = self; menu.addItem(inputPrivacy)
        menu.addItem(.separator())
        let quit = NSMenuItem(title: "退出", action: #selector(quit), keyEquivalent: "q")
        quit.target = self; menu.addItem(quit); item.menu = menu
        var event = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let callback: EventHandlerUPP = { _, _, data in
            guard let data else { return OSStatus(eventNotHandledErr) }
            Unmanaged<App>.fromOpaque(data).takeUnretainedValue().toggle()
            return noErr
        }
        InstallEventHandler(GetApplicationEventTarget(), callback, 1, &event, Unmanaged.passUnretained(self).toOpaque(), &hotKeyHandler)
        let result = RegisterEventHotKey(UInt32(kVK_Space), UInt32(cmdKey | shiftKey), EventHotKeyID(signature: 0x564F4943, id: 1), GetApplicationEventTarget(), 0, &hotKey)
        setStatus(result == noErr ? "快捷键：⌘ ⇧ 空格" : "快捷键注册失败，请从菜单录音")
        foregroundObserver = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] _ in self?.foregroundApplicationDidChange() }
        if CommandLine.arguments.contains("--health-check") { writeHealthCheck() }

    }
    func setStatus(_ text: String) { if status.title != text { status.title = text } }
    func setIcon(_ text: String) { if item?.button?.title != text { item?.button?.title = text } }
    func writeHealthCheck() {
        // Explicit developer check: no HID is opened and no permission is requested.
        let access = IOHIDCheckAccess(kIOHIDRequestTypeListenEvent)
        let report: [String: Any] = [
            "version": Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "",
            "bundlePath": Bundle.main.bundlePath,
            "pid": ProcessInfo.processInfo.processIdentifier,
            "inputMonitoringGranted": access == kIOHIDAccessTypeGranted,
            "accessibilityGranted": AXIsProcessTrusted(),
            "eventPostingGranted": CGPreflightPostEventAccess(),
            "mouseInputEnabled": mouseInput != nil,
            "pythonExists": FileManager.default.isExecutableFile(atPath: python),
            "modelExists": FileManager.default.fileExists(atPath: project.appendingPathComponent("models/Qwen3-ASR-0.6B-8bit/config.json").path)
        ]
        let directory = project.appendingPathComponent(".build")
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        if let data = try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]) {
            let path = directory.appendingPathComponent("app-health.json").path
            _ = FileManager.default.createFile(atPath: path, contents: data, attributes: [.posixPermissions: 0o600])
        }
    }
    @objc func toggle() {
        guard !busy else { setStatus("正在识别，请稍候") ; return }
        if recorder != nil { stopRecording(); return }
        guard FileManager.default.isExecutableFile(atPath: python) else {
            setStatus("尚未安装模型环境，请先运行安装.command")
            show("尚未安装模型环境", "请双击文件夹中的“安装.command”，完成后重新打开本程序。")
            return
        }
        guard AVCaptureDevice.default(for: .audio) != nil else {
            setStatus("没有检测到麦克风")
            show("没有检测到麦克风", "此快捷键使用系统麦克风，请在系统设置 → 声音 → 输入中选择它。要使用 AiMouse 自带麦克风，请从本程序菜单启用“鼠标语音输入”。")
            return
        }
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: startRecording()
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .audio) { allowed in
                DispatchQueue.main.async { if allowed { self.startRecording() } else { self.show("需要麦克风权限", "请在系统设置 → 隐私与安全性 → 麦克风中允许本程序。") } }
            }
        default: show("需要麦克风权限", "请在系统设置 → 隐私与安全性 → 麦克风中允许本程序。")
        }
    }
    func startRecording() {
        do {
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("mouse-voice-\(UUID().uuidString).wav")
            let settings: [String: Any] = [AVFormatIDKey: Int(kAudioFormatLinearPCM), AVSampleRateKey: 16000.0, AVNumberOfChannelsKey: 1, AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false]
            let r = try AVAudioRecorder(url: url, settings: settings)
            guard r.record() else { throw NSError(domain: "Voice", code: 1, userInfo: [NSLocalizedDescriptionKey: "无法开始录音"]) }
            let session = FocusSession(pid: frontmostPID()); recordingSession = session
            focusReader.read(for: session.pid) { [weak self] result in
                guard let self, self.recordingSession === session else { return }
                session.observeFrontmost(self.frontmostPID()); session.observe(result)
                self.logFocus(result, session: session)
            }
            file = url; recorder = r; setIcon("🔴"); toggleItem.title = "结束录音并识别"; setStatus("正在录音，再按一次快捷键结束")
        } catch { show("录音失败", error.localizedDescription) }
    }
    func stopRecording() {
        recorder?.stop(); recorder = nil
        guard let audio = file else { return }
        file = nil
        let session = recordingSession ?? FocusSession(pid: frontmostPID())
        recordingSession = nil; activeSession = session
        busy = true
        focusReader.read(for: session.pid) { [weak self] result in
            guard let self else { return }
            session.observeFrontmost(self.frontmostPID()); session.observe(result)
            self.logFocus(result, session: session)
            self.transcribe(audio: audio, session: session)
        }
    }
    func transcribe(audio: URL, session: FocusSession) {
        activeSession = session
        busy = true; toggleItem.title = "正在识别…"; setIcon("…"); setStatus("本地识别中，请稍候")
        DispatchQueue.global(qos: .utility).async {
            let output = FileManager.default.temporaryDirectory.appendingPathComponent("mouse-voice-\(UUID().uuidString).json")
            let log = project.appendingPathComponent("运行日志.txt")
            FileManager.default.createFile(atPath: log.path, contents: nil, attributes: [.posixPermissions: 0o600])
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: log.path)
            let logHandle = try? FileHandle(forWritingTo: log)
            try? logHandle?.truncate(atOffset: 0)
            let process = Process(); process.qualityOfService = .utility; process.executableURL = URL(fileURLWithPath: python)
            process.arguments = [worker, audio.path, output.path]
            process.standardOutput = logHandle; process.standardError = logHandle
            var errorMessage: String?
            do { try process.run(); process.waitUntilExit(); if process.terminationStatus != 0 { errorMessage = "识别进程退出（\(process.terminationStatus)），详情见运行日志.txt。" } }
            catch { errorMessage = error.localizedDescription }
            try? logHandle?.close()
            let data = try? Data(contentsOf: output)
            let decoded = data.flatMap { try? JSONDecoder().decode(Result.self, from: $0) }
            try? FileManager.default.removeItem(at: audio); try? FileManager.default.removeItem(at: output)
            DispatchQueue.main.async {
                if let text = decoded?.text.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty {
                    self.insertRecognizedText(text, session: session)
                } else if let errorMessage {
                    self.finishTranscriptionUI("识别失败，查看运行日志.txt")
                    self.show("识别失败", errorMessage)
                } else { self.finishTranscriptionUI("没有识别到文字，请重试") }
            }
        }
    }
    func insertRecognizedText(_ text: String, session: FocusSession, completion: ((AutoPasteController.Outcome) -> Void)? = nil) {
        let pb = NSPasteboard.general; pb.clearContents()
        guard pb.setString(text, forType: .string) else {
            inputDiagnostics.record(.pasteResult, session: session, reason: "clipboard_write_failed")
            finishTranscriptionUI("识别完成，但无法写入剪贴板")
            completion?(.clipboardUnavailable)
            return
        }
        autoPaster.paste(session: session, expectedClipboardChangeCount: pb.changeCount) { [weak self] outcome in
            guard let self else { return }
            self.inputDiagnostics.record(.pasteResult, session: session, reason: outcome.rawValue, axError: session.lastReadFailure?.axError)
            self.finishTranscriptionUI(Self.pasteStatus(outcome))
            completion?(outcome)
        }
    }
    static func pasteStatus(_ outcome: AutoPasteController.Outcome) -> String {
        switch outcome {
        case .posted: return "已触发自动填字（不会自动发送）"
        case .applicationChanged: return "已复制：应用已切换，未自动填字"
        case .fieldChanged: return "已复制：输入框已切换，未自动填字"
        case .clipboardChanged: return "剪贴板已变更，已取消自动填字"
        case .permissionMissing: return "已复制：辅助功能权限不可用"
        case .notEditable, .missingTarget, .ownApplication: return "已复制：未找到可输入的位置"
        case .secureField: return "已复制：不会自动填入密码框"
        case .modifiersHeld: return "已复制：请松开修饰键后重试"
        case .focusUnavailable: return "已复制：暂时无法读取输入框，详见诊断"
        case .eventUnavailable: return "已复制：系统未允许模拟粘贴，详见诊断"
        case .clipboardUnavailable: return "识别完成，但无法写入剪贴板"
        case .cancelled: return "已复制：自动填字已取消"
        }
    }
    func logFocus(_ result: FocusReadResult, session: FocusSession) {
        if case .unavailable(let failure) = result {
            inputDiagnostics.record(.focusRead, session: session, reason: failure.code, axError: failure.axError)
        }
    }
    func finishTranscriptionUI(_ message: String) {
        busy = false; activeSession = nil
        // HID idle ticks stop after the quiet tail. Clear an old dropped segment
        // here too, so a long inference cannot cause the next utterance to vanish.
        clearMouseDropIfIdle(at: ProcessInfo.processInfo.systemUptime)
        toggleItem.title = "开始录音"; setIcon("🎙"); setStatus(message)
    }
    @objc func toggleMouseInput() {
        if mouseInput != nil { stopMouseInput(); return }
        let alert = NSAlert()
        alert.messageText = "启用鼠标语音输入"
        alert.informativeText = "启用后，本程序将监听 AiMouse M108L 的语音数据；按鼠标语音键说话后会在本机识别，结果会替换剪贴板内容，符合条件时尝试粘贴。结束可在菜单中关闭。临时数据在处理后删除，异常退出可能留下残留。\n\n如果 MicLink Pro 同时运行，它可能仍会独立联网识别或重复输入。请不要在未确认原软件行为时说隐私内容。"
        alert.addButton(withTitle: "启用")
        alert.addButton(withTitle: "取消")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        guard FileManager.default.isExecutableFile(atPath: python) else { show("未找到模型环境", "请检查项目目录中的 .venv。") ; return }
        guard IOHIDRequestAccess(kIOHIDRequestTypeListenEvent) else {
            show("需要输入监控权限", "请在系统设置 → 隐私与安全性 → 输入监控中允许位于用户应用程序目录的“轻声输入”。更新 App 后可能需要重新添加。")
            return
        }
        let input = MouseHIDInput { [weak self] source, batch, now in
            guard let self, self.mouseInput === source else { return }
            self.acceptMouseBatch(batch, at: now)
        }
        let result = input.start()
        guard result.error == kIOReturnSuccess else {
            show("无法监听鼠标", "系统返回错误码：\(result.error)。请检查输入监控权限。")
            return
        }
        mouseInput = input; mouseMenu.title = "停用鼠标语音输入"
        setStatus(result.deviceCount == 0 ? "鼠标语音已启用，等待 AiMouse 连接" : "鼠标语音已启用，按住鼠标语音键说话")
    }
    func resetMouseFocus() {
        mouseSession = nil; mouseFinishPending = nil
        mouseFocusQueryPending = false; mouseNextFocusCheck = 0
        mouseEndingSegment = false
    }
    func stopMouseInput() {
        mouseInput?.stop(); mouseInput = nil
        mouseSession?.cancel(); activeSession?.cancel()
        if mouseEndingSegment { busy = false; activeSession = nil }
        mouseStream.reset(); resetMouseFocus(); mouseDropping = false
        mouseMenu.title = "启用鼠标语音输入…"
        if !busy && recorder == nil { setIcon("🎙") }
        setStatus("鼠标语音已停用")
    }
    func acceptMouseBatch(_ batch: MouseReportBatch, at now: TimeInterval) {
        if batch.overflowed {
            // An overflow in subsequent audio must not erase the previous
            // segment's final AX callback and leave its busy flag stuck.
            if !mouseEndingSegment { mouseStream.reset(); resetMouseFocus() }
            mouseDropping = true
            mouseLastSeen = batch.lastReportTime
            if !busy && recorder == nil { setIcon("🎙") }
            setStatus("应用繁忙，本段语音已丢弃，请稍候重说")
        }
        for report in batch.reports { acceptMouseReport(report.data, at: report.time) }
        sampleMouseFocus(at: now)
        mouseTick(at: now)
    }
    func acceptMouseReport(_ report: Data, at now: TimeInterval) {
        guard MouseStream.isValid(report) else { return }
        clearMouseDropIfIdle(at: now)
        if mouseStream.shouldFinish(at: now) { finishMouseSegment() }
        if busy || recorder != nil || mouseDropping {
            if !mouseDropping { setStatus("上一段处理中，本次语音未录入，请稍候再说") }
            mouseDropping = true; mouseLastSeen = now
            return
        }
        let starting = mouseStream.packetCount == 0
        if starting {
            resetMouseFocus()
            mouseSession = FocusSession(pid: frontmostPID())
        }
        guard mouseStream.append(report, at: now) else { return }
        if starting { setIcon("🔴"); setStatus("收到鼠标语音，松开后识别") }
    }
    func sampleMouseFocus(at now: TimeInterval) {
        guard mouseStream.packetCount > 0, !mouseEndingSegment, let session = mouseSession else { return }
        session.observeFrontmost(frontmostPID())
        guard session.blockReason == nil, !mouseFocusQueryPending, now >= mouseNextFocusCheck else { return }
        mouseNextFocusCheck = now + 0.25
        requestMouseFocus(session)
    }
    func requestMouseFocus(_ session: FocusSession) {
        mouseFocusQueryPending = true
        focusReader.read(for: session.pid) { [weak self] result in
            guard let self, self.mouseSession === session else { return }
            self.mouseFocusQueryPending = false
            session.observeFrontmost(self.frontmostPID()); session.observe(result)
            self.logFocus(result, session: session)
            if let finish = self.mouseFinishPending {
                self.mouseFinishPending = nil; finish()
            }
        }
    }
    @discardableResult
    func clearMouseDropIfIdle(at now: TimeInterval) -> Bool {
        guard mouseDropping, !busy, recorder == nil, now - mouseLastSeen >= 0.8 else { return false }
        mouseDropping = false
        return true
    }
    func mouseTick(at now: TimeInterval) {
        if clearMouseDropIfIdle(at: now) { setStatus("鼠标语音已启用，按住鼠标语音键说话") }
        if mouseStream.shouldFinish(at: now) { finishMouseSegment() }
    }
    func finishMouseSegment() {
        guard !mouseEndingSegment else { return }
        let count = mouseStream.packetCount
        let packetData = mouseStream.data
        let session = mouseSession ?? FocusSession(pid: nil)
        mouseStream.reset()
        guard count >= 10 else { resetMouseFocus(); setIcon("🎙"); setStatus("录音太短，请重试"); return }
        guard !busy else { resetMouseFocus(); setStatus("上一段尚未处理完成，请重试"); return }
        busy = true; mouseEndingSegment = true; activeSession = session
        setStatus("正在确认输入位置…")
        mouseFinishPending = { [weak self] in
            guard let self, self.mouseSession === session else { return }
            session.observeFrontmost(self.frontmostPID())
            self.inputDiagnostics.record(.captureFinished, session: session,
                reason: session.blockReason?.rawValue ?? (session.element == nil ? (session.lastReadFailure?.code ?? "focus_unavailable") : "target_verified"),
                axError: session.lastReadFailure?.axError)
            self.resetMouseFocus()
            let audio = FileManager.default.temporaryDirectory.appendingPathComponent("mouse-voice-\(UUID().uuidString).hid")
            guard FileManager.default.createFile(atPath: audio.path, contents: packetData, attributes: [.posixPermissions: 0o600]) else {
                self.finishTranscriptionUI("无法保存临时音频"); return
            }
            self.transcribe(audio: audio, session: session)
        }
        session.observeFrontmost(frontmostPID())
        // A read that was already started by the last HID batch is allowed to
        // finish. Pending IPC is not evidence that the user changed fields.
        if session.blockReason != nil || session.pid == nil {
            let finish = mouseFinishPending; mouseFinishPending = nil; finish?()
        } else if !mouseFocusQueryPending { requestMouseFocus(session) }
    }
    struct Result: Decodable { let text: String }
    func show(_ title: String, _ text: String) { let a = NSAlert(); a.messageText = title; a.informativeText = text; a.runModal() }
    @objc func openHelp() { NSWorkspace.shared.open(project.appendingPathComponent("README.md")) }
    @objc func openInputDiagnostics() {
        inputDiagnostics.record(.permissionCheck, reason: AXIsProcessTrusted() ? "granted" : "denied")
        inputDiagnostics.flush(); NSWorkspace.shared.open(inputDiagnostics.url)
    }
    @objc func openPrivacy() { if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") { NSWorkspace.shared.open(url) } }
    @objc func openInputPrivacy() { if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent") { NSWorkspace.shared.open(url) } }
    @objc func quit() {
        if let foregroundObserver { NSWorkspace.shared.notificationCenter.removeObserver(foregroundObserver); self.foregroundObserver = nil }
        stopMouseInput()
        recorder?.stop(); if let file { try? FileManager.default.removeItem(at: file) }
        NSApplication.shared.terminate(nil)
    }
}
