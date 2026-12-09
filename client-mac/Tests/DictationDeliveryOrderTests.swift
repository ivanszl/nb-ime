// 与 PasteClock.swift、生产 Sources（不含 main.swift）同编。全部文字与选区均在合成宿主内。
import Cocoa

@main enum DictationDeliveryOrderTests {
    static var passed = 0
    static var failed = 0
    static func check(_ condition: @autoclosure () -> Bool, _ name: String) {
        if condition() { passed += 1 } else { failed += 1; print("FAIL: \(name)") }
    }

    final class Editor {
        let pid: pid_t
        let node: AXUIElement
        var value = ""
        var selection = NSRange(location: 0, length: 0)
        var accepts = true
        var writes: [String] = []

        init(_ pid: pid_t) {
            self.pid = pid
            node = AXUIElementCreateApplication(pid)
        }

        func capture() -> PasteFocus {
            let native = NativeTextDelivery(identity: .init(pid: pid, window: node, element: node), read: {
                .init(value: self.value, selection: self.selection)
            }, replaceSelection: { text in
                self.writes.append(text)
                if self.accepts {
                    self.value = (self.value as NSString).replacingCharacters(in: self.selection, with: text)
                    self.selection = NSRange(location: self.selection.location + text.utf16.count, length: 0)
                }
            })
            return .init(target: .init(pid: pid, bundleID: "fixture"), element: node, remote: nil, native: native)
        }
    }

    final class Harness {
        let clock = PasteClock()
        lazy var order = DictationDeliveryOrder(now: { self.clock.now }, later: clock.later)
        let editor = Editor(474711)
        var retained: [UUID] = []

        func begin(_ chosen: Editor? = nil) -> UUID {
            let id = UUID()
            order.begin(id, destination: (chosen ?? editor).capture())
            return id
        }

        func ready(_ id: UUID, _ text: String) {
            order.ready(id) { decision in
                switch decision {
                case .retain:
                    self.retained.append(id)
                    self.order.finish(id, .notSent)
                case .deliver(let destination):
                    var outcome = DictationDeliveryOrder.Outcome.notSent
                    PasteDelivery().paste(text, destination: destination, confirmed: { value, caret in
                        outcome = .confirmed(value: value, caret: caret)
                    }, report: { status in
                        if status == .posted { outcome = .unconfirmed }
                    })
                    self.order.finish(id, outcome)
                }
            }
        }
    }

    static func main() {
        for reversed in [false, true] {
            let h = Harness()
            let a = h.begin(), b = h.begin()
            if reversed { h.ready(b, "🦦"); h.ready(b, "重复") }
            h.ready(a, "竹")
            if !reversed { h.ready(b, "🦦") }
            h.clock.advance(0)
            check(h.editor.value == "竹🦦" && h.editor.writes == ["竹", "🦦"] && h.retained.isEmpty,
                  "重叠开录、\(reversed ? "倒序" : "正序")定稿后按原始顺序各插入一次")
            check(!h.order.contains(a) && !h.order.contains(b), "终态关闭两轮在途状态")
        }
        do {
            let h = Harness()
            let a = h.begin(), b = h.begin()
            h.ready(b, "B"); h.ready(a, "A")
            h.editor.selection = NSRange(location: 0, length: 0)
            h.clock.advance(0)
            check(h.retained == [b] && h.editor.value == "A" && h.editor.writes.count == 1,
                  "两次投递之间手移光标，保留第二句")
        }
        do {
            let h = Harness()
            let a = h.begin(), b = h.begin()
            h.ready(b, "B"); h.ready(a, "A")
            h.editor.value = "人工"; h.editor.selection = NSRange(location: 2, length: 0)
            h.clock.advance(0)
            check(h.retained == [b] && h.editor.value == "人工", "用户编辑后不沿用上一轮回执")
        }
        do {
            let h = Harness()
            h.editor.value = "原"
            h.editor.selection = NSRange(location: 0, length: 1)
            let a = h.begin(), b = h.begin()
            h.ready(b, "B"); h.ready(a, "A"); h.clock.advance(0)
            check(h.retained == [b] && h.editor.value == "A", "重叠的非空选区只替换一次")
        }
        do {
            let h = Harness()
            let a = h.begin(), b = h.begin()
            h.editor.accepts = false
            h.ready(b, "B"); h.ready(a, "A"); h.clock.advance(0)
            check(h.editor.writes == ["A"] && h.retained == [b], "上句已尝试而不知结果时不在同一输入框接写")
        }
        do {
            let h = Harness(), other = Editor(474712)
            let a = h.begin(), b = h.begin(other)
            h.editor.accepts = false
            h.ready(b, "B"); h.ready(a, "A"); h.clock.advance(0)
            check(other.value == "B" && h.retained.isEmpty, "另一独立输入框仍按自身锚点输入")
        }
        for stopped in [DictationDeliveryOrder.Outcome.notSent, .skipped] {
            let h = Harness()
            let a = h.begin(), b = h.begin()
            h.ready(b, "B")
            h.order.finish(a, stopped); h.clock.advance(0)
            check(h.editor.value == "B" && h.retained.isEmpty, "未执行的前一轮释放后续原锚")
        }
        do {
            let h = Harness()
            let a = h.begin(), b = h.begin()
            h.ready(b, "B")
            h.clock.advance(4.01)
            check(h.retained == [b] && !h.order.contains(b), "队头超时不挂住已定稿后句")
            h.ready(b, "B"); h.ready(a, "A"); h.clock.advance(5)
            check(h.editor.writes == ["A"] && h.retained == [b], "晚回执或重复 ready 不复活超时轮次")
        }
        do {
            let h = Harness()
            let a = h.begin(), cancelled = h.begin()
            h.order.finish(cancelled, .skipped)
            let b = h.begin()
            h.ready(b, "B"); h.ready(a, "A"); h.clock.advance(0)
            check(h.editor.writes == ["A"], "不跨过已取消的中间手势重选光标")
        }
        print("DictationDeliveryOrder: \(passed) passed, \(failed) failed, 0 skipped")
        if failed != 0 { exit(1) }
    }
}
