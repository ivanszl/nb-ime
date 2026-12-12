// 在干净的临时 HOME 运行，HOME 与 CFFIXED_USER_HOME 必须指向同一临时目录。
import Cocoa

@main enum LearningPaneTests {
    private static var passed = 0

    static func main() throws {
        let variables = ProcessInfo.processInfo.environment
        let fm = FileManager.default
        guard let home = variables["CFFIXED_USER_HOME"], home == variables["HOME"],
              home.hasPrefix("/tmp/") || home.hasPrefix("/private/tmp/"),
              Settings.dir.resolvingSymlinksInPath() == URL(fileURLWithPath: home)
                .appendingPathComponent("Library/Application Support/NBIME").resolvingSymlinksInPath(),
              !fm.fileExists(atPath: Settings.dir.path) else {
            print("SKIP: 需要独立、空白的临时 HOME")
            return
        }
        _ = NSApplication.shared
        try fm.createDirectory(at: EditLog.dir, withIntermediateDirectories: true)
        let original = "# 保留备注\nClaude Code\nClawChat\n"
        try original.write(to: Settings.hotwordsURL, atomically: true, encoding: .utf8)
        let row = #"{"typed":"打开 Clochat 看看","final":"打开 ClawChat 看看","changed":true}"#
        try (row + "\n" + row + "\n").write(to: EditLog.url, atomically: true, encoding: .utf8)
        let pane = WordsPane()
        let panel = NSPanel(contentRect: pane.view.bounds, styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.contentView = pane.view
        panel.alphaValue = 0
        panel.ignoresMouseEvents = true
        panel.orderFrontRegardless()
        defer { panel.orderOut(nil) }

        func controls(_ v: NSView) -> [NSButton] {
            if let b = v as? NSButton { return [b] }
            return v.subviews.flatMap(controls)
        }
        func button(_ name: String) -> NSButton? {
            controls(pane.view).first { ($0.title == name || $0.identifier?.rawValue == name) && !$0.isHiddenOrHasHiddenAncestor }
        }
        func wait(_ label: String, until ready: () -> Bool) {
            let deadline = Date().addingTimeInterval(3)
            while !ready(), Date() < deadline {
                RunLoop.current.run(until: Date().addingTimeInterval(0.02))
                pane.view.layoutSubtreeIfNeeded()
            }
            guard ready() else { print("FAIL", label); exit(1) }
            passed += 1
        }
        func click(_ name: String) {
            wait("按钮出现 " + name) { button(name) != nil }
            let control = button(name)!
            guard control.sendAction(control.action, to: control.target) else {
                print("FAIL: 无法点击", name)
                exit(1)
            }
        }
        try checkOriginal(original)
        click("调优详情")
        wait("建议行可见") { button("始终替换") != nil && button("忽略") != nil }
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            pane.view.appearance = NSAppearance(named: appearance)
            pane.view.layoutSubtreeIfNeeded()
            let frame = pane.stack.convert(button("忽略")!.bounds, from: button("忽略")!)
            wait("建议行按钮不被裁剪") { pane.stack.bounds.contains(frame) && frame.width > 0 }
        }
        try checkOriginal(original)
        click("始终替换")
        wait("规则立即生效") { Replace.apply("打开 Clochat", Settings.replaceRules()).text == "打开 ClawChat" }
        wait("已学习建议收起") { button("始终替换") == nil }
        click("undo")
        try checkOriginal(original)
        click("忽略")
        wait("忽略写入本地") { EditLearner.loadIgnored().contains("clochat=>ClawChat") }
        wait("忽略后不再建议") { button("忽略") == nil }
        try checkOriginal(original)
        print("LearningPane: \(passed) passed, 0 failed")
    }

    static func checkOriginal(_ original: String) throws {
        let stored = try String(contentsOf: Settings.hotwordsURL, encoding: .utf8)
        guard stored == original else { print("FAIL: 原始词库变化"); exit(1) }
        passed += 1
    }
}
