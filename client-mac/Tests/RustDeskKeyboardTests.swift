// 与 RustDeskKeyboardProbe.mm 一起编译。只在内存里验证 RustDesk 历史映射，不读写剪贴板、不向远端发字。
import Cocoa

@_silgen_name("nbime_rustdesk_keyboard_probe")
func rustDeskKeyboardProbe(_ events: UnsafeRawPointer) -> Int32

@_silgen_name("nbime_rustdesk_control_probe")
func rustDeskControlProbe(_ events: UnsafeRawPointer) -> Int32

@main enum RustDeskKeyboardTests {
    /// 完整事件还须带左侧修饰键的设备位；Flutter 用它同步左右修饰键状态。
    /// 见 Flutter macOS KeyCodeMap_Internal.h 的 kModifierFlagMetaLeft。
    static func shortcut(control: Bool = false) -> [CGEvent] {
        let source = CGEventSource(stateID: .privateState)
        let command = control ? CGEventFlags(rawValue: CGEventFlags.maskControl.rawValue | 0x1)
                              : CGEventFlags(rawValue: CGEventFlags.maskCommand.rawValue | 0x8)
        let modifier: CGKeyCode = control ? 59 : 55
        let keys: [(CGKeyCode, Bool, CGEventFlags)] = [
            (modifier, true, command), (9, true, command),
            (9, false, command), (modifier, false, []),
        ]
        let events = keys.compactMap { code, down, flags -> CGEvent? in
            guard let event = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: down) else { return nil }
            event.flags = flags
            return event
        }
        return events.count == keys.count ? events : []
    }

    static func convert(_ events: [CGEvent]) -> Int32 {
        let native = events.compactMap { NSEvent(cgEvent: $0) } as NSArray
        return rustDeskKeyboardProbe(Unmanaged.passUnretained(native).toOpaque())
    }

    static func main() {
        let controlEvents = shortcut(control: true).compactMap { NSEvent(cgEvent: $0) } as NSArray
        precondition(rustDeskControlProbe(Unmanaged.passUnretained(controlEvents).toOpaque()) == 31, "真实 Flutter 转换器必须完整转发 Control+V")
        let events = shortcut()
        let result = convert(events)
        guard result == 31 else {
            print("FAIL: 旧快捷键经过 RustDesk 的 Flutter 后，Command 没有包住 V（状态 \(result)，期望 31）")
            exit(1)
        }
        // 最像的旧实现：独立 Command 事件存在，但只带不区分左右的通用标志。
        let missingSide = events.compactMap { $0.copy() }
        for event in missingSide { event.flags = CGEventFlags(rawValue: event.flags.rawValue & ~0x8) }
        guard convert(missingSide) != 31 else {
            print("FAIL: 未复现缺失左 Command 标志时的退化")
            exit(1)
        }
        let missingSideOnV = events.compactMap { $0.copy() }
        for event in missingSideOnV where event.getIntegerValueField(.keyboardEventKeycode) == 9 {
            event.flags = .maskCommand
        }
        guard convert(missingSideOnV) != 31 else {
            print("FAIL: V 缺少设备位时应复现 Flutter 提前释放 Command")
            exit(1)
        }
        let bareV = Array(events[1...2]).compactMap { $0.copy() }
        for event in bareV { event.flags = .maskCommand }
        guard convert(bareV) != 31 else {
            print("FAIL: 仅 V 带通用 Command 标记不应通过")
            exit(1)
        }
        print("RustDesk Flutter keyboard: 5 passed, 0 failed（真实转换器识别 Command+V，三种错误实现均能复现丢失修饰键）")
    }
}
