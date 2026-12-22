// 走真实 Hotkey.process 入口，在内存里记录向下游传递的事件；不安装钩子、不发送按键。
import Cocoa

private final class Harness {
    let hotkey: Hotkey
    var remote = true
    var output: [CGEvent] = []
    var down = 0, up = 0, cancelled = 0
    init(_ codes: [UInt16] = [58, 96]) {
        hotkey = Hotkey(codes: codes)
        hotkey.onDown = { [weak self] in self?.down += 1 }
        hotkey.onUp = { [weak self] in self?.up += 1 }
        hotkey.onOtherKey = { [weak self] in self?.cancelled += 1 }
    }
    func send(_ code: UInt16, _ pressed: Bool, _ flags: UInt64 = 0) {
        let event = CGEvent(keyboardEventSource: CGEventSource(stateID: .privateState), virtualKey: code, keyDown: pressed)!
        event.flags = CGEventFlags(rawValue: flags)
        send(event)
    }
    func send(_ event: CGEvent) {
        if !hotkey.process(event, remote: { self.remote }, replay: { self.output.append($0) }) { output.append(event) }
    }
    func mouse(_ type: CGEventType, _ button: Int64 = 4, flags: UInt64 = 0) {
        let event = CGEvent(source: CGEventSource(stateID: .privateState))!
        event.type = type
        event.flags = CGEventFlags(rawValue: flags)
        event.setIntegerValueField(.mouseEventButtonNumber, value: button)
        send(event)
    }
    var types: [CGEventType] { output.map(\.type) }
    var keys: [Int64] { output.map { $0.getIntegerValueField(.keyboardEventKeycode) } }
}

@main enum HotkeyTests {
    static var passed = 0, failed = 0
    static let option = CGEventFlags.maskAlternate.rawValue | 0x20
    static let control = CGEventFlags.maskControl.rawValue | 0x1
    static func check(_ ok: @autoclosure () -> Bool, _ name: String) {
        if ok() { passed += 1 } else { failed += 1; print("FAIL: \(name)") }
    }
    static func main() {
        do {
            let h = Harness([96, 1004])
            var confirmations = 0
            h.hotkey.onUp = { if h.hotkey.canConfirmEdit { confirmations += 1 } }
            h.send(96, true); h.send(96, false)
            check(confirmations == 1, "干净短按")
            h.mouse(.otherMouseDown); h.hotkey.resync(mouseDown: { _ in false }); h.mouse(.otherMouseUp)
            h.mouse(.otherMouseDown); h.send(96, true); h.send(96, false); h.mouse(.otherMouseUp)
            check(confirmations == 1, "漏抬键和重叠按键均不能确认")
            h.output = []
            let unchanged = h.hotkey.unchangedInput()
            h.hotkey.onEditKey = { $0 == 53 }
            h.send(53, true); h.hotkey.onEditKey = nil; h.send(53, false)
            check(unchanged() && h.output.isEmpty, "编辑 Esc 成对消费")
            h.send(53, true); h.send(53, false)
            check(h.output.count == 2 && !unchanged(), "普通 Esc 仍原样通过")
        }
        do {
            let h = Harness([1004, 63])
            h.mouse(.otherMouseDown)
            h.mouse(.leftMouseDown, 0); h.mouse(.leftMouseUp, 0)
            h.mouse(.otherMouseDown, 3); h.mouse(.otherMouseUp, 3)
            h.mouse(.otherMouseUp)
            check(h.types == [.leftMouseDown, .leftMouseUp, .otherMouseDown, .otherMouseUp]
                  && h.down == 1 && h.up == 1, "侧键录音不影响左键及另一个侧键")
        }
        for fnFirst in [false, true] {
            let h = Harness([1004, 63])
            h.send(63, true, 0x800000); h.mouse(.otherMouseDown)
            if fnFirst { h.send(63, false) } else { h.mouse(.otherMouseUp) }
            check(h.up == 0, "Fn 和侧键只松一个不结束录音")
            if fnFirst { h.mouse(.otherMouseUp) } else { h.send(63, false) }
            check(h.types == [.flagsChanged, .flagsChanged] && h.down == 1 && h.up == 1, "Fn 和侧键两种顺序都只录一次")
        }
        for optionFirst in [false, true] {
            let h = Harness([58, 1004])
            h.send(58, true, option); h.mouse(.otherMouseDown, flags: option)
            if optionFirst { h.send(58, false) }
            h.mouse(.otherMouseUp, flags: optionFirst ? 0 : option)
            if !optionFirst { h.send(58, false) }
            check(h.types == (optionFirst ? [.flagsChanged, .otherMouseDown, .flagsChanged, .otherMouseUp]
                                          : [.flagsChanged, .otherMouseDown, .otherMouseUp, .flagsChanged]),
                  "远端 Option 和侧键组合两种松开顺序都完整放行")
        }
        for change in ["暂停", "改绑定", "设置录制"] {
            let h = Harness([1004])
            h.mouse(.otherMouseDown)
            switch change {
            case "暂停": h.hotkey.paused = true
            case "改绑定": h.hotkey.codes = [63]
            default: h.hotkey.beginCapture { _ in }
            }
            h.mouse(.otherMouseUp)
            check(h.output.isEmpty && h.down == 1 && h.up == 1, "吞掉按下后\(change)，松开仍只在本机收尾")
        }
        for change in ["恢复", "绑定", "设置录制", "漏收按下"] {
            let h = Harness(change == "绑定" ? [63] : [1004])
            if change == "恢复" { h.hotkey.paused = true }
            if change != "漏收按下" { h.mouse(.otherMouseDown, change == "设置录制" ? 3 : 4) }
            h.hotkey.paused = false
            h.hotkey.codes = [1004]
            if change == "设置录制" { h.hotkey.beginCapture { _ in } }
            h.mouse(.otherMouseUp, change == "设置录制" ? 3 : 4)
            check(h.types == (change == "漏收按下" ? [.otherMouseUp] : [.otherMouseDown, .otherMouseUp])
                  && h.down == 0 && h.up == 0, "\(change)时不截走下游需要的松开")
        }
        do {
            let h = Harness([63])
            h.hotkey.beginCapture { _ in }
            h.mouse(.otherMouseDown); h.mouse(.otherMouseUp)
            check(h.output.isEmpty && h.down == 0 && h.up == 0, "设置录制吞下整对侧键，避免泄漏松开触发导航")
        }
        do {
            let h = Harness([1004])
            h.mouse(.otherMouseDown)
            h.hotkey.resync { $0.rawValue == 4 }
            check(h.up == 0, "唤醒时硬件第 5 键仍按住，继续录音")
            h.hotkey.resync { _ in false }
            check(h.up == 1 && h.output.isEmpty, "断连后重同步只结束录音，不向应用发送事件")
            h.mouse(.otherMouseUp)
            check(h.up == 1 && h.output.isEmpty, "迟到的松开不触发前进或重复收尾")
        }
        do {
            let h = Harness([1004])
            h.mouse(.otherMouseDown)
            h.hotkey.resync { _ in false }
            h.hotkey.paused = true
            h.mouse(.otherMouseDown); h.mouse(.otherMouseUp)
            check(h.types == [.otherMouseDown, .otherMouseUp], "上次松开丢失不影响之后放行的按键")
        }
        do {
            let h = Harness()
            h.send(58, true, option); h.send(58, false)
            check(h.output.isEmpty, "远端单按 Option 不发送 Alt 按下或松开")
            check(h.down == 1 && h.up == 1 && h.cancelled == 0, "本机录音仍完整开始结束")
            h.send(0, true); h.send(0, false)
            check(h.keys == [0, 0], "后续普通文字没有残留 Option")
        }
        for reverseRelease in [false, true] {
            let h = Harness()
            h.send(58, true, option); h.send(3, true, option)
            h.send(3, true, option) // 自动重复
            if reverseRelease {
                h.send(58, false); h.send(3, false)
            } else {
                h.send(3, false, option); h.send(58, false)
            }
            check(h.keys == (reverseRelease ? [58, 3, 3, 58, 3] : [58, 3, 3, 3, 58]), "Option+F 先补修饰键，含重复和两种松键顺序")
            check(h.output[0].flags.rawValue == option && h.output[1].flags.rawValue == option, "组合键保留通用与左右设备位")
            check(h.down == 1 && h.up == 1 && h.cancelled == 1, "组合操作只取消一次录音")
        }
        do {
            let h = Harness()
            h.send(58, true, option); h.send(96, true, option); h.send(96, false, option); h.send(58, false)
            check(h.keys == [58, 96, 96, 58], "Option+F5 即使 F5 是录音键也完整放行")
            check(h.down == 1 && h.up == 1 && h.cancelled == 1, "组合里的 F5 不再次启动录音")
        }
        for remote in [false, true] {
            let h = Harness([61]); h.remote = remote
            h.send(58, true, option); h.send(58, false)
            check(h.keys == [58, 58], "未绑定的左 Option 不拦截")
        }
        do {
            let h = Harness(); h.remote = false
            h.send(58, true, option); h.send(3, true, option); h.send(3, false, option); h.send(58, false)
            check(h.keys == [58, 3, 3, 58], "本机应用的 Option 组合键不变")
        }
        do {
            let h = Harness(); h.hotkey.paused = true
            h.send(58, true, option); h.send(58, false)
            check(h.keys == [58, 58] && h.down == 0, "暂停时单按 Option 恢复正常 Alt")
        }
        do {
            let h = Harness([61]); let right = CGEventFlags.maskAlternate.rawValue | 0x40
            h.send(61, true, right); h.send(61, false)
            check(h.output.isEmpty && h.down == 1 && h.up == 1, "绑定右 Option 时同样隔离")
        }
        do {
            let h = Harness(); h.send(58, true, option)
            h.hotkey.hitsLocalButton = { _ in true }
            for kind: CGEventType in [.leftMouseDown, .leftMouseDragged, .leftMouseUp] {
                let e = CGEvent(source: nil)!; e.type = kind; e.flags = CGEventFlags(rawValue: option)
                h.send(e)
                h.hotkey.hitsLocalButton = { _ in false }
            }
            check(h.output.map(\.type) == [.leftMouseDown, .leftMouseDragged, .leftMouseUp] && h.cancelled == 0,
                  "按住远程 Option 点本机切麦按钮，拖动和松开不打断听写")
            check(h.output.allSatisfy { $0.flags.rawValue & option == 0 }, "本机按钮点击不泄漏 Alt")
            let outside = CGEvent(source: nil)!; outside.type = .leftMouseDown; outside.flags = CGEventFlags(rawValue: option)
            h.send(outside); h.send(58, false)
            check(h.cancelled == 1 && h.output[3].type == .flagsChanged, "下一次点击按钮以外仍保留 Option 组合操作")
        }
        for kind: CGEventType in [.leftMouseDown, .rightMouseDown, .scrollWheel, .otherMouseDown] {
            let h = Harness(); h.send(58, true, option)
            let e = CGEvent(source: nil)!; e.type = kind; e.flags = CGEventFlags(rawValue: option)
            h.send(e); h.send(58, false)
            check(h.output.count == 3 && h.output[0].type == .flagsChanged && h.output[1].type == kind && h.cancelled == 1, "Option+鼠标操作补回修饰键并取消录音")
        }
        do {
            let h = Harness(); h.send(58, true, option)
            let move = CGEvent(source: nil)!; move.type = .mouseMoved; move.flags = CGEventFlags(rawValue: option)
            h.send(move); h.send(58, false)
            check(h.output.count == 1 && h.output[0].flags.rawValue & option == 0 && h.cancelled == 0, "录音时移动鼠标不泄漏 Alt，也不取消录音")
        }
        do {
            let h = Harness(); h.send(59, true, control); h.send(58, true, control | option)
            h.send(3, true, control | option); h.send(3, false, control | option)
            h.send(58, false, control); h.send(59, false)
            check(h.keys == [59, 58, 3, 3, 58, 59] && h.down == 0, "Ctrl 先按下的多修饰键组合不丢事件、不录音")
        }
        do {
            let h = Harness(); h.send(58, true, option); h.send(59, true, control | option)
            h.send(3, true, control | option); h.send(3, false, control | option)
            h.send(59, false, option); h.send(58, false)
            check(h.keys == [58, 59, 3, 3, 59, 58] && h.cancelled == 1, "Option 先按下的多修饰键组合完整放行")
        }
        do {
            let h = Harness(); h.send(58, true, option); h.remote = false; h.hotkey.codes = [96]
            h.send(58, false); h.send(0, true)
            check(h.keys == [0], "中途切应用或改绑定仍吞掉对应松开，不补过期 Alt")
        }
        do {
            let router = RemoteOption()
            let e = CGEvent(keyboardEventSource: nil, virtualKey: 58, keyDown: true)!; e.flags = CGEventFlags(rawValue: option)
            _ = router.route(e, enabled: true, codes: [58], remote: true)
            router.resync(flags: 0, keyDown: { _ in false })
            let a = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: true)!; a.flags = []
            check(router.route(a, enabled: true, codes: [58], remote: true).replay == nil, "漏收松开后重同步清除延期 Alt")
        }
        do {
            let h = Harness(); h.send(58, true, option); h.hotkey.paused = true; h.send(58, false)
            h.hotkey.paused = false; h.send(58, true, option); h.send(58, false)
            check(h.output.isEmpty && h.down == 2 && h.up == 2, "按住时暂停不会遗留本机热键状态")
        }
        do {
            let h = Harness(); h.send(0, true); h.send(58, true, option); h.send(0, false, option); h.send(58, false)
            check(h.keys == [0, 58, 0, 58] && h.down == 0, "普通键先按下再按 Option 也保留组合操作")
        }
        do {
            let h = Harness(); h.send(58, true, CGEventFlags.maskControl.rawValue | option); h.send(58, false, CGEventFlags.maskControl.rawValue)
            check(h.keys == [58, 58] && h.down == 0, "只带通用 Control 位也不误判成单按")
        }
        do {
            let h = Harness(); var captured: UInt16?
            h.hotkey.beginCapture { captured = $0 }
            h.send(58, true, option); h.send(58, false)
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
            check(h.keys == [58, 58] && captured == 58 && h.down == 0, "录制快捷键设置不经过隔离")
        }
        do {
            let h = Harness([1004, 63])
            h.mouse(.otherMouseDown)
            let first = h.hotkey.trackFocus()
            h.mouse(.otherMouseUp)
            check(first.untouched, "松开录音侧键不阻止回焦")
            h.mouse(.leftMouseDown)
            check(!first.untouched, "点击立即撤销主动回焦")
            h.mouse(.leftMouseUp)
            if case .clicked = first.kind { check(true, "单击可供原框复核") }
            else { check(false, "单击未完成") }
            h.mouse(.leftMouseDown)
            if case .cancelled = first.kind { check(true, "再次点击取消") }
            else { check(false, "多次点击仍可恢复") }
            for type in [CGEventType.rightMouseDown, .scrollWheel, .leftMouseDragged] {
                let intent = h.hotkey.trackFocus()
                h.mouse(type)
                check(!intent.untouched, "用户操作撤销回焦")
            }
            let keyboard = h.hotkey.trackFocus()
            h.send(48, true, CGEventFlags.maskCommand.rawValue)
            check(!keyboard.untouched, "切应用撤销回焦")
            let space = h.hotkey.trackFocus()
            h.hotkey.cancelFocusReturn()
            check(!space.untouched, "换桌面撤销回焦")
            let reset = h.hotkey.trackFocus()
            h.hotkey.resync()
            check(!reset.untouched, "漏事件撤销回焦")
        }
        print("Hotkey: \(passed) passed, \(failed) failed")
        if failed > 0 { exit(1) }
    }
}
