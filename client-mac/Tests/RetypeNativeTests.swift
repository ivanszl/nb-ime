// 原生 AX 与生产菜单集成测试；由 tools/retype_native_test.py 在隔离窗口中运行。
// 只让前台的独立测试宿主接收文本；只按下本进程的测试菜单项。
import Cocoa
@main enum RetypeNativeTests {
    static var passed = 0, failed = 0, serial = 0
    static let root = URL(fileURLWithPath: ProcessInfo.processInfo.environment["FOCUS_TEST_DIR"]!)
    static var pid: pid_t = 0
    static func check(_ ok: Bool, _ name: String) { if ok { passed += 1 } else { failed += 1;print("FAIL: \(name)") } }
    static func wait(_ seconds: Double, _ condition: () -> Bool) -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end { if condition() { return true };RunLoop.current.run(until: Date().addingTimeInterval(0.025)) }
        return condition()
    }
    static func command(_ op: String) {
        serial += 1
        try! JSONSerialization.data(withJSONObject: ["serial": serial,"op": op]).write(to: root.appendingPathComponent("command.json"), options: .atomic)
        check(wait(4) {
            guard let d = try? Data(contentsOf: root.appendingPathComponent("ack.json")),let obj = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return false }
            return obj["serial"] as? Int == serial
        }, "fixture completed \(op)")
    }
    static func observe(beforeMenu: Bool = false) -> RetypeFocus.Observation? {
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { return nil }
        let target = PasteTarget(pid: pid, bundleID: "com.carriez.rustdesk", rustDeskSession: RustDeskPaste.current(pid: pid, directory: root.appendingPathComponent("peers")))
        return RetypeFocus.observe(beforeMenu: beforeMenu, target: target)
    }
    static func run() {
        guard AXIsProcessTrusted() else { print("BLOCKED: 原生测试需要辅助功能权限及已解锁的桌面");exit(3) }
        pid = pid_t(try! String(contentsOf: root.appendingPathComponent("host.pid"), encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines))!
        command("canvas")
        let ready = wait(4) { RetypeFocus.capture(observe()) != nil }
        check(ready, "real AX group in confirmed fixture session captured")
        if !ready {
            print("NativeFocus: \(passed) passed, \(failed) failed");exit(1)
        }
        guard let fixtureApp = NSRunningApplication(processIdentifier: pid) else { exit(3) }
        check(RecentRepeat.Context.current()?.eligible == false,"普通应用的 AXGroup 不作快捷重贴输入框")
        let captured = RetypeFocus.capture(observe())!
        for op in ["field","button","modal","launcher"] {
            command(op)
            check(wait(3) { RetypeFocus.capture(observe()) == nil }, "real \(op) excluded from remote fast path")
            guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else {
                print("BLOCKED: 隔离窗口失去前台"); exit(3)
            }
            if op == "field" {
                check(PasteFocus.capture(app: fixtureApp)?.matchesCurrent() == true,
                      "normal native text field still accepted")
                check(RecentRepeat.Context.current()?.eligible == true,"原生文本框可以快捷重贴")
            }
            if op == "button" {
                check(PasteFocus.capture(app: fixtureApp)?.matchesCurrent() == false,
                      "native button still classified as stray")
                check(RecentRepeat.Context.current()?.eligible == false,"原生按钮不能快捷重贴")
            }
        }
        for op in ["session","window"] {
            command(op);check(wait(3) { !captured.matches(observe()) }, "real \(op) identity change detected")
        }
        command("canvas");check(wait(3) { RetypeFocus.capture(observe()) != nil }, "canvas restored")
        let text = "NBIME_RETYPE_NATIVE_123", pb = NSPasteboard.withUniqueName()
        defer { pb.releaseGlobally() }
        pb.clearContents(); pb.setString("BEFORE", forType: .string)
        var copied: [String] = [], retried = 0
        let entry = HistoryEntry(text: text, date: Date(), seconds: 0, app: "fixture", delivery: .notSent)
        let action = RetypeAction(observe: { beforeMenu in observe(beforeMenu: beforeMenu) })
        let bar = MenuBar(recentEntries: { [entry] }, hotkeys: { [] }, editedCount: { 0 }, retypeAction: action,
                          captureDestination: { nil }, copy: { value in
                              copied.append(value); pb.clearContents(); pb.setString(value, forType: .string)
                          })
        bar.onRetype = { _, _, _ in retried += 1 }
        // 定位生产菜单项；只在 AX 命中本进程的测试标题时执行 Press。
        bar.menuNeedsUpdate(bar.menu)
        let item = bar.menu.items.first { $0.title.contains(text) }!
        var point = CGPoint(x: 350, y: NSScreen.screens[0].frame.height - 350)
        let select = Timer(timeInterval: 0.3, repeats: false) { _ in
            var hit: AXUIElement?
            var selected: AXUIElement?
            AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(),Float(point.x),Float(point.y),&hit)
            var owner: pid_t = 0;var title: CFTypeRef?
            if let hit { AXUIElementGetPid(hit,&owner) }
            if owner == getpid(), let hit {
                var parent: CFTypeRef?, children: CFTypeRef?
                AXUIElementCopyAttributeValue(hit,kAXParentAttribute as CFString,&parent)
                if let parent, CFGetTypeID(parent) == AXUIElementGetTypeID() {
                    AXUIElementCopyAttributeValue(parent as! AXUIElement,kAXChildrenAttribute as CFString,&children)
                    for child in (children as? [AXUIElement]) ?? [] {
                        var name: CFTypeRef?,pos: CFTypeRef?,size: CFTypeRef?
                        AXUIElementCopyAttributeValue(child,kAXTitleAttribute as CFString,&name)
                        guard (name as? String)?.contains(text) == true else { continue }
                        AXUIElementCopyAttributeValue(child,kAXPositionAttribute as CFString,&pos)
                        AXUIElementCopyAttributeValue(child,kAXSizeAttribute as CFString,&size)
                        var p=CGPoint.zero,z=CGSize.zero
                        if let pos,let size,CFGetTypeID(pos) == AXValueGetTypeID(),CFGetTypeID(size) == AXValueGetTypeID(),
                           AXValueGetValue(pos as! AXValue,.cgPoint,&p),AXValueGetValue(size as! AXValue,.cgSize,&z) {
                            point = CGPoint(x:p.x+z.width/2,y:p.y+z.height/2)
                        }
                    }
                }
                var final: AXUIElement?
                AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(),Float(point.x),Float(point.y),&final)
                if let final {
                    AXUIElementGetPid(final,&owner)
                    if owner == getpid() {
                        selected = final;AXUIElementCopyAttributeValue(final,kAXTitleAttribute as CFString,&title)
                    }
                }
            }
            guard owner == getpid(), (title as? String)?.contains(text) == true else { print("fixture menu did not receive AX hit");bar.menu.cancelTracking();return }
            if let selected { check(AXUIElementPerformAction(selected,kAXPressAction as CFString) == .success,"native menu AX Press completed") }
        }
        RunLoop.main.add(select, forMode: .common)
        let timeout = Timer(timeInterval: 4,repeats: false) { _ in bar.menu.cancelTracking() }
        RunLoop.main.add(timeout,forMode: .common)
        bar.menu.popUp(positioning: item,at: NSPoint(x:350,y:350),in:nil)
        timeout.invalidate()
        check(wait(2) { !copied.isEmpty } && copied == [text] && retried == 0,
              "远程未发句可经原生菜单点击一次取回")
        check(pb.string(forType: .string) == text, "隔离板收到所选历史原文")

        command("editor")
        let host = NSRunningApplication(processIdentifier: pid)
        guard let host, wait(4, { NSWorkspace.shared.frontmostApplication?.processIdentifier == pid &&
            PasteFocus.capture(app: host)?.native != nil }) else {
            print("BLOCKED: 原生测试宿主无法获得可编辑前台焦点"); exit(3)
        }
        DeliveryBoardCases.run(submit: { remote, validate in
            guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
                  var destination = PasteFocus.capture(app: host) else { return .targetChanged }
            if remote {
                destination = PasteFocus(target: PasteTarget(pid: pid, bundleID: "com.carriez.rustdesk"),
                                         element: destination.element, remote: nil)
            }
            var statuses: [PasteStatus] = []
            PasteDelivery().paste("交付测试🙂", destination: destination, validating: validate,
                                 report: { statuses.append($0) })
            return statuses.last
        }, check: check)
        let result = try? String(contentsOf: root.appendingPathComponent("editor.txt"), encoding: .utf8)
        check(result == String(repeating: "交付测试🙂", count: 3), "合成文本在真实宿主只落下三次")
        print("NativeFocus: \(passed) passed, \(failed) failed")
        exit(failed == 0 ? 0 : 1)
    }
    static func main() { DeliveryBoardCases.runHelperIfNeeded(); let app = NSApplication.shared;app.setActivationPolicy(.accessory);let start = Timer(timeInterval: 0.1,repeats: false) { _ in run() };RunLoop.main.add(start,forMode: .common);app.run() }
}
