// 与 PasteClock.swift 和 Sources 下除 main.swift 外的文件同编。
// 仅使用命名剪贴板。拦截发键，用合成编辑器和虚拟时钟控制回读及竞争顺序。
import Cocoa

@main enum PasteObservationTests {
    private static var passed = 0, failed = 0
    private static func check(_ ok: Bool, _ name: String) {
        if ok { passed += 1 } else { failed += 1; print("FAIL: \(name)") }
    }

    private static func expectedState() {
        typealias State = NativeTextDelivery.State
        let source = "前🌕原文尾"
        let selection = NSRange(location: 3, length: 2)
        let before = State(value: source, selection: selection)!
        check(EditWatcher.expectedPaste("原文", in: before) == nil, "同文替换即使光标移动也不算落字")
        let expected = EditWatcher.expectedPaste("🌈", in: before)
        let end = NSRange(location: 5, length: 0)
        check(expected?.matches(State(value: "前🌕🌈尾", selection: end)) == true, "完整替换，光标按 UTF-16 计")
        check(expected?.matches(State(value: "前🌕🌈尾", selection: selection)) == false, "选区未折叠不确认")
        check(expected?.matches(State(value: "前🌕🌈尾", selection: .init(location: 3, length: 0))) == false,
              "全文相同但光标位置不符")
        check(expected?.matches(State(value: "前🌕🌈改", selection: end)) == false, "其他位置被改动不确认")
        check(State(value: source, selection: .init(location: 2, length: 0)) == nil, "拒绝拆开代理对的光标")
        check(State(value: "e\u{301}", selection: .init(location: 1, length: 0)) == nil, "拒绝拆开组合字符的光标")
        let duplicate = State(value: "原文", selection: .init(location: 2, length: 0))!
        let appended = EditWatcher.expectedPaste("原文", in: duplicate)
        check(appended?.matches(duplicate) == false, "原框已有同文不足以确认")
        check(appended?.matches(State(value: "原文原文", selection: .init(location: 4, length: 0))) == true,
              "同文再次实际插入可以确认")
        let left = "前缀重复", right = "重复尾"
        let repeated = EditField(value: left + "重复" + "修正重复内容" + "重复" + right)
        check(repeated.segment(head: "重复", tail: "重复", app: "fixture", latest: "原文",
                               leading: left.utf16.count, trailing: right.utf16.count)
                == "修正重复内容", "头尾锚点重复时只取原位置")
        check(repeated.segment(head: "重复", tail: "重复", app: "fixture", latest: "原文",
                               leading: left.utf16.count - 1, trailing: right.utf16.count)
                == nil, "原锚点偏移时不转移到其他同文")
    }

    private final class Attempt {
        var statuses: [PasteStatus] = []
        var before: String?
        var reads = 0
    }

    static func main() {
        expectedState()
        let clock = PasteClock()
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        func copy(_ text: String) {
            board.clearContents()
            precondition(board.setString(text, forType: .string))
        }
        func contents() -> String? { board.string(forType: .string) }
        copy("原剪贴板")
        let local = PasteTarget(pid: 1, bundleID: "fixture")
        var front = local, focused = true
        var field = "", writes = 0, accepted = true
        let delivery = PasteDelivery(pasteboard: board, target: { front }, post: { event in
            guard event.type == .keyDown, event.getIntegerValueField(.keyboardEventKeycode) == 9 else { return }
            writes += 1
            if accepted { field += contents()! }
        }, later: clock.later, now: { clock.now }, log: { _ in })
        func send(_ text: String, readable: Bool = true, onRead: (() -> Void)? = nil) -> Attempt {
            let attempt = Attempt()
            let destination = PasteFocus(target: front, element: nil, remote: nil)
            delivery.paste(text, destination: destination, validating: { focused }, observe: {
                guard readable else { return nil }
                let before = field
                attempt.before = before
                return {
                    attempt.reads += 1
                    onRead?()
                    return field == before + text
                }
            }, report: { attempt.statuses.append($0) })
            return attempt
        }

        let first = send("甲"), second = send("甲")
        clock.advance(0.05)
        check(first.statuses == [.posted] && first.reads == 0, "明确发键不能直接标记落字")
        check(second.statuses == [.queued] && second.before == nil, "队列内不提前读取下一轮原文")
        clock.advance(2)
        check(first.before == "" && first.statuses == [.posted, .observed] && first.reads == 1, "首轮仅确认一次")
        check(second.before == "甲" && second.statuses == [.queued, .posted, .observed] && second.reads == 1,
              "同文第二轮按实际发键前的快照确认")
        check(writes == 2 && field == "甲甲" && contents() == "原剪贴板", "连续听写各粘一次并归还原板")

        accepted = false
        let ignored = send("甲")
        clock.advance(3)
        check(ignored.statuses == [.posted] && ignored.reads == 3 && writes == 3 && field == "甲甲",
              "宿主忽略粘贴，不认领原有同文也不重发")
        accepted = true
        let unreadable = send("乙", readable: false)
        clock.advance(1)
        check(unreadable.statuses == [.posted] && unreadable.reads == 0 && writes == 4, "不可读框照常投递一次")

        let moved = send("丙")
        clock.advance(0.05)
        focused = false
        clock.advance(1)
        check(moved.statuses == [.posted] && moved.reads == 0 && writes == 5, "发键后焦点变化，停止回读")
        focused = true
        let cancelled = send("丁")
        front = PasteTarget(pid: 2, bundleID: "other")
        clock.advance(1)
        check(cancelled.statuses == [.targetChanged] && cancelled.reads == 0 && writes == 5, "发键前换目标，未投递不回读")

        front = local
        let lost = send("戊")
        copy("戊")
        clock.advance(1)
        check(lost.statuses == [.clipboardChanged] && lost.reads == 0 && writes == 5 && contents() == "戊",
              "发键前同文复制也失去所有权")
        let taken = send("己"), queued = send("庚")
        clock.advance(0.05)
        copy("己")
        clock.advance(2)
        check(taken.statuses == [.posted] && taken.reads == 0 && contents() == "己", "发键后同文复制不确认，不覆盖新板")
        check(queued.statuses == [.queued, .clipboardChanged] && queued.before == nil && writes == 6, "新复制淘汰旧排队请求")
        let racing = send("辛", onRead: { copy("回读中复制") })
        clock.advance(1)
        check(racing.statuses == [.posted] && racing.reads == 1 && writes == 7 && contents() == "回读中复制",
              "回读期间剪贴板易主，即使回读匹配也不确认")

        front = PasteTarget(pid: 3, bundleID: "com.carriez.rustdesk")
        let remote = send("壬")
        clock.advance(5)
        check(remote.statuses == [.syncing, .posted] && remote.before == nil && remote.reads == 0 && writes == 8,
              "远程只投递一次，不在本机读框确认")
        front = local
        accepted = false
        let delayed = send("迟")
        clock.advance(0.28)
        field += "迟"
        clock.advance(1)
        check(delayed.statuses == [.posted, .observed] && delayed.reads == 3 && writes == 9,
              "慢输入框第三次确认，按键只发一次")
        let switched = send("换")
        clock.advance(0.1)
        focused = false
        clock.advance(1)
        check(switched.statuses == [.posted] && switched.reads == 1 && writes == 10,
              "重试期间切换焦点立即停止")
        print("PasteObservation: \(passed) passed, \(failed) failed")
        if failed > 0 { exit(1) }
    }
}
