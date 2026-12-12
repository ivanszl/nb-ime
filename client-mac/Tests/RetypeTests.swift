// 生产重新输入协调器 + 生产菜单的显式恢复；独立剪贴板、虚拟时钟，不向远端发字。
// swiftc -swift-version 5 $(rg --files Sources -g '*.swift' | rg -v '/main.swift$') Tests/PasteClock.swift Tests/RetypeTests.swift -o /tmp/nbime-retype-tests
import Cocoa

@main enum RetypeTests {
    static var passed = 0, failed = 0
    static func check(_ ok: @autoclosure () -> Bool, _ name: String) {
        if ok() { passed += 1 } else { failed += 1; print("FAIL: \(name)") }
    }
    static func frame(pid: pid_t = 42, bundle: String = "com.carriez.rustdesk", peer: String? = "one", swapped: Bool = false,
                      role: String = "AXGroup", element: pid_t = 100, window: pid_t = 200,
                      inside: Bool = true, blocked: Bool = false) -> RetypeFocus.Observation {
        let session = peer.map { RustDeskPasteSession(peer: $0, platform: "Windows", swapped: swapped) }
        return RetypeFocus.Observation(target: PasteTarget(pid: pid, bundleID: bundle, rustDeskSession: session),
                                      element: AXUIElementCreateApplication(element), window: AXUIElementCreateApplication(window),
                                      role: role, inFocusedWindow: inside, blocked: blocked)
    }
    final class Harness {
        let clock = PasteClock(), pb = NSPasteboard.withUniqueName()
        var current: RetypeFocus.Observation? = RetypeTests.frame()
        var regular: [String] = [], remote: [String] = []
        var cancelled = 0, observations = 0
        lazy var action = RetypeAction(observe: { [unowned self] _ in observations += 1; return current }, later: clock.later)
        func send(_ text: String) {
            action.send(text, regular: { [unowned self] in regular.append($0) }, remote: { [unowned self] text, valid in
                if valid() { remote.append(text) }
            }, cancelled: { [unowned self] in cancelled += 1 })
        }
        func copy(_ text: String) { pb.clearContents(); pb.setString(text, forType: .string) }
        deinit { pb.releaseGlobally() }
    }
    static func main() {
        _ = NSApplication.shared
        do {
            var scans = 0
            let bar = MenuBar(recentEntries: { [] }, hotkeys: { [61] },
                              tuningHint: { scans += 1; return nil }, captureDestination: { nil })
            bar.menuNeedsUpdate(bar.menu)
            bar.menuWillOpen(bar.menu)
            bar.menuDidClose(bar.menu)
            let before = scans
            bar.update(.init(status: .ready, recording: true))
            bar.update(.init(status: .ready, thinking: true))
            bar.update(.init(status: .ready))
            check(before > 0 && scans == before, "菜单关闭后收音、识别和投递不重新扫描改字")
            bar.menuNeedsUpdate(bar.menu)
            check(scans > before, "下次打开菜单刷新改字建议")
        }
        let original = frame(), captured = RetypeFocus.capture(original)!
        check(RetypeFocus.capture(nil) == nil, "读不到上下文不猜")
        check(captured.matches(frame()), "相同应用、会话、窗口、焦点可以恢复")
        let unsuitable = [frame(bundle: "other.com.carriez.rustdesk"), frame(peer: nil), frame(inside: false), frame(blocked: true)]
            + ["AXButton", "AXWindow", "AXTextField", "AXTextArea", "AXComboBox", "AXMenu", "AXUnknown"].map { frame(role: $0) }
        for observation in unsuitable { check(RetypeFocus.capture(observation) == nil, "其他应用、启动页、弹层和非画面角色不走快速路径") }
        let changed = [frame(pid: 43), frame(bundle: "com.apple.TextEdit"), frame(peer: "two"), frame(swapped: true),
                       frame(role: "AXTextField"), frame(element: 101), frame(window: 201), frame(inside: false), frame(blocked: true)]
        for observation in changed { check(!captured.matches(observation), "应用、会话、映射、窗口、焦点任一变化均拒绝复用") }
        do {
            let h = Harness(); h.copy("旧剪贴板"); h.action.prepare(); h.send("重新输入🙂")
            h.clock.advance(0.149); check(h.remote.isEmpty, "菜单关闭等待仍保留")
            h.clock.advance(0.001); check(h.remote == ["重新输入🙂"] && h.regular.isEmpty, "0.15秒后直接进入原粘贴队列，不等四秒")
            h.clock.advance(3)
            check(h.pb.string(forType: .string) == "旧剪贴板", "识别出远程画布不改变剪贴板")
            h.send("不用旧快照"); h.clock.advance(0.15); check(h.regular == ["不用旧快照"], "快照用过即清，不跨菜单复用")
        }
        for next in changed {
            let h = Harness(); h.copy("原文"); h.action.prepare(); h.send("不要误粘"); h.current = next
            h.clock.advance(10)
            check(h.cancelled == 1 && h.remote.isEmpty && h.regular.isEmpty, "菜单关闭期间变更目标直接取消，不回退粘进新应用")
            check(h.pb.string(forType: .string) == "原文", "取消不写剪贴板")
        }
        for observation in unsuitable {
            let h = Harness(); h.current = observation; h.action.prepare(); h.send("原判断")
            h.clock.advance(0.15)
            check(h.regular == ["原判断"] && h.remote.isEmpty && h.cancelled == 0, "不适用场景继续使用原焦点判断")
        }
        do {
            let waiting = HistoryEntry(text: "排队的原句", date: Date(), seconds: 0, app: "fixture", delivery: .waiting)
            let menu = MenuBar(recentEntries: { [waiting] }, hotkeys: { [] }, editedCount: { 0 },
                               retypeAction: RetypeAction(observe: { _ in nil }), captureDestination: { nil })
            menu.menuNeedsUpdate(menu.menu)
            let row = menu.menu.items.first { $0.toolTip == waiting.text }
            let recent = menu.menu.item(withTitle: "最近识别")?.submenu?.items.first
            check(row?.isEnabled == false && recent?.isEnabled == false && row?.accessibilityLabel()?.contains("等待输入") == true,
                  "等待输入时两个菜单入口均禁止提前取回，读屏说明原因")
        }
        for status in [HistoryDelivery.legacy, .notSent, .pending, .unconfirmed, .confirmed] {
            let h = Harness()
            let entry = HistoryEntry(text: "菜单取回 🧪\n尾行", date: Date(), seconds: 0, app: "fixture", delivery: status)
            var copied: [String] = [], retried = 0
            let menu = MenuBar(recentEntries: { [entry] }, hotkeys: { [] }, editedCount: { 0 },
                               retypeAction: h.action, captureDestination: { nil }, copy: { copied.append($0) })
            menu.onRetype = { _, _, _ in retried += 1 }
            menu.menuNeedsUpdate(menu.menu); menu.menuWillOpen(menu.menu)
            menu.menuNeedsUpdate(menu.menu)
            check(h.observations == 1, "跟踪菜单时刷新不覆盖打开前的焦点")
            let rows = menu.menu.items.filter { $0.title.contains("菜单取回") }
            check(rows.count == 1 && (rows[0].accessibilityLabel()?.contains("复制") == true), "无法验证编辑器时首层提供一次显式复制")
            if let row = rows.first { menu.menu.performActionForItem(at: menu.menu.index(of: row)) }
            check(copied == [entry.text] && retried == 0, "复制条目保留换行与 Unicode，不调用重新投递")
            menu.menuDidClose(menu.menu)
        }
        do {
            let h = Harness()
            h.current = nil
            let originalTarget = PasteTarget(pid: 7, bundleID: "fixture.local")
            let native = NativeTextDelivery(read: {
                NativeTextDelivery.State(value: "", selection: NSRange(location: 0, length: 0))
            }, replaceSelection: { _ in })
            let destination = PasteFocus(target: originalTarget, element: nil, remote: nil, native: native)
            for state in [HistoryDelivery.confirmed, .unconfirmed, .pending] {
                var copied: [String] = [], attempts: [PasteTarget] = []
                let entry = HistoryEntry(text: "原生菜单测试", date: Date(), seconds: 0, app: "fixture", delivery: state)
                let menu = MenuBar(recentEntries: { [entry] }, hotkeys: { [] }, editedCount: { 0 }, retypeAction: h.action,
                                   captureDestination: { destination }, copy: { copied.append($0) })
                menu.onRetype = { retried, _, focus in
                    if retried.id == entry.id, let focus { attempts.append(focus.target) }
                }
                menu.menuNeedsUpdate(menu.menu)
                let row = menu.menu.items.first { $0.title.contains(entry.text) }
                check(row != nil, "可编辑宿主有明确的菜单动作")
                if let row { menu.menu.performActionForItem(at: menu.menu.index(of: row)) }
                h.clock.advance(0.2)
                if state == .confirmed {
                    check(attempts == [originalTarget] && copied.isEmpty, "有可编辑锚时显式重新输入沿用菜单打开前的目的地")
                } else {
                    check(attempts.isEmpty && copied == [entry.text] && row?.accessibilityLabel()?.contains("未确认") == true,
                          "已发未确认在原生宿主仍只允许复制，读屏能区分状态")
                }
            }
        }
        do {
            let h = Harness()
            let failed = HistoryEntry(text: "没有发送的原句", date: Date(), seconds: 0, app: "fixture", delivery: .notSent)
            let other = HistoryEntry(text: "迟到的另一次失败", date: Date(), seconds: 0, app: "fixture", delivery: .notSent)
            let recent = (0..<6).map { HistoryEntry(text: "后续句子 \($0)", date: Date(), seconds: 0, app: "fixture") }
            var copied: [String] = []
            let menu = MenuBar(recentEntries: { recent + [other, failed] }, hotkeys: { [] }, editedCount: { 0 },
                               retypeAction: h.action, captureDestination: { nil }, copy: { copied.append($0) })
            menu.preferredRecovery = failed.id
            menu.menuNeedsUpdate(menu.menu)
            let index = menu.menu.items.firstIndex { $0.title.contains(failed.text) }
            check(index != nil, "失败原句移出最近五条后仍有菜单恢复入口")
            if let index { menu.menu.performActionForItem(at: index) }
            check(copied == [failed.text], "恢复入口复制失败原句，不复制最新识别")
        }
        do {
            let h = Harness()
            h.current = nil
            let failed = HistoryEntry(text: "原句\n中文 and English", date: Date(), seconds: 1, app: "fixture", delivery: .notSent)
            let newer = HistoryEntry(text: "后来的一句", date: Date(), seconds: 1, app: "fixture", delivery: .confirmed)
            var entries = [newer, failed]
            let target = PasteTarget(pid: 7, bundleID: "fixture")
            let native = NativeTextDelivery(read: {
                NativeTextDelivery.State(value: "", selection: NSRange(location: 0, length: 0))
            }, replaceSelection: { _ in })
            var captures = 0, navigations = 0
            var writes: [String] = [], copies: [String] = []
            let menu = MenuBar(recentEntries: { entries }, editedCount: { 0 }, retypeAction: h.action,
                               captureDestination: {
                captures += 1
                return PasteFocus(target: target, element: nil, remote: nil, native: native)
            }, copy: { copies.append($0) })
            menu.anchorForRetype = { original in
                let captured = navigations
                var snapshot = original
                snapshot?.stillAtEditor = { navigations == captured }
                return snapshot
            }
            menu.onRetype = { entry, _, focus in
                if focus?.matchesCurrent(front: target) == true { writes.append(entry.text) }
            }
            func select(_ hint: String) {
                menu.menuNeedsUpdate(menu.menu)
                menu.menuWillOpen(menu.menu)
                navigations += 1  // 菜单中的键盘/鼠标选择
                entries = [newer] // 菜单跟踪期间后台状态更新
                menu.update(.init())
                menu.menuNeedsUpdate(menu.menu)
                let row = menu.menu.items.first { $0.toolTip == failed.text && $0.accessibilityLabel()?.hasPrefix(hint) == true }
                check(row != nil, "未发出的旧句可分别选重新输入和复制")
                if let row { menu.menu.performActionForItem(at: menu.menu.index(of: row)) }
                menu.menuDidClose(menu.menu)
                entries = [newer, failed]
            }
            select("重新输入")
            h.clock.advance(1)
            select("复制")
            h.clock.advance(1)
            check(writes == [failed.text] && copies == [failed.text], "重新输入取旧句一次，显式复制独立")
            select("重新输入")
            navigations += 1  // 菜单关闭后用户切换会话，宿主复用同一输入框
            h.clock.advance(1)
            check(captures == 3 && writes == [failed.text], "每次开菜单只捕获一次，离开菜单后不能误投")
        }
        print("Retype: \(passed) passed, \(failed) failed")
        if failed > 0 { exit(1) }
    }
}
