// 合成选区和 AppKit 文稿，无系统发键与通用剪贴板写入。显式传入回环端口可联测自托管 Q4。
import Cocoa

@main enum VoiceEditTests {
    static var passed = 0, failed = 0

    static func check(_ condition: Bool, _ name: String) {
        if condition { passed += 1 } else { failed += 1; print("FAIL \(name)") }
    }

    static func main() {
        _ = NSApplication.shared
        let text = "这里Claude，Claude Code 和 ClaudeX。"
        func action(_ spoken: String) -> VoiceEdit.Action { VoiceEdit.action(spoken, source: text) }
        check(action("把这里的 Claude 全部换成 Codex。") == .replace("这里Codex，Codex Code 和 ClaudeX。"), "token boundaries")
        check(action("请把 Claude Code 改为 ClawChat") == .replace("这里Claude，ClawChat 和 ClaudeX。"), "literal phrase")
        check(action("改成明天开会。") == .replace("明天开会"), "direct replacement")
        check(action("替换为：$1") == .replace("$1"), "literal replacement")
        check(action("将这里换成$1") == .replace("$1Claude，Claude Code 和 ClaudeX。"), "escape replacement")
        for instruction in ["这段话再简洁一点", "帮我分成三个要点", "翻译成英文，语气自然一点", "这句话说得太重了，委婉一点", "润色", "改成更正式的语气"] {
            check(action(instruction) == .rewrite(instruction), instruction)
        }
        for instruction in ["", "取消。", "不要改成英文", "润色，算了", "撤销", "随便说几句", "把不存在的词换成测试", "替换成", String(repeating: "改", count: 301)] {
            if case .stop = action(instruction) { check(true, instruction) } else { check(false, instruction) }
        }
        if case .stop = VoiceEdit.action("润色", source: String(repeating: "文", count: 1501)) {
            check(true, "limit")
        } else { check(false, "limit") }

        var settings = Settings()
        settings.voiceEditing = true
        settings.tunnelHost = "fixture"
        settings.polishProvider = .flash
        settings.polishLocalPort = 12345
        let url = VoiceEdit.endpoint(settings)
        check(url?.absoluteString == "http://127.0.0.1:12345/v1/chat/completions", "never select Flash")
        let initial = NativeTextDelivery.State(value: "前🌈原文后", selection: NSRange(location: 3, length: 2))!
        var state: NativeTextDelivery.State? = initial
        var focus = true, untouched = true
        let editor = NativeTextDelivery(read: { state }, isFocused: { focus }, replaceSelection: { _ in })!
        let edit = VoiceEdit(editor: editor, unchanged: { untouched }, service: url, connectionKey: settings.connectionKey)
        check(editor.selectedText == "原文" && edit.valid(for: settings), "UTF16 selection")
        check(editor.acceptsEdit("甲\n乙") && !editor.acceptsEdit("a\u{1b}b"), "safe multiline")
        let field = NativeTextDelivery(read: { .init(value: "原文", selection: NSRange(location: 0, length: 2), multiline: false) },
                                       replaceSelection: { _ in })!
        check(!field.acceptsEdit("甲\n乙"), "single-line field")
        state = .init(value: initial.value, selection: NSRange(location: 4, length: 1))
        check(!edit.valid(for: settings), "selection drift")
        state = .init(value: "前🌈原文变", selection: initial.selection)
        check(!edit.valid(for: settings), "document drift")
        state = nil
        check(!edit.valid(for: settings), "AX unavailable")
        state = initial
        focus = false
        check(!edit.valid(for: settings), "focus drift")
        focus = true
        untouched = false
        check(!edit.valid(for: settings), "input drift")
        untouched = true
        settings.voiceEditing = false
        check(!edit.valid(for: settings), "disabled mid-edit")
        settings.voiceEditing = true
        settings.tunnelHost = "different-host"
        check(!edit.valid(for: settings), "tunnel host changed on same port")
        settings.tunnelHost = "fixture"
        settings.polishLocalPort += 1
        check(!edit.valid(for: settings), "endpoint change")
        settings.polishLocalPort = -1
        check(VoiceEdit.endpoint(settings) == nil, "invalid port")

        func model(_ response: String, reason: String = "stop") -> String? {
            let data = try! JSONSerialization.data(withJSONObject: ["choices": [["finish_reason": reason, "message": ["content": response]]]])
            return VoiceEdit.parse(data)
        }
        check(model("  合法文本\n") == "合法文本", "clean response")
        check(model("没写完", reason: "length") == nil, "truncated response")
        for invalid in ["", "  ", "<think>思考</think>", "以下是修订", "修改后：内容", "a\u{0}b", String(repeating: "长", count: 3001)] {
            check(model(invalid) == nil, "unsafe response")
        }

        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 100),
                              styleMask: [.titled], backing: .buffered, defer: false)
        let view = NSTextView(frame: window.contentView!.bounds)
        view.allowsUndo = true
        window.contentView!.addSubview(view)
        window.makeFirstResponder(view)
        view.string = "前🌈原文后"
        view.setSelectedRange(initial.selection)
        var writes = 0
        let host = NativeTextDelivery(read: {
            .init(value: view.string, selection: view.selectedRange())
        }, replaceSelection: { text in
            writes += 1
            view.setAccessibilitySelectedText(text)
        })!
        let local = VoiceEdit.action("改成新文", source: host.selectedText!)
        guard case .replace(let result) = local else { exit(1) }
        func submit() {
            _ = host.send(result, valid: { host.selectionUnchanged() }, attempted: {}, confirmed: { _, _ in })
        }
        submit()
        submit()
        check(writes == 1 && host.containsEdit(result) && view.string == "前🌈新文后", "exactly one selection edit")
        view.undoManager?.undo()
        check(view.string == initial.value, "AppKit undo")

        if let raw = ProcessInfo.processInfo.environment["NBIME_TEST_Q4_PORT"], let port = Int(raw) {
            settings.polishLocalPort = port
            guard let service = VoiceEdit.endpoint(settings) else { exit(1) }
            let samples: [(String, String, (String) -> Bool)] = [
                ("改得简洁一点", "我想在这里跟大家说一下，我们计划在明天上午召开一次会议。", { $0.count < 28 && $0.contains("明天") }),
                ("翻译成英文，语气自然一点", "我们明天见。", { $0.lowercased().contains("tomorrow") }),
                ("帮我分成三个要点", "第一要核对原文，第二要检查选区，第三要测试撤销。", { $0.split(separator: "\n").count == 3 })
            ]
            for (instruction, source, accepts) in samples {
                var complete = false, output: String?
                VoiceEdit.rewrite(instruction, source: source, service: service) { output = $0; complete = true }
                let deadline = Date().addingTimeInterval(22)
                while !complete && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.03)) }
                print("Q4 \(instruction) → \(output ?? "(nil)")")
                check(output.map(accepts) == true, instruction)
            }
        }
        print("VoiceEditTests \(passed) passed, \(failed) failed")
        if failed > 0 { exit(1) }
    }
}
