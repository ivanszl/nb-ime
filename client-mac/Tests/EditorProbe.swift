// 以 -D NBIME_EDITOR_CHECK 构建后，使用 --check-empty-editor codex|clawchat|clawchat-menu|clawchat-undo。
// 只操作本次新建的 Codex 工作窗口或 ClawChat 测试版的「添加截图指令」空表单。
import Cocoa
import Carbon.HIToolbox

enum EditorProbe {
    // The production controller anchors across Flutter fields that reuse one AX responder.
    // No recording or replay keys are assigned in the field-check process.
    private static let navigationTap = Hotkey(codes: [])

    private static let sample = "春风 NB 文字校验 Monday ABCDEF\n第二行山水"
    private static let newWindowTitles = ["New Window", "新建窗口", "新增視窗"]

    private static func attribute(_ element: AXUIElement, _ key: String) -> CFTypeRef? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, key as CFString, &value) == .success ? value : nil
    }

    private static func node(_ element: AXUIElement, _ key: String) -> AXUIElement? {
        guard let value = attribute(element, key), CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }

    private static func children(_ element: AXUIElement) -> [AXUIElement] {
        attribute(element, kAXChildrenAttribute) as? [AXUIElement] ?? []
    }

    private static func characterCount(_ element: AXUIElement) -> Int? {
        (attribute(element, kAXNumberOfCharactersAttribute) as? NSNumber)?.intValue
    }

    private static func frame(_ element: AXUIElement) -> CGRect? {
        guard let position = attribute(element, kAXPositionAttribute), let size = attribute(element, kAXSizeAttribute),
              CFGetTypeID(position) == AXValueGetTypeID(), CFGetTypeID(size) == AXValueGetTypeID() else { return nil }
        var origin = CGPoint.zero, extent = CGSize.zero
        guard AXValueGetValue(position as! AXValue, .cgPoint, &origin),
              AXValueGetValue(size as! AXValue, .cgSize, &extent) else { return nil }
        return CGRect(origin: origin, size: extent)
    }

    private static func wait(_ seconds: Double) {
        RunLoop.current.run(until: Date().addingTimeInterval(seconds))
    }

    private static func descendants(_ window: AXUIElement, roleMatches: (String) -> Bool) -> [AXUIElement] {
        var stack = [window], visited = Set<CFHashCode>(), matches = [AXUIElement]()
        while let element = stack.popLast(), visited.count < 1800 {
            guard visited.insert(CFHash(element)).inserted else { continue }
            let role = EditWatcher.role(element)
            if roleMatches(role) { matches.append(element) }
            if !["AXTextArea", "AXTextField", "AXStaticText", "AXLink", "AXImage", "AXButton", "AXMenu"].contains(role) {
                stack.append(contentsOf: children(element))
            }
        }
        return matches
    }

    private static func isTextRole(_ role: String) -> Bool {
        role == kAXTextAreaRole || role == kAXTextFieldRole
    }

    private static func isComposer(_ element: AXUIElement) -> Bool {
        NativeTextDelivery.isWebComposer(classes: attribute(element, "AXDOMClassList") as? [String] ?? [],
                                         identifier: attribute(element, "AXDOMIdentifier") as? String)
    }

    private static func menuAction(_ app: AXUIElement, titles: [String]) -> Bool {
        guard let bar = node(app, kAXMenuBarAttribute) else { return false }
        // 只看原生应用、文件和编辑等前几项的直属命令，跳过最近项目子菜单及窗口列表。
        let commands = children(bar).prefix(4).flatMap { children($0).flatMap(children) }
        guard let item = commands.first(where: {
            EditWatcher.role($0) == "AXMenuItem" && children($0).isEmpty &&
                titles.contains(attribute($0, kAXTitleAttribute) as? String ?? "") &&
                attribute($0, kAXEnabledAttribute) as? Bool == true
        }) else { return false }
        return AXUIElementPerformAction(item, kAXPressAction as CFString) == .success
    }

    private static func pressButton(_ titles: [String], in window: AXUIElement) -> Bool {
        let buttons = descendants(window) { $0 == kAXButtonRole }
        guard let button = buttons.first(where: { button in
            [kAXTitleAttribute, kAXDescriptionAttribute, kAXHelpAttribute].contains {
                titles.contains(attribute(button, $0) as? String ?? "")
            }
        }) else { return false }
        var ancestor: AXUIElement? = button
        for _ in 0..<3 {
            guard let current = ancestor, !CFEqual(current, window) else { break }
            var actions: CFArray?
            AXUIElementCopyActionNames(current, &actions)
            if (actions as? [String])?.contains(kAXPressAction) == true {
                return AXUIElementPerformAction(current, kAXPressAction as CFString) == .success
            }
            ancestor = node(current, kAXParentAttribute)
        }
        return false
    }

    private static func front(_ app: NSRunningApplication, ax: AXUIElement, window: AXUIElement) -> Bool {
        NSWorkspace.shared.frontmostApplication == app && !IsSecureEventInputEnabled() &&
            node(ax, kAXFocusedWindowAttribute).map { CFEqual($0, window) } == true
    }

    private static func openForm(_ app: NSRunningApplication, ax: AXUIElement) -> Bool {
        guard menuAction(ax, titles: ["工具箱", "Toolbox", "工具箱…", "Toolbox…"]) else { return false }
        wait(0.65)
        for labels in [["截图", "Screenshot", "截圖"], ["添加截图指令", "Add screenshot action", "新增截圖指令"]] {
            guard let window = node(ax, kAXFocusedWindowAttribute), front(app, ax: ax, window: window),
                  pressButton(labels, in: window) else { return false }
            wait(0.5)
        }
        return true
    }

    private static func focus(_ field: AXUIElement, in app: NSRunningApplication, ax: AXUIElement, window: AXUIElement) -> Bool {
        guard front(app, ax: ax, window: window), node(field, kAXWindowAttribute).map({ CFEqual($0, window) }) == true else { return false }
        if app.bundleIdentifier == "com.openai.codex" {
            _ = AXUIElementSetAttributeValue(field, kAXFocusedAttribute as CFString, kCFBooleanTrue)
            wait(0.18)
            if node(ax, kAXFocusedUIElementAttribute).map({ CFEqual($0, field) }) == true { return true }
        }
        // Flutter 对 AX 命中测试只返回窗口。点击本次表单上已识别输入框的中心，拒绝其他窗口或按钮。
        guard let bounds = frame(field), bounds.width > 8, bounds.height > 4 else { return false }
        let point = CGPoint(x: bounds.midX, y: bounds.midY)
        var hit: AXUIElement?, owner: pid_t = 0
        guard AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(point.x), Float(point.y), &hit) == .success,
              let hit, AXUIElementGetPid(hit, &owner) == .success, owner == app.processIdentifier,
              CFEqual(hit, window) || CFEqual(hit, field) else { return false }
        for type: CGEventType in [.mouseMoved, .leftMouseDown, .leftMouseUp] {
            guard front(app, ax: ax, window: window),
                  let event = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: point, mouseButton: .left) else { return false }
            event.setIntegerValueField(.mouseEventClickState, value: 1)
            event.post(tap: .cghidEventTap)
            wait(0.05)
        }
        wait(0.25)
        return front(app, ax: ax, window: window)
    }

    private static func key(_ code: Int, flags: CGEventFlags = [], to app: NSRunningApplication, physical: Bool = false) -> Bool {
        guard NSWorkspace.shared.frontmostApplication == app, !IsSecureEventInputEnabled(),
              let source = CGEventSource(stateID: .privateState) else { return false }
        let withCommand = physical && flags == .maskCommand
        var keys: [(Int, Bool, CGEventFlags)] = [(code, true, flags), (code, false, flags)]
        if withCommand {
            keys.insert((kVK_Command, true, .maskCommand), at: 0)
            keys.append((kVK_Command, false, []))
        }
        if physical && !CGEventSource.flagsState(.hidSystemState).intersection([.maskCommand, .maskShift, .maskControl, .maskAlternate]).isEmpty { return false }
        for (key, down, modifiers) in keys {
            guard let event = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(key), keyDown: down) else { return false }
            if key == kVK_Command { event.type = .flagsChanged }
            event.flags = modifiers
            if physical { event.post(tap: .cghidEventTap) } else { event.postToPid(app.processIdentifier) }
        }
        return true
    }

    private static func closeWindow(_ window: AXUIElement, app: NSRunningApplication, ax: AXUIElement) {
        guard front(app, ax: ax, window: window), let button = node(window, kAXCloseButtonAttribute) else { return }
        _ = AXUIElementPerformAction(button, kAXPressAction as CFString)
        wait(0.25)
    }

    static func run(_ mode: String) -> Int32 {
        let codex = mode == "codex", menuOnly = mode == "clawchat-menu", baseline = mode == "clawchat-undo"
        guard AXIsProcessTrusted(), !IsSecureEventInputEnabled(), codex || menuOnly || baseline || mode == "clawchat" else { return 3 }
        let original = NSWorkspace.shared.frontmostApplication
        let bundle = codex ? "com.openai.codex" : "com.newbaselab.clawchattest"
        guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundle).first, app.activate() else { return 3 }
        defer { if NSWorkspace.shared.frontmostApplication == app, original != app { _ = original?.activate() } }
        let ax = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(ax, 0.4)
        wait(0.35)
        NativeTextDelivery.prepareAccessibility(for: PasteTarget(app))
        wait(0.25)
        guard let oldWindows = attribute(ax, kAXWindowsAttribute) as? [AXUIElement] else { return 3 }
        guard codex ? menuAction(ax, titles: newWindowTitles) : openForm(app, ax: ax) else { return 3 }
        wait(codex ? 2.5 : 0.5)
        guard let window = node(ax, kAXFocusedWindowAttribute), front(app, ax: ax, window: window) else { return 3 }
        guard !codex || !oldWindows.contains(where: { CFEqual($0, window) }) else { return 3 }
        defer { if codex { closeWindow(window, app: app, ax: ax) } }
        if codex {
            guard NSWorkspace.shared.open(URL(string: "codex://threads/new?mode=work")!) else { return 3 }
            wait(1.5)
            guard front(app, ax: ax, window: window) else { return 3 }
        }

        let fields = descendants(window, roleMatches: isTextRole)
        let model: AXUIElement, neighbor: AXUIElement?
        if codex {
            let editors = fields.filter(isComposer)
            guard editors.count == 1 else { return 3 }
            model = editors[0]
            neighbor = nil
        } else {
            guard fields.count == 2, fields.allSatisfy({ characterCount($0) == 0 }) else { return 3 }
            let ordered = fields.compactMap { element in frame(element).map { (element, $0) } }.sorted { $0.1.minY < $1.1.minY }
            guard ordered.count == 2, ordered[0].1.maxY <= ordered[1].1.minY else { return 3 }
            neighbor = ordered[0].0    // 新表单上方的「名称」
            model = ordered[1].0       // 下方四行的「附言」
        }

        func formIsOpen() -> Bool {
            guard let neighbor, front(app, ax: ax, window: window) else { return false }
            let current = descendants(window, roleMatches: isTextRole)
            return current.contains { CFEqual($0, model) } && current.contains { CFEqual($0, neighbor) }
        }
        defer {
            if formIsOpen() {
                _ = key(kVK_Escape, to: app)
                wait(0.3)
                print("fixture=form_closed closed=\(!formIsOpen())")
            }
        }
        func focusField(_ visible: AXUIElement) -> AXUIElement? {
            guard focus(visible, in: app, ax: ax, window: window),
                  let active = node(ax, kAXFocusedUIElementAttribute), isTextRole(EditWatcher.role(active)),
                  !EditWatcher.isSecure(active), !codex || CFEqual(active, visible) else { return nil }
            return active
        }
        guard var editor = focusField(model) else { return 3 }
        func focused() -> Bool {
            front(app, ax: ax, window: window) && node(ax, kAXFocusedUIElementAttribute).map { CFEqual($0, editor) } == true
        }
        func matches(_ expected: String) -> Bool {
            guard front(app, ax: ax, window: window), let count = characterCount(model) else { return false }
            let length = expected.utf16.count
            // Codex 会把新建空段落末尾的 <br> 显示为一个 LF。只读取本次新窗口/新表单中长度符合的字段。
            guard count == length || (codex && count == length + 1) else { return false }
            let value = attribute(model, kAXValueAttribute) as? String
            return value == expected || (codex && value == expected + "\n")
        }
        guard focused(), matches("") else { print("editor_check=not_blank"); return 3 }
        let changeCount = NSPasteboard.general.changeCount
        func boardUnchanged() -> Bool { NSPasteboard.general.changeCount == changeCount }
        if baseline {
            guard key(kVK_ANSI_B, to: app, physical: true) else { return 3 }
            wait(1)
            guard matches("b"), formIsOpen(), key(kVK_ANSI_Z, flags: .maskCommand, to: app, physical: true) else { return 3 }
            wait(0.7)
            print("fixture=ordinary_key typed=true undo=\(matches("")) board_unchanged=\(boardUnchanged())")
            return boardUnchanged() ? 0 : 1
        }

        func insert(_ target: PasteFocus?, phase: String, valid: () -> Bool) -> Bool {
            guard focused(), matches(""), let target, target.element.map({ CFEqual($0, editor) }) == true else { return false }
            var statuses = [PasteStatus]()
            PasteDelivery().paste(sample, destination: target, validating: { focused() && target.matchesCurrent() && valid() },
                                  report: { statuses.append($0) })
            wait(0.35)
            let exact = matches(sample)
            let confirmed = statuses == [.posted, .observed]
            let postedOnce = confirmed || statuses == [.posted]
            print("phase=\(phase) posted_once=\(postedOnce) observed=\(confirmed) exact=\(exact) board_unchanged=\(boardUnchanged())")
            guard exact, postedOnce, boardUnchanged(), !codex || confirmed else { return false }
            if let neighbor {
                // 可见 Flutter 编辑模型和活动的系统 field editor 是两棵树。切回后再核对整句。
                guard focusField(neighbor) != nil, let current = focusField(model) else { return false }
                editor = current
                let persisted = matches(sample)
                print("phase=\(phase) after_refocus_exact=\(persisted)")
                guard persisted else { return false }
            }
            wait(0.8)
            guard focused(), matches(sample) else { return false }
            let requested = menuAction(ax, titles: ["撤销", "復原", "Undo", "Undo Typing"]) || key(kVK_ANSI_Z, flags: .maskCommand, to: app)
            wait(0.45)
            var undone = matches("")
            if !codex && !undone && matches(sample) && formIsOpen() {
                guard key(kVK_ANSI_Z, flags: .maskCommand, to: app, physical: true) else { return false }
                wait(0.7)
                undone = matches("")
            }
            print("phase=\(phase) undo=\(undone)")
            return boardUnchanged() && (!codex || (requested && undone))
        }

        if !menuOnly && !insert(PasteFocus.capture(app: app), phase: "initial", valid: { true }) { return 1 }
        if codex || menuOnly {
            guard let active = focusField(model) else { return 1 }
            editor = active
            let entry = HistoryEntry(text: sample, date: Date(), seconds: 0, app: mode, delivery: .notSent)
            let menu = MenuBar(recentEntries: { [entry] }, hotkeys: { [] }, editedCount: { 0 }, copy: { _ in })
            var ok = false
            menu.onRetype = { _, valid, destination in ok = insert(destination, phase: "menu", valid: { valid?() ?? true }) }
            let popup = menu.contextMenu()
            guard let item = popup.items.first(where: { $0.attributedTitle?.string.contains("重新输入未发送结果") == true }) else { return 1 }
            popup.performActionForItem(at: popup.index(of: item))
            wait(1.8)
            guard ok else { return 1 }
        }

        guard let active = focusField(model) else { return 1 }
        editor = active
        guard navigationTap.install(), var originalFocus = PasteFocus.capture(app: app) else { return 1 }
        originalFocus.stillAtEditor = navigationTap.unchangedInput()
        guard originalFocus.matchesCurrent() else { return 1 }
        var otherWindow: AXUIElement?
        defer { if let otherWindow { closeWindow(otherWindow, app: app, ax: ax) } }
        if let neighbor {
            guard focusField(neighbor) != nil, formIsOpen() else { return 1 }
        } else {
            guard menuAction(ax, titles: newWindowTitles) else { return 1 }
            wait(1.6)
            guard let other = node(ax, kAXFocusedWindowAttribute), !CFEqual(other, window),
                  !oldWindows.contains(where: { CFEqual($0, other) }) else { return 1 }
            otherWindow = other
        }
        var statuses = [PasteStatus]()
        guard !originalFocus.matchesCurrent() else { print("fixture=focus_unchanged"); return 1 }
        PasteDelivery().paste(sample, destination: originalFocus, validating: { originalFocus.matchesCurrent() },
                              report: { statuses.append($0) })
        let blocked = statuses == [.targetChanged] && boardUnchanged()
        print("phase=focus_change refused_before_write=\(blocked)")
        return blocked ? 0 : 1
    }
}
