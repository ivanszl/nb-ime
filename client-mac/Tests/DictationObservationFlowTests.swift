// 在空白 HOME=CFFIXED_USER_HOME=/tmp/nb-observe.XXXXXXXX 中运行，勿安装。测试副本把本文件追加到 AppController.swift，
// 将 Paster.delivery 的初始值换为 ObservationFixture.delivery，编译全部 Sources（除 main.swift）。
// 同一二进制另装入 org.example.nbime.observation-host 应用包，将其可执行文件路径作为唯一参数。
// 发键只到合成宿主 PID，宿主的文本视图从命名板读取。保留真实 AX 读回、控制器、计时器及本地存储。
import Cocoa

private final class ObservationEditor: NSTextView {
    override func paste(_ sender: Any?) {
        guard let name = ProcessInfo.processInfo.environment["TEST_BOARD"] else { return }
        _ = readSelection(from: NSPasteboard(name: .init(name)))
    }
}

private final class ObservationCanvas: NSView {
    override var acceptsFirstResponder: Bool { true }
    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .group }
    override func isAccessibilityFocused() -> Bool { window?.firstResponder === self }
}

@main enum ObservationFixture {
    static var pid: pid_t = 0
    static var keys = 0
    static let board = NSPasteboard.withUniqueName()
    static let delivery = PasteDelivery(pasteboard: board, post: { event in
        precondition(pid > 0 && NSRunningApplication(processIdentifier: pid)?.bundleIdentifier == "org.example.nbime.observation-host")
        if event.type == .keyDown { keys += 1 }
        event.postToPid(pid)
    })
    static let root = FileManager.default.homeDirectoryForCurrentUser
    static let command = root.appendingPathComponent("command")
    static let ready = root.appendingPathComponent("ready")
    static func main() throws {
        if CommandLine.arguments.contains("--microphone-worker") {
            MicrophoneMessage.read(from: .standardInput) { command in
                if command.kind == .stop {
                    try? MicrophoneMessage(kind: .stopped, round: command.round).write(to: .standardOutput)
                }
            }
            return
        }
        guard root.path.hasPrefix("/tmp/nb-observe"), Settings.dir.path.hasPrefix(root.path + "/"),
              ProcessInfo.processInfo.environment["CFFIXED_USER_HOME"] == root.path else { exit(3) }
        _ = NSApplication.shared
        if Bundle.main.bundleIdentifier == "org.example.nbime.observation-host" {
            runHost()
            return
        }
        guard CommandLine.arguments.count == 2, AXIsProcessTrusted(), CGPreflightPostEventAccess(),
              !FileManager.default.fileExists(atPath: Settings.dir.path) else { print("BLOCKED: 需要 AX 权限及全新隔离目录"); exit(3) }
        NSApp.setActivationPolicy(.accessory)
        NSApp.finishLaunching()
        let host = Process()
        host.executableURL = URL(fileURLWithPath: CommandLine.arguments[1])
        host.environment = ProcessInfo.processInfo.environment.merging(["TEST_BOARD": board.name.rawValue]) { _, new in new }
        try host.run()
        pid = host.processIdentifier
        var failed = false
        do { try AppController().exerciseObservation() }
        catch { failed = true }
        try "quit".write(to: command, atomically: true, encoding: .utf8)
        host.waitUntilExit()
        board.releaseGlobally()
        if failed { exit(1) }
    }

    private static func runHost() {
        NSApp.setActivationPolicy(.regular)
        let window = NSWindow(contentRect: NSRect(x: 80, y: 110, width: 560, height: 320),
                              styleMask: [.titled], backing: .buffered, defer: false)
        let view = ObservationEditor(frame: NSRect(x: 10, y: 100, width: 520, height: 180))
        view.isRichText = false
        let other = NSTextField(frame: NSRect(x: 10, y: 65, width: 320, height: 25))
        let secure = NSSecureTextField(frame: NSRect(x: 10, y: 30, width: 320, height: 25))
        let canvas = ObservationCanvas(frame: NSRect(x: 350, y: 30, width: 130, height: 60))
        for field: NSView in [view, other, secure, canvas] { window.contentView?.addSubview(field) }
        // AppKit 自动启用的菜单会询问通用板，改为只响应测试进程收到的 Cmd+V。
        let monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard event.keyCode == 9, event.modifierFlags.contains(.command) else { return event }
            if window.firstResponder === canvas {
                try! "received".write(to: root.appendingPathComponent("canvas"), atomically: true, encoding: .utf8)
                return nil
            }
            guard window.firstResponder === view else { return event }
            view.paste(nil)
            return nil
        }
        defer { if let monitor { NSEvent.removeMonitor(monitor) } }
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(view)
        NSApp.activate(ignoringOtherApps: true)
        let popup = NSWindow(contentRect: NSRect(x: 230, y: 260, width: 300, height: 180),
                             styleMask: [.titled], backing: .buffered, defer: false)
        popup.title = "Fixture popup"
        window.title = "Fixture original"
        var last = ""
        Timer.scheduledTimer(withTimeInterval: 0.01, repeats: true) { _ in
            guard let op = try? String(contentsOf: command, encoding: .utf8), op != last else { return }
            last = op
            switch op {
            case "quit": NSApp.terminate(nil)
            case "other": window.makeFirstResponder(other)
            case "popup": popup.makeKeyAndOrderFront(nil)
            case "origin":
                popup.orderOut(nil)
                window.makeKeyAndOrderFront(nil)
                NSApp.activate(ignoringOtherApps: true)
                window.title = "Fixture original"
                window.makeFirstResponder(view)
                view.string = "左右"
                view.setSelectedRange(NSRange(location: 1, length: 0))
            case "return": window.makeFirstResponder(view)
            case "changed": view.string = "别的内容"
            case "conversation": window.title = "Fixture another conversation"
            case "moved": view.setSelectedRange(NSRange(location: 0, length: 0))
            case "secure": window.makeFirstResponder(secure)
            case "canvas": window.makeFirstResponder(canvas)
            case "edit":
                view.insertText("修正", replacementRange: (view.string as NSString).range(of: "原文", options: .backwards))
            case "same":
                view.string = "同文"
                view.setSelectedRange(NSRange(location: 0, length: 2))
            default:
                if op == "repeat" {
                    window.makeKeyAndOrderFront(nil)
                    NSApp.activate(ignoringOtherApps: true)
                }
                window.makeFirstResponder(view)
                view.string = op == "repeat" ? String(repeating: "原文", count: 21) : ""
                view.setSelectedRange(NSRange(location: view.string.utf16.count, length: 0))
            }
            try! op.write(to: ready, atomically: true, encoding: .utf8)
        }
        NSApp.run()
    }
}

private extension AppController {
    func exerciseObservation() throws {
        typealias F = ObservationFixture
        var passed = 0
        func check(_ ok: Bool, _ label: String) throws {
            guard ok else {
                print("FAIL", label, "passed", passed, "front", NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "nil",
                      "host", NSRunningApplication(processIdentifier: F.pid)?.isActive == true,
                      "role", EditWatcher.focused().map(EditWatcher.role) ?? "nil",
                      "locked", (CGSessionCopyCurrentDictionary() as? [String:Any])?["CGSSessionScreenIsLocked"] as? Bool == true)
                throw CocoaError(.fileReadUnknown)
            }
            passed += 1
        }
        func wait(_ seconds: Double) { RunLoop.current.run(until: Date().addingTimeInterval(seconds)) }
        func until(_ block: () -> Bool) -> Bool {
            let deadline = Date().addingTimeInterval(4)
            while !block(), Date() < deadline { wait(0.01) }
            return block()
        }
        func command(_ op: String) throws {
            try op.write(to: F.command, atomically: true, encoding: .utf8)
            try check(until { (try? String(contentsOf: F.ready, encoding: .utf8)) == op }, "宿主响应 " + op)
        }
        var config = Settings()
        config.trackEdits = true
        config.restoreClipboard = true
        Settings.current = config
        hotkey = Hotkey(codes: config.hotkeyCodes)
        F.board.clearContents()
        F.board.setString("原板", forType: .string)
        try command("repeat")
        try check(until { NSWorkspace.shared.frontmostApplication?.processIdentifier == F.pid }, "宿主在前台")
        let app = NSRunningApplication(processIdentifier: F.pid)!
        func capture() throws -> PasteFocus {
            let focus = PasteFocus.capture(app: app)
            try check(focus?.element != nil && focus?.matchesCurrent() == true, "原焦点可核对")
            return focus!
        }
        func submit(_ text: String, interrupt: ((PasteFocus) throws -> Void)? = nil) throws -> UUID {
            edits.finish()
            let id = beginTiming(pressed: DictationTiming.now)
            feedbackOwner = id
            var destination = try capture()
            destination.stillAtEditor = hotkey.unchangedInput()
            deliveryOrder.begin(id, destination: destination)
            let timing = recordingTiming!
            if let interrupt {
                prepareFocusRecovery(timing, destination)
                try check(until { timing.focusRecovery != nil }, "获取原框快照")
                try interrupt(destination)
            }
            recordingTiming = nil
            timing.release(at: DictationTiming.now)
            deliver(text, recognized: "识别" + text, started: timing,
                    meta: (1.0, "fixture", id.uuidString + ".wav", destination))
            return id
        }
        func item(_ id: UUID) -> HistoryEntry? { History.items.first { $0.id == id } }
        func received(_ id: UUID) throws {
            try check(until { item(id)?.delivery == .confirmed }, "生产控制器回读确认")
            let log = try String(contentsOf: Log.url, encoding: .utf8)
            try check(log.components(separatedBy: "DICTATION_OBSERVED id=" + id.uuidString).count == 2, "落字日志仅一次")
        }
        func rows() -> [[String:Any]] {
            let data = (try? String(contentsOf: EditLog.url, encoding: .utf8)) ?? ""
            return data.split(separator: "\n").compactMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String:Any] }
        }
        let first = try submit("原文")
        try received(first)
        try command("edit")
        wait(1.2)
        try command("other")
        try check(until { rows().count == 1 }, "离焦结束记录")
        let row = rows()[0]
        try check(row["typed"] as? String == "原文" && row["recognized"] as? String == "识别原文" &&
                  row["changed"] as? Bool == true && row["final"] as? String == "修正", "重复锚点只取本次真实手改")
        try check(item(first)?.edited == "修正" && Tuning.status().edited == 1, "历史、统计均读到手改")

        try command("empty")
        Settings.current.trackEdits = false
        try received(submit("原文"))
        try command("edit")
        wait(1.2)
        edits.finish()
        try check(rows().count == 1, "关闭追踪仍确认投递，不保存手改")
        Settings.current.trackEdits = true
        try command("clear")
        let early = try submit("甲")
        try check(until { item(early)?.delivery == .unconfirmed }, "发键在先")
        edits.finish()
        _ = beginTiming(pressed: DictationTiming.now) // 新热键按下，反馈仍归旧轮
        try received(early)
        let later = try submit("甲")
        try received(later)
        wait(1.15)
        edits.finish()
        try check(until { rows().count == 2 }, "过期回调没有重启旧观察")
        try check(rows().last?["audio"] as? String == later.uuidString + ".wav" &&
                  rows().last?["changed"] as? Bool == false, "连续输入不串轮")
        let focus = try capture()
        try check(EditWatcher.value(focus.element!) == "甲甲", "两轮同文各一次")
        try command("same")
        let same = try submit("同文")
        wait(0.7)
        try check(item(same)?.delivery == .unconfirmed && rows().count == 2, "替换同文不算落字")
        try command("reset")
        let moved = try submit("离焦")
        try check(until { item(moved)?.delivery == .unconfirmed }, "离焦前已发键")
        try command("other")
        wait(0.65)
        edits.finish()
        try check(item(moved)?.delivery == .unconfirmed && rows().count == 2, "回读前焦点切换")
        try command("canvas")
        let unreadable = try capture()
        try check(EditWatcher.value(unreadable.element!) == nil, "合成宿主未暴露正文")
        let sent = try submit("不可读")
        wait(0.7)
        edits.finish()
        try check(FileManager.default.fileExists(atPath: F.root.appendingPathComponent("canvas").path) &&
                  item(sent)?.delivery == .unconfirmed && rows().count == 2, "不可读框收到一次发键，不记落字")
        try command("secure")
        let password = try capture()
        try check(EditWatcher.isSecure(password.element!) &&
                  EditWatcher.pasteObservation(for: "密码框", at: password) == nil, "密码框拒绝读取")
        try command("done")
        let target = try capture()
        let missing = PasteFocus(target: target.target, element: nil, remote: nil)
        try check(EditWatcher.pasteObservation(for: "缺少焦点", at: missing) == nil, "不重新选择观察目标")
        try check(F.keys == 7 && F.board.string(forType: .string) == "原板", "发键次数和归还")
        func origin() throws {
            try command("reset")
            try command("origin")
            try check(until { app.isActive && EditWatcher.focused().flatMap(EditWatcher.value) == "左右" }, "还原窗口")
        }
        func input(_ event: CGEvent) {
            _ = hotkey.process(event, remote: { false }, replay: { _ in })
        }
        func click(_ point: CGPoint) {
            for kind in [CGEventType.leftMouseDown, .leftMouseUp] {
                let event = CGEvent(mouseEventSource: nil, mouseType: kind, mouseCursorPosition: point, mouseButton: .left)!
                event.flags = []
                input(event)
            }
        }
        func exact(_ id: UUID, _ text: String) throws {
            try received(id)
            let focus = try capture()
            try check(EditWatcher.value(focus.element!) == "左" + text + "右", "插入原框原光标 " + text)
            wait(0.55)
        }
        try origin()
        try exact(submit("弹窗") { _ in try command("popup") }, "弹窗")
        try origin()
        try exact(submit("字段") { _ in try command("other"); try command("moved") }, "字段")
        try origin()
        try exact(submit("手动") { focus in
            let frame = Caret.axFrame(focus.element!)!
            try command("other")
            click(CGPoint(x: frame.midX, y: frame.midY))
            try command("return")
        }, "手动")
        try origin()
        NSApp.setActivationPolicy(.regular)
        let thief = NSWindow(contentRect: NSRect(x: 190, y: 210, width: 320, height: 220),
                            styleMask: [.titled], backing: .buffered, defer: false)
        thief.title = "Other application"
        func takeFocus() throws {
            thief.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            try check(until { NSRunningApplication.current.isActive && !app.isActive }, "另一应用在前台")
        }
        try exact(submit("跨应用") { _ in try takeFocus() }, "跨应用")
        try origin()
        let cancelled = try submit("不抢回") { _ in
            let tab = CGEvent(keyboardEventSource: nil, virtualKey: 48, keyDown: true)!
            tab.flags = .maskCommand
            input(tab)
            try takeFocus()
        }
        wait(4.25)
        try check(item(cancelled)?.delivery == .notSent && !app.isActive && F.keys == 11, "主动切应用超时后仍未抢回")
        _ = app.activate(options: [])
        try check(until { app.isActive }, "主动切换用例结束后测试进程交还前台")
        thief.orderOut(nil)
        try origin()
        let clicked = try submit("不移动") { _ in try command("other") }
        click(.zero)
        wait(0.4)
        try check(EditWatcher.focused().map(EditWatcher.role) == "AXTextField", "等待中点击别处停止回焦")
        wait(3.9)
        try check(item(clicked)?.delivery == .notSent && F.keys == 11, "点击别处不发键")
        for op in ["conversation", "changed", "moved"] {
            try origin()
            let focus = try capture()
            let intent = hotkey.trackFocus()
            let candidate = FocusRecovery(focus, intent: intent)!
            let frame = Caret.axFrame(focus.element!)!
            click(CGPoint(x: frame.midX, y: frame.midY))
            try command(op)
            try check(!candidate.ready(currentRound: true), "点回时发现变化 " + op)
        }
        try origin()
        let saved = try capture()
        let stale = FocusRecovery(saved, intent: hotkey.trackFocus())!
        try command("other")
        try check(!stale.ready(currentRound: false), "旧轮离焦")
        try command("return")
        try check(!stale.ready(currentRound: false), "新轮开始后旧轮不复活")
        try check(F.keys == 11 && F.board.string(forType: .string) == "原板", "仅成功场景各一次，命名板已归还")
        try origin()
        let failed = item(cancelled)!
        let menu = MenuBar(recentEntries: { [failed] }, hotkeys: { [] }, editedCount: { 0 })
        var requested = false
        menu.onRetype = { entry, valid, destination in
            guard valid?() == true, destination?.matchesCurrent() == true else { return }
            requested = true
            self.type(entry, from: destination, owner: UUID(), source: .menu, validating: valid)
        }
        let popup = menu.contextMenu()
        let recoveryRow = popup.items.firstIndex { $0.accessibilityLabel()?.contains("重新输入未发送结果") == true }
        try check(recoveryRow != nil, "菜单提供未发送原句的一键补输入")
        popup.performActionForItem(at: recoveryRow!)
        try check(until { requested && EditWatcher.focused().flatMap(EditWatcher.value) == "左不抢回右" },
                  "明确选择后补到当前输入框")
        wait(0.65)
        try check(F.keys == 12 && F.board.string(forType: .string) == "原板", "显式补输入只发一次")
        // 独立宿主里实际捕获选区，按键事件只喂给控制器，不向桌面发送。
        Settings.current.sounds = false
        Settings.current.polishClean = .off
        Settings.current.polishFormat = .off
        Settings.current.trackEdits = false
        client = ASRClient(url: config.url, name: "测试")
        client.connected = true
        defer { recorder.shutdown(); client.stop() }
        hotkey = Hotkey(codes: [1004, 63])
        hotkey.onDown = { [weak self] in self?.hotkeyDown() }
        hotkey.onUp = { [weak self] in self?.hotkeyUp() }
        func side(_ down: Bool) {
            let event = CGEvent(mouseEventSource: nil, mouseType: down ? .otherMouseDown : .otherMouseUp,
                                mouseCursorPosition: .zero, mouseButton: CGMouseButton(rawValue: 4)!)!
            event.flags = []
            input(event)
        }
        func fn(_ down: Bool) {
            let event = CGEvent(keyboardEventSource: nil, virtualKey: 63, keyDown: down)!
            event.type = .flagsChanged
            event.flags = down ? .maskSecondaryFn : []
            input(event)
        }
        func recognize(_ words: String) throws {
            try check(until { self.phase == .recording }, "长按进入录音")
            let timing = recordingTiming!
            recorder.stop()
            mediaDuck.end()
            phase = .idle
            recordingTiming = nil
            timing.release(at: DictationTiming.now)
            releasedAt[taskId] = timing
            taskMeta[taskId] = (1, "fixture", nil, frontDestination)
            side(false)
            handleResult(taskId, true, words)
        }
        try origin()
        try command("same")
        side(true)
        try check(until { self.phase == .recording && self.capsule.hasEditChoices }, "选区显示编辑面板")
        side(false)
        try check(until { self.phase == .idle && !self.capsule.hasEditChoices }, "空录音收起面板")
        for useFn in [true, false] {
            try origin()
            try command("same")
            side(true)
            try recognize("把同文改成同名")
            try check(activeReview()?.voiceEdit?.currentText == "同名" &&
                      EditWatcher.focused().flatMap(EditWatcher.value) == "同文", "预览时原选区未动")
            let tap = useFn ? fn : side
            tap(true)
            tap(false)
            try check(until { EditWatcher.focused().flatMap(EditWatcher.value) == "同名" }, "短按写回")
            wait(0.3)
        }
        try origin()
        side(true)
        try check(recordingTiming?.voiceEdit == nil, "无选区走普通听写")
        try recognize("改成明天开会")
        try check(until { EditWatcher.focused().flatMap(EditWatcher.value) == "左改成明天开会右" },
                  "无选区原样输入修改措辞")
        try check(!capsule.hasEditChoices && reviewRound == nil, "无选区不出现编辑面板")
        print("DictationObservationFlow: \(passed) passed, 0 failed, 0 skipped")
    }
}
