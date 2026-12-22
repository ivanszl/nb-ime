// 菜单栏：图标本身就是状态（平时单色 NB，说话时声波变红，识别中声波轮流亮，连不上 / 暂停时变灰）。
// 菜单参考微信输入法，只放每天会碰的东西（design/mockup.html 第 3 节）。

import Cocoa

final class MenuBar: NSObject, NSMenuDelegate {
    enum Status: Equatable {
        case ready              // 已连接，可以说
        case offline            // 连不上
        case noLocalNetwork     // 连不上，因为没允许访问本地网络
        case needsAccess        // 没有辅助功能权限
        case paused
    }

    struct State: Equatable {
        var status = Status.offline
        var recording = false
        var thinking = false
    }

    var onPause: (() -> Void)?
    var onReconnect: (() -> Void)?
    var onSettings: (() -> Void)?
    var onAccess: (() -> Void)?
    var onLocalNetwork: (() -> Void)?
    var onRetype: ((HistoryEntry, RetypeAction.Valid?, PasteFocus?) -> Void)?
    var onRetypeCancelled: ((HistoryEntry) -> Void)?
    var retypeIsCurrent: ((HistoryEntry) -> (() -> Bool))?
    var anchorForRetype: (PasteFocus?) -> PasteFocus? = { $0 }
    var preferredRecovery: UUID?
    var onTune: (() -> Void)?

    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    let menu = NSMenu()
    private let header = MenuHeader()
    private var state = State()
    private var spin: Timer?
    private var spinFrame = 0
    private var tracking = false
    private var preparedForOpen = false
    private let recentEntries: () -> [HistoryEntry]
    private let hotkeys: () -> [UInt16]
    private let tuningHint: () -> (text: String, due: Bool)?
    private let retypeAction: RetypeAction
    private let copy: (String) -> Void
    private let captureDestination: () -> PasteFocus?
    private var regularDestination: PasteFocus?
    private var recoveryEditor: NativeTextDelivery?

    init(recentEntries: @escaping () -> [HistoryEntry] = { History.items },
         hotkeys: @escaping () -> [UInt16] = { Settings.current.hotkeyCodes },
         editedCount: (() -> Int)? = nil,
         tuningHint: (() -> (text: String, due: Bool)?)? = nil,
         retypeAction: RetypeAction = RetypeAction(),
         captureDestination: @escaping () -> PasteFocus? = { PasteFocus.capture(app: NSWorkspace.shared.frontmostApplication, beforeMenu: true) },
         copy: @escaping (String) -> Void = Paster.copy) {
        self.recentEntries = recentEntries
        self.hotkeys = hotkeys
        if let tuningHint {
            self.tuningHint = tuningHint
        } else if let editedCount {
            self.tuningHint = {
                let n = editedCount()
                return n > 0 ? ("已攒 \(n) 处改字", n >= 15) : nil
            }
        } else {
            self.tuningHint = {
                let st = Tuning.status()
                return st.menuHint.map { ($0, st.isDue) }
            }
        }
        self.captureDestination = captureDestination
        self.retypeAction = retypeAction
        self.copy = copy
        super.init()
        menu.delegate = self
        menu.autoenablesItems = false
        statusItem.button?.target = self
        statusItem.button?.action = #selector(openStatusMenu)
        statusItem.button?.sendAction(on: [.leftMouseDown, .rightMouseDown])
        statusItem.button?.toolTip = "NB 输入法"
        update(state)
    }

    func update(_ s: State) {
        state = s
        if s.thinking && !s.recording {
            if spin == nil {
                let t = Timer(timeInterval: 0.35, repeats: true) { [weak self] _ in
                    guard let self else { return }
                    self.spinFrame += 1
                    self.statusItem.button?.image = Glyph.menuBarImage(.thinking(self.spinFrame))
                }
                RunLoop.main.add(t, forMode: .common)
                spin = t
            }
        } else {
            spin?.invalidate()
            spin = nil
        }
        let glyph: Glyph.MenuState = s.recording ? .recording : s.thinking ? .thinking(spinFrame) : s.status == .ready ? .normal : .dimmed
        statusItem.button?.image = Glyph.menuBarImage(glyph)
        header.status = s.status
        // 只在打开时重建菜单。扫描改字记录不应阻塞录音或投递。
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        guard !tracking else { return }
        prepareStatusMenu()
    }
    func menuWillOpen(_ menu: NSMenu) {
        // AX 打开菜单时，AppKit 可以先通知 willOpen，再通知 needsUpdate。
        if !preparedForOpen { prepareStatusMenu() }
        tracking = true
    }
    func menuDidClose(_ menu: NSMenu) {
        tracking = false
        preparedForOpen = false
    }

    private func prepareStatusMenu() {
        prepareRetype()
        rebuild()
        preparedForOpen = true
    }

    @objc private func openStatusMenu() {
        guard !tracking, let button = statusItem.button else { return }
        // 在进入菜单跟踪前，冻结外部编辑器的窗口、焦点和选区。
        prepareStatusMenu()
        tracking = true
        defer { menuDidClose(menu) }
        menu.popUp(positioning: nil, at: NSPoint(x: button.bounds.minX, y: button.bounds.minY), in: button)
    }

    /// 供常驻小幽灵右键呼出完整菜单，与顶部菜单栏内容完全一致。
    func contextMenu() -> NSMenu {
        prepareRetype()
        let m = NSMenu()
        m.autoenablesItems = false
        let h = MenuHeader()
        h.status = state.status
        rebuild(into: m, headerView: h)
        return m
    }

    private func prepareRetype() {
        regularDestination = captureDestination()
        recoveryEditor = nil
        if let focus = regularDestination, focus.native == nil, recentEntries().contains(where: \.needsPasteRecovery),
           let editor = NativeTextDelivery.capture(target: focus.target, element: focus.element),
           editor.selectedText == nil {
            recoveryEditor = editor
        }
        retypeAction.prepare()
    }

    private func rebuild() {
        rebuild(into: menu, headerView: header)
    }

    private func rebuild(into targetMenu: NSMenu, headerView: MenuHeader) {
        targetMenu.removeAllItems()
        headerView.status = state.status
        headerView.hotkeys = hotkeys().map(Hotkey.keyLabel)
        let head = NSMenuItem()
        head.view = headerView
        targetMenu.addItem(head)
        targetMenu.addItem(.separator())

        // 最近识别：二级菜单列最近 5 条，点一下复制；最新一条直接摆在外面，点一下重新输入到当前输入框
        let entries = recentEntries()
        let recent = Array(entries.prefix(5))
        let sub = NSMenu()
        sub.autoenablesItems = false
        for e in recent {
            sub.addItem(recentLine(e.text, width: e.delivery.copyHint == nil ? 300 : 200,
                                   hint: e.delivery.copyHint, enabled: e.delivery != .waiting) { [copy] in copy(e.text) })
        }
        if recent.isEmpty {
            let none = NSMenuItem(title: "还没有记录", action: nil, keyEquivalent: "")
            none.isEnabled = false
            sub.addItem(none)
        }
        let recentItem = NSMenuItem(title: "最近识别", action: nil, keyEquivalent: "")
        recentItem.submenu = sub
        targetMenu.addItem(recentItem)
        if let id = Paster.recoveryID {
            let restore = item("找回上次输入前的剪贴板", "") {
                if !Paster.recover(id) { NSSound.beep() }
            }
            restore.toolTip = "用输入前的内容替换当前剪贴板。两分钟内可找回一次。"
            targetMenu.addItem(restore)
        }
        let recovery = entries.first { $0.id == preferredRecovery && $0.needsPasteRecovery }
            ?? entries.first(where: \.needsPasteRecovery)
        if let recovery {
            if regularDestination?.native != nil || recoveryEditor != nil {
                targetMenu.addItem(retypeLine(recovery, hint: "重新输入未发送结果", editor: recoveryEditor))
            }
            targetMenu.addItem(recentLine(recovery.text, width: 200, hint: "复制未发送结果") { [copy] in copy(recovery.text) })
        }
        if let last = recent.first, last.id != recovery?.id {
            if regularDestination?.native != nil && last.delivery.canRetype {
                targetMenu.addItem(retypeLine(last, hint: "重新输入"))
            } else {
                targetMenu.addItem(recentLine(last.text, width: 200, hint: last.delivery.copyHint ?? "复制本句", enabled: last.delivery != .waiting) { [copy] in copy(last.text) })
            }
        }
        targetMenu.addItem(.separator())

        switch state.status {
        case .offline:
            targetMenu.addItem(item("重新连接", "") { [weak self] in self?.onReconnect?() })
        case .noLocalNetwork:
            targetMenu.addItem(item("打开本地网络权限…", "") { [weak self] in self?.onLocalNetwork?() })
            targetMenu.addItem(item("重新连接", "") { [weak self] in self?.onReconnect?() })
        case .needsAccess:
            targetMenu.addItem(item("打开辅助功能权限…", "") { [weak self] in self?.onAccess?() })
        default:
            break
        }
        let pause = item("暂停语音输入", "") { [weak self] in self?.onPause?() }
        pause.state = state.status == .paused ? .on : .off
        targetMenu.addItem(pause)
        // 和 Agent 迭代一轮：达到节奏时高亮提醒，点一下直接复制提示词
        let tune = item("和 Agent 迭代一轮…", "") { [weak self] in self?.onTune?() }
        if let badge = tuningHint() {
            let color: NSColor = badge.due
                ? UI.dynamic(light: NSColor(hex: 0x1A73E8), dark: NSColor(hex: 0x669DF6))
                : .tertiaryLabelColor
            hint(tune, badge.text, at: 268, color: color, bold: badge.due)
        }
        tune.toolTip = "复制一段提示词粘给你的 Agent：它会读本机改字记录、词库和配置，帮你一起迭代输入法"
        targetMenu.addItem(tune)
        targetMenu.addItem(item("设置…", ",") { [weak self] in self?.onSettings?() })
        targetMenu.addItem(.separator())
        let quit = NSMenuItem(title: "退出", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        targetMenu.addItem(quit)
    }

    private func item(_ title: String, _ key: String, _ f: @escaping () -> Void) -> NSMenuItem {
        let m = ClosureMenuItem(title: title, action: #selector(ClosureMenuItem.run), keyEquivalent: key)
        m.target = m
        m.f = f
        return m
    }

    private func retypeLine(_ entry: HistoryEntry, hint: String, editor: NativeTextDelivery? = nil) -> NSMenuItem {
        let beforeMenu = regularDestination
        return recentLine(entry.text, width: 200, hint: hint) { [weak self] in
            guard let self else { return }
            // 菜单自己的点击和键盘选择已结束。从这里起，新的操作须使重输失效。
            let destination = self.anchorForRetype(beforeMenu)
            let current = self.retypeIsCurrent?(entry) ?? { true }
            self.retypeAction.send(entry.text, regular: { [weak self] _ in
                if current() {
                    let valid: RetypeAction.Valid? = editor.map { snapshot in { snapshot.insertionUnchanged() } }
                    self?.onRetype?(entry, valid, destination)
                }
            }, remote: { [weak self] _, valid in
                if current() { self?.onRetype?(entry, valid, nil) }
            }, cancelled: { [weak self] in
                if current() { self?.onRetypeCancelled?(entry) }
            })
        }
    }

    /// 「“提个 bug，我一说 ClawChat，它就…”      重新输入」
    private func recentLine(_ text: String, width: CGFloat, hint: String? = nil, enabled: Bool = true, _ f: @escaping () -> Void) -> NSMenuItem {
        let font = NSFont.menuFont(ofSize: 0)
        var shown = text.replacingOccurrences(of: "\n", with: " ")
        let fits = { (s: String) in ("“\(s)”" as NSString).size(withAttributes: [.font: font]).width <= width }
        if !fits(shown) {
            while !shown.isEmpty, !fits(shown + "…") { shown.removeLast() }
            shown += "…"
        }
        let m = item("“\(shown)”", "", f)
        m.toolTip = text
        m.isEnabled = enabled
        if let hint {
            self.hint(m, hint, at: 300)
            m.setAccessibilityLabel(hint + "，" + shown)
        }
        return m
    }

    /// 标题右边靠右放一段提示小字
    private func hint(_ m: NSMenuItem, _ hint: String, at x: CGFloat, color: NSColor = .tertiaryLabelColor, bold: Bool = false) {
        let ps = NSMutableParagraphStyle()
        ps.tabStops = [NSTextTab(textAlignment: .right, location: x)]
        let s = NSMutableAttributedString(string: m.title, attributes: [.font: NSFont.menuFont(ofSize: 0), .paragraphStyle: ps])
        let font = bold ? NSFont.systemFont(ofSize: 11.5, weight: .medium) : NSFont.menuFont(ofSize: 12)
        s.append(NSAttributedString(string: "\t" + hint, attributes: [
            .font: font, .foregroundColor: color, .paragraphStyle: ps,
        ]))
        m.attributedTitle = s
    }

    /// 截图用：把菜单点开
    func popUp() { statusItem.button?.performClick(nil) }
}

private final class ClosureMenuItem: NSMenuItem {
    var f: (() -> Void)?
    @objc func run() { f?() }
}

/// 菜单第一行：连接状态 + 当前快捷键（设了两个就都列出来）
private final class MenuHeader: NSView {
    var status = MenuBar.Status.offline { didSet { needsDisplay = true } }
    var hotkeys: [String] = [] { didSet { needsDisplay = true } }

    init() { super.init(frame: NSRect(x: 0, y: 0, width: 284, height: 52)) }
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    override func draw(_ dirty: NSRect) {
        let (color, title): (NSColor, String) = {
            switch status {
            case .ready: return (UI.green, "已连接 ITX")
            case .offline: return (UI.orange, "连不上 ITX · 正在重试")
            case .noLocalNetwork: return (UI.orange, "连不上 ITX · 本地网络没允许")
            case .needsAccess: return (UI.orange, "需要打开辅助功能权限")
            case .paused: return (.tertiaryLabelColor, "已暂停语音输入")
            }
        }()
        let x: CGFloat = 14
        color.setFill()
        NSBezierPath(ovalIn: NSRect(x: x, y: 12.5, width: 7, height: 7)).fill()
        let bold: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 13, weight: .semibold), .foregroundColor: NSColor.labelColor]
        (title as NSString).draw(at: NSPoint(x: x + 15, y: 7), withAttributes: bold)

        let small: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 12), .foregroundColor: NSColor.secondaryLabelColor]
        let line = NSMutableAttributedString(string: "按住 ", attributes: small)
        for (i, hotkey) in hotkeys.enumerated() {
            if i > 0 { line.append(NSAttributedString(string: " 或 ", attributes: small)) }
            line.append(NSAttributedString(string: hotkey, attributes: [
                .font: NSFont.systemFont(ofSize: 12, weight: .medium),
                .foregroundColor: NSColor.labelColor,
            ]))
        }
        line.append(NSAttributedString(string: " 说话", attributes: small))
        line.draw(at: NSPoint(x: x + 15, y: 28))
    }
}
