// 编译生产 Sources（排除 main.swift）及本文件，在 macOS 测试桌面运行。
// 真实 WebKit 窗口接收生产构造的 NSEvent；系统前台、跨进程 AX 与全局热键另行实测。
import Cocoa
import WebKit

@main enum WebEditorDeliveryTests {
    static var passed = 0
    static var failed = 0

    static func check(_ condition: Bool, _ label: String) {
        if condition { passed += 1 } else { failed += 1; print("FAIL: \(label)") }
    }

    static func wait(_ seconds: Double, until ready: () -> Bool) -> Bool {
        let deadline = ProcessInfo.processInfo.systemUptime + seconds
        while ProcessInfo.processInfo.systemUptime < deadline {
            if ready() { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.01))
        }
        return ready()
    }

    static func evaluate(_ expression: String, in view: WKWebView) -> Any? {
        var finished = false
        var result: Any?
        view.evaluateJavaScript(expression) { value, error in
            if error == nil { result = value }
            finished = true
        }
        return wait(2, until: { finished }) ? result : nil
    }

    static func main() {
        NSApplication.shared.setActivationPolicy(.accessory)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 520, height: 250),
                              styleMask: [.titled], backing: .buffered, defer: false)
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let web = WKWebView(frame: window.contentView!.bounds, configuration: config)
        window.title = "NBIME synthetic WebKit fixture"
        window.contentView = web
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(web)
        web.loadHTMLString("""
        <!doctype html><meta charset="utf-8">
        <div contenteditable="plaintext-only" id="editor">[XX]</div><input id="other">
        <script>
        const editor = document.getElementById("editor");
        const stats = { keydowns: 0, enters: 0 };
        editor.addEventListener("keydown", event => {
            stats.keydowns++;
            if (event.key === "Enter") stats.enters++;
        });
        function selectOriginal() {
            editor.innerText = "[XX]";
            editor.focus();
            const range = document.createRange();
            range.setStart(editor.firstChild, 1);
            range.setEnd(editor.firstChild, 3);
            const selection = getSelection();
            selection.removeAllRanges();
            selection.addRange(range);
        }
        function editorState() {
            const selection = getSelection();
            if (!selection.rangeCount) return null;
            const range = selection.getRangeAt(0);
            const suffix = document.createRange();
            suffix.selectNodeContents(editor);
            suffix.setStart(range.endContainer, range.endOffset);
            // Fixture limits the suffix to one line. Range.toString omits block breaks
            // in document order, whereas innerText counts rendered line breaks.
            const value = editor.innerText;
            const length = selection.toString().length;
            return { value, start: value.length - suffix.toString().length - length, length };
        }
        selectOriginal();
        </script>
        """, baseURL: nil)

        func js(_ expression: String) -> Any? { evaluate(expression, in: web) }
        func focused() -> Bool { js("document.activeElement === editor") as? Bool == true }
        func state() -> NativeTextDelivery.State? {
            guard let data = js("editorState()") as? [String: Any], let value = data["value"] as? String,
                  let start = data["start"] as? Int, let length = data["length"] as? Int else { return nil }
            return NativeTextDelivery.State(value: value, selection: NSRange(location: start, length: length))
        }
        guard wait(8, until: focused), window.isVisible else {
            print("BLOCKED: synthetic WebKit window unavailable")
            exit(3)
        }
        let boardGeneration = NSPasteboard.general.changeCount
        let sample = "测A\n中👩🏽‍💻e\u{301}abcdefghijklmnopqr第二行"
        let anchor = NativeTextDelivery(read: state, isFocused: focused, typeText: { text in
            guard let pair = NativeTextDelivery.textKeyEvents(for: text),
                  let down = NSEvent(cgEvent: pair.0), let up = NSEvent(cgEvent: pair.1) else { return false }
            window.sendEvent(down)
            window.sendEvent(up)
            return true
        }, replaceSelection: { _ in fatalError("unexpected AX edit") })
        guard let anchor else { print("FAIL: unable to capture fixture selection"); exit(1) }

        var posted = 0
        let target = PasteFocus(target: PasteTarget(pid: getpid(), bundleID: "test.web-editor"),
                                element: nil, remote: nil, native: anchor)
        func deliver(_ text: String, to focus: PasteFocus?) -> [PasteStatus] {
            var statuses = [PasteStatus]()
            PasteDelivery().paste(text, destination: focus, validating: focused, report: {
                statuses.append($0)
                if $0 == .posted { posted += 1 }
            })
            return statuses
        }
        func exact() -> Bool { state()?.value.utf16.elementsEqual(("[" + sample + "]").utf16) == true }
        func undo() -> Bool {
            js("document.execCommand('undo')") as? Bool == true && state()?.value == "[XX]"
        }
        check(state()?.selection == NSRange(location: 1, length: 2), "fixture selected original span")
        check(deliver(sample, to: target) == [.posted, .observed], "first delivery confirmed")
        check(exact(), "exact mixed Unicode and line break in selected span")
        check(undo(), "one browser undo restores the original text")

        _ = js("selectOriginal()")
        let entry = HistoryEntry(text: sample, date: Date(), seconds: 0, app: "fixture", delivery: .notSent)
        let bar = MenuBar(recentEntries: { [entry] }, hotkeys: { [] }, editedCount: { 0 },
                          retypeAction: RetypeAction(observe: { _ in nil }), captureDestination: { target },
                          copy: { _ in fatalError("retype changed the clipboard") })
        var repeated: [PasteStatus]?
        bar.onRetype = { entry, _, destination in repeated = deliver(entry.text, to: destination) }
        let menu = bar.contextMenu()
        let retry = menu.items.first { $0.attributedTitle?.string.contains("重新输入未发送结果") == true }
        if let retry { menu.performActionForItem(at: menu.index(of: retry)) }
        check(wait(2, until: { repeated != nil }) && repeated == [.posted, .observed], "explicit menu retype confirmed")
        check(exact() && posted == 2, "each action replaced its selection exactly once")
        check(undo(), "one browser undo restores original after explicit retype")

        _ = js("selectOriginal(); document.getElementById('other').focus()")
        check(deliver(sample, to: target) == [.targetChanged], "focus change cancels captured delivery")
        check(js("editor.innerText === '[XX]' && document.getElementById('other').value === ''") as? Bool == true,
              "other focused field stayed empty")
        check(js("stats.keydowns === 2 && stats.enters === 0") as? Bool == true, "two text events and zero Enter events")
        check(NSPasteboard.general.changeCount == boardGeneration, "general clipboard generation unchanged")
        print("WebEditorDelivery: \(passed) passed, \(failed) failed")
        exit(failed == 0 ? 0 : 1)
    }
}
