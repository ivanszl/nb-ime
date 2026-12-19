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
        var last = ""
        Timer.scheduledTimer(withTimeInterval: 0.01, repeats: true) { _ in
            guard let op = try? String(contentsOf: command, encoding: .utf8), op != last else { return }
            last = op
            switch op {
            case "quit": NSApp.terminate(nil)
            case "other": window.makeFirstResponder(other)
            case "secure": window.makeFirstResponder(secure)
            case "canvas": window.makeFirstResponder(canvas)
            case "edit":
                view.insertText("修正", replacementRange: (view.string as NSString).range(of: "原文", options: .backwards))
            case "same":
                view.string = "同文"
                view.setSelectedRange(NSRange(location: 0, length: 2))
            default:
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
                print("FAIL", label, "passed", passed)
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
        func submit(_ text: String) throws -> UUID {
            edits.finish()
            let id = beginTiming(pressed: DictationTiming.now)
            feedbackOwner = id
            let destination = try capture()
            deliveryOrder.begin(id, destination: destination)
            let timing = recordingTiming!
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
        print("DictationObservationFlow: \(passed) passed, 0 failed, 0 skipped")
    }
}
