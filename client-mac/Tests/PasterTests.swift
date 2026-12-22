// 在 macOS 测试机编译。Sources 下除 main.swift 外一并编译，测试输入为
// Tests/PasteClock.swift、Tests/DeliveryBoardCases.swift、Tests/PasterTests.swift。
// 命名板和独立 NSTextView 核对真实编辑、跨进程复制与恢复，系统前台由隔离夹具注入。
import Cocoa

@main enum PasterTests {
    static var passed = 0
    static var failed = 0

    static func check(_ ok: @autoclosure () -> Bool, _ name: String) {
        if ok() { passed += 1 } else { failed += 1; print("FAIL: \(name)") }
    }

    final class Host {
        let editor = NSTextView(frame: NSRect(x: 0, y: 0, width: 240, height: 60))
        var writes: [String] = []
        var acknowledge = true
        func capture() -> NativeTextDelivery? {
            var attempted = false
            return NativeTextDelivery(read: {
                if attempted && !self.acknowledge { return nil }
                return NativeTextDelivery.State(value: self.editor.string, selection: self.editor.selectedRange())
            }, replaceSelection: { text in
                attempted = true
                self.writes.append(text)
                self.editor.setAccessibilitySelectedText(text)
            })
        }
    }

    static func main() {
        DeliveryBoardCases.runHelperIfNeeded()
        let delivery = PasteDelivery()
        var statuses: [PasteStatus] = []
        delivery.paste("synthetic", destination: nil, validating: { false }, report: { statuses.append($0) })
        check(statuses.count == 1 && statuses[0].needsRecovery, "没有录音目标时只保留原句")
        check(!PasteStatus.posted.needsRecovery, "写入后结果不明，不能走自动补发")
        check(PasteStatus.targetChanged.needsRecovery && PasteStatus.unsupported.needsRecovery, "未发出的两种原因都可恢复")

        _ = NSApplication.shared
        let host = Host()
        func local() -> PasteFocus {
            PasteFocus(target: PasteTarget(pid: 7, bundleID: "fixture.local"),
                       element: nil, remote: nil, native: host.capture())
        }
        // 即便误传入 AX 对象，也不能向远程画布发送本地编辑。
        let remote = PasteFocus(target: PasteTarget(pid: 8, bundleID: "com.carriez.rustdesk"), element: nil, remote: nil, native: host.capture())
        DeliveryBoardCases.run(submit: { isRemote, validate in
            var statuses: [PasteStatus] = []
            Paster.editSelection("synthetic", destination: isRemote ? remote : local(), validating: validate,
                           report: { statuses.append($0) })
            return statuses.last
        }, check: { ok, name in check(ok, name) })
        check(host.writes == Array(repeating: "synthetic", count: 3), "三个本地请求各调用一次，两个远端请求均未触碰本地接口")
        statuses = []
        host.acknowledge = false
        Paster.editSelection("没收到回执", destination: local(), report: { statuses.append($0) })
        RunLoop.current.run(until: Date().addingTimeInterval(0.4))
        check(statuses == [.posted] && host.editor.string == String(repeating: "synthetic", count: 3) + "没收到回执" && host.writes.count == 4,
              "写接口无法确认结果时仅调用一次，系统未重投或假报确认")
        statuses = []
        Paster.editSelection("换焦点", destination: local(), validating: { false }, report: { statuses.append($0) })
        check(statuses == [.targetChanged] && host.writes.count == 4, "发出前换焦点返回明确未发")
        let clock = PasteClock()
        let flow = PasteFlow(now: { clock.now }, later: clock.later)
        let first = UUID(), second = UUID()
        var canSendFirst = false
        var sent: [UUID] = []
        var results: [UUID: [PasteStatus]] = [:]
        @discardableResult func submit(_ id: UUID, valid: @escaping () -> Bool) -> Bool {
            flow.submit(id, wait: 4, valid: valid, send: { report in
                sent.append(id)
                report(.posted)
            }, report: { results[id, default: []].append($0) })
        }
        submit(first) { canSendFirst }
        check(!submit(first) { true }, "等待原焦点时不能重复提交同一句")
        submit(second) { true }
        clock.advance(4.1)
        check(results[first] == [.waitingForFocus, .targetChanged] && results[second] == [.posted], "相同正文的两条请求分别记录未发和已调用")
        canSendFirst = true
        clock.advance(5)
        check(sent == [second], "无回执及焦点回归均不触发自动重发")
        check(submit(first) { true } && sent == [second, first], "明确未发的旧句可显式重新提交")

        for platform in ["Windows", "Linux", "Mac OS"] {
            for swapped in [false, true] {
                let session = RustDeskPaste.parse(peer: "test", config: "allow_swap_key = \(swapped)\n[info]\nplatform = '\(platform)'")
                check(session?.useControl == ((platform != "Mac OS") != swapped), "旧会话解析兼容平台和修饰键设置")
            }
        }
        check(RustDeskPaste.matches(title: "host:123@desktop - Remote Desktop - RustDesk", peer: "host:123"), "准确匹配会话")
        let alias = "[options]\nalias = '工作机'"
        check(RustDeskPaste.matchesAlias(title: "工作机 - Remote Desktop - RustDesk", config: alias), "远程别名")
        check(!RustDeskPaste.matchesAlias(title: "工作机2 - Remote Desktop - RustDesk", config: alias), "不做别名前缀匹配")
        check(!RustDeskPaste.matchesAlias(title: "工作机 - RustDesk", config: alias), "不把非桌面窗口当成同一会话")
        check(!RustDeskPaste.matchesAlias(title: "工作机 - Remote Desktop - RustDesk", config: "[info]\nalias = '工作机'"), "仅配置别名")
        check(!RustDeskPaste.matches(title: "host:1234@desktop - Remote Desktop - RustDesk", peer: "host:123"), "不误匹配另一端口")
        check(RustDeskPaste.parse(peer: "test", config: "[info]\nplatform = 'Windows'") == nil, "缺映射设置不猜测")
        print("Paster: \(passed) passed, \(failed) failed")
        if failed > 0 { exit(1) }
    }
}
