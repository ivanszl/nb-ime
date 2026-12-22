// 将听写插入最初的选区，按宿主选择一次投递方式。
import Cocoa
import Carbon.HIToolbox

struct NativeTextDelivery: NativeTextDestination {
    enum Result { case notSent, unsupported, unconfirmed, contentConfirmed, confirmed }

    struct State {
        let value: String
        let selection: NSRange
        let multiline: Bool

        init?(value: String, selection: NSRange, multiline: Bool = true) {
            // AX 的下标是 UTF-16。拒绝越界或切断组合字符的选区。
            let characters = value as NSString
            func boundary(_ index: Int) -> Bool {
                index == characters.length || characters.rangeOfComposedCharacterSequence(at: index).location == index
            }
            guard characters.length <= 32_768, selection.location >= 0, selection.length >= 0,
                  selection.location <= characters.length,
                  selection.length <= characters.length - selection.location,
                  boundary(selection.location), boundary(NSMaxRange(selection)) else { return nil }
            self.value = value
            self.selection = selection
            self.multiline = multiline
        }

        func matches(_ other: State?) -> Bool {
            guard let other else { return false }
            return multiline == other.multiline && selection == other.selection && value.utf16.elementsEqual(other.value.utf16)
        }
    }

    struct Identity: Equatable {
        let pid: pid_t
        let window: AXUIElement
        let element: AXUIElement

        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.pid == rhs.pid && CFEqual(lhs.window, rhs.window) && CFEqual(lhs.element, rhs.element)
        }
    }

    private var initial: State
    private let identity: Identity?
    private let read: () -> State?
    private let replaceSelection: (String) -> Void
    private let isFocused: () -> Bool
    private let typeText: ((String) -> Bool)?
    private let permitsTextLineBreaks: Bool
    private let webEmptyLine: Bool

    func isCurrentFocus() -> Bool { isFocused() }

    var selectedText: String? {
        guard initial.selection.length > 0 else { return nil }
        return (initial.value as NSString).substring(with: initial.selection)
    }

    // 仅为短选区消歧。从热键按下时的同一快照截取，不扩大 AX 读取范围。
    var selectionContext: (before: String, after: String) {
        guard let selectedText, selectedText.count <= 24,
              let range = Range(initial.selection, in: initial.value) else { return ("", "") }
        func boundary(_ c: Character) -> Bool { c.isNewline || "。！？!?；;.".contains(c) }
        let left = initial.value[..<range.lowerBound].suffix(20).reversed().prefix { !boundary($0) }
        let right = initial.value[range.upperBound...].prefix(20).prefix { !boundary($0) }
        return (selectedText.first.map(boundary) == true ? "" : String(left.reversed()),
                selectedText.last.map(boundary) == true ? "" : String(right))
    }

    func insertionUnchanged() -> Bool {
        initial.selection.length == 0 && isFocused() && initial.matches(read())
    }

    func selectionUnchanged() -> Bool {
        initial.selection.length > 0 && isFocused() && initial.matches(read())
    }

    func acceptsEdit(_ text: String) -> Bool {
        guard initial.selection.length > 0,
              Self.isTextPayload(text, allowsLineBreaks: initial.multiline && permitsTextLineBreaks) else { return false }
        let expected = (initial.value as NSString).replacingCharacters(in: initial.selection, with: text)
        return State(value: expected, selection: NSRange(location: initial.selection.location + text.utf16.count, length: 0),
                     multiline: initial.multiline) != nil
    }

    func containsEdit(_ text: String) -> Bool {
        guard isFocused(), let current = read() else { return false }
        let expected = (initial.value as NSString).replacingCharacters(in: initial.selection, with: text)
        return expected.utf16.elementsEqual(current.value.utf16)
    }

    var textBeforeSelection: String {
        guard initial.selection.length == 0 else { return "" }
        return (initial.value as NSString).substring(to: initial.selection.location)
    }

    init?(identity: Identity? = nil, read: @escaping () -> State?, isFocused: @escaping () -> Bool = { true },
          typeText: ((String) -> Bool)? = nil, permitsTextLineBreaks: Bool = true, webEmptyLine: Bool = false,
          replaceSelection: @escaping (String) -> Void) {
        guard let initial = read() else { return nil }
        self.identity = identity
        self.initial = initial
        self.read = read
        self.isFocused = isFocused
        self.replaceSelection = replaceSelection
        self.typeText = typeText
        self.permitsTextLineBreaks = permitsTextLineBreaks
        self.webEmptyLine = webEmptyLine
    }

    static func prepareAccessibility(for target: PasteTarget) {
        guard let host = target.editorHost else { return }
        let app = AXUIElementCreateApplication(target.pid)
        AXUIElementSetMessagingTimeout(app, 0.15)
        let key = host == "codex" ? "AXManualAccessibility" : "AXEnhancedUserInterface"
        _ = AXUIElementSetAttributeValue(app, key as CFString, kCFBooleanTrue)
    }

    static func capture(target: PasteTarget, element: AXUIElement?) -> Self? {
        guard !target.isRustDesk, !IsSecureEventInputEnabled(), let element,
              NSWorkspace.shared.frontmostApplication?.processIdentifier == target.pid else { return nil }
        var pid: pid_t = 0
        guard AXUIElementGetPid(element, &pid) == .success, pid == target.pid else { return nil }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.15)
        AXUIElementSetMessagingTimeout(element, 0.15)
        guard let window = node(element, kAXWindowAttribute) else { return nil }
        let host = target.editorHost
        // 终端即使收到纯文字负载也可把 LF 当作执行。Codex 的多行输入只在
        // 网页暴露了对话编辑器自身的 DOM 标识时开放，不由通用 AXTextArea 推断。
        var permitsTextLineBreaks = true
        if host == "codex" {
            var classes: CFTypeRef?, identifier: CFTypeRef?
            _ = AXUIElementCopyAttributeValue(element, "AXDOMClassList" as CFString, &classes)
            _ = AXUIElementCopyAttributeValue(element, "AXDOMIdentifier" as CFString, &identifier)
            let names = classes as? [String] ?? []
            if names.contains(where: { $0.lowercased().contains("xterm") }) { return nil }
            permitsTextLineBreaks = isWebComposer(classes: names, identifier: identifier as? String)
        } else if host == "clawchat" {
            // ClawChat 的原生多行 field editor 与应用内可嵌入的网页属于不同焦点树。
            // 只有从原生文本域追溯到捕获窗口才允许 LF 作为文本输入。
            permitsTextLineBreaks = isClawChatFieldEditor(element, window: window)
        }
        func anchored() -> Bool {
            guard !IsSecureEventInputEnabled(), NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
                  let current = node(app, kAXFocusedUIElementAttribute), CFEqual(current, element),
                  let currentWindow = node(app, kAXFocusedWindowAttribute), CFEqual(window, currentWindow),
                  let owner = node(element, kAXWindowAttribute), CFEqual(window, owner) else { return false }
            return true
        }
        // 捕获菜单打开前的焦点时，系统焦点可能暂属菜单；读取原应用自己的焦点。
        // send 的 valid 在写入前另行核对当前系统焦点与前台应用。
        return Self(identity: Identity(pid: pid, window: window, element: element), read: {
            guard anchored() else { return nil }
            return state(of: element, textEvents: host != nil,
                         fieldEditorAcceptsTextLines: host == "clawchat" && permitsTextLineBreaks)
        }, isFocused: {
            guard anchored(), let current = EditWatcher.focused() else { return false }
            return systemFocus(current, belongsTo: element, window: window, editorHost: host != nil)
        }, typeText: host == nil ? nil : { postText($0, to: pid) },
           permitsTextLineBreaks: permitsTextLineBreaks, webEmptyLine: host == "codex" && permitsTextLineBreaks,
           replaceSelection: { text in
            // 即使 IPC 超时也可能已修改。只可读回确认，不能重试或再降级一次。
            _ = AXUIElementSetAttributeValue(element, kAXSelectedTextAttribute as CFString, text as CFString)
        })
    }

    func send(_ text: String, valid: () -> Bool, attempted: () -> Void,
              confirmed: (String, Int) -> Void) -> Result {
        guard !text.isEmpty else { return .notSent }
        guard initial.multiline || !text.contains(where: \.isNewline) else { return .unsupported }
        let expectedValue = (initial.value as NSString).replacingCharacters(in: initial.selection, with: text)
        let caret = initial.selection.location + text.utf16.count
        guard let expected = State(value: expectedValue, selection: NSRange(location: caret, length: 0),
                                   multiline: initial.multiline) else { return .unsupported }
        if typeText != nil, !Self.isTextPayload(text, allowsLineBreaks: permitsTextLineBreaks) { return .unsupported }
        guard valid(), initial.matches(read()), isFocused() else { return .notSent }
        if let typeText {
            // 整句作为一个文字事务交给原进程。宿主忽略或截短时只报告结果未知，
            // 不把剩余部分补写到可能已经切换的输入框，也不走第二种投递方式。
            guard typeText(text) else { return .notSent }
            attempted()
            // Codex 的空白网页编辑器向 AX 暴露单一 LF，写入后该空段可能消失。
            // 写前仍比较原始值；只在这一种原点接受精确的第二个回读值和同一光标。
            let emptyWebValue = webEmptyLine && initial.value == "\n" && initial.selection == NSRange(location: 0, length: 0)
                ? State(value: text, selection: expected.selection, multiline: initial.multiline) : nil
            guard let actual = observed(expected, alternate: emptyWebValue, from: initial) else { return .unconfirmed }
            guard actual.selection == expected.selection else { return .contentConfirmed }
            confirmed(actual.value, actual.selection.location)
            return .confirmed
        }
        replaceSelection(text)
        attempted()
        // valid 可包含「前句仍在原选区」；成功编辑恰好会改变这个写前条件。
        guard isFocused(), expected.matches(read()) else { return .unconfirmed }
        confirmed(expectedValue, caret)
        return .confirmed
    }

    private func observed(_ after: State, alternate: State?, from before: State) -> State? {
        // Chromium/Flutter 在下一轮事件循环更新输入模型。只等回读，不再次发键。
        let deadline = ProcessInfo.processInfo.systemUptime + 0.18
        while true {
            guard isFocused(), let current = read() else { return nil }
            if after.matches(current) || alternate?.matches(current) == true { return current }
            let unchanged = before.value.utf16.elementsEqual(current.value.utf16)
            let exactValue = after.value.utf16.elementsEqual(current.value.utf16) ||
                alternate?.value.utf16.elementsEqual(current.value.utf16) == true
            guard unchanged || exactValue else { return nil }
            // 整个正文已准确变成预期，光标可能迟到或在另一个合法位置。
            // 只让精确光标参与连续听写，原文原本就相同也不能据此认领一次写入。
            if ProcessInfo.processInfo.systemUptime >= deadline {
                return exactValue && !unchanged ? current : nil
            }
            Thread.sleep(forTimeInterval: 0.008)
        }
    }

    static func isWebComposer(classes: [String], identifier: String?) -> Bool {
        if ["prompt-textarea", "chat-input", "message-input", "composer-input"].contains(identifier ?? "") { return true }
        return !Set(classes).isDisjoint(with: ["ProseMirror", "tiptap", "chat-input", "composer-input"])
    }

    private static func isClawChatFieldEditor(_ element: AXUIElement, window: AXUIElement) -> Bool {
        // Flutter 的对话框与搜索框都用直接挂在窗口下的 NSTextField 暴露焦点，
        // 前者在 Dart 中支持多行。整段走 insertText；单行格式化若去掉换行，只能记为待核对。
        let role = EditWatcher.role(element)
        if role == kAXTextFieldRole {
            return node(element, kAXParentAttribute).map { CFEqual($0, window) } == true
        }
        guard role == kAXTextAreaRole else { return false }
        var current = node(element, kAXParentAttribute)
        for _ in 0..<24 {
            guard let ancestor = current else { return false }
            if CFEqual(ancestor, window) { return true }
            let role = EditWatcher.role(ancestor)
            if role == "AXWebArea" || role == "AXTerminal" || role == "?" { return false }
            current = node(ancestor, kAXParentAttribute)
        }
        return false
    }

    static func isTextPayload(_ text: String, allowsLineBreaks: Bool) -> Bool {
        // 只允许含普通正文的文字负载。单独的换行、制表、Esc、AppKit 私用
        // 功能键字符等都可能被输入系统解释为命令。
        !text.isEmpty && !text.allSatisfy(\.isNewline) && text.unicodeScalars.allSatisfy {
            if $0.properties.generalCategory == .control { return allowsLineBreaks && $0 == "\n" }
            if CharacterSet.newlines.contains($0) { return allowsLineBreaks }
            return !(0xF700...0xF8FF).contains($0.value)
        }
    }

    private static func postText(_ text: String, to pid: pid_t) -> Bool {
        guard let (down, up) = textKeyEvents(for: text) else { return false }
        down.postToPid(pid)
        up.postToPid(pid)
        return true
    }

    static func textKeyEvents(for text: String) -> (CGEvent, CGEvent)? {
        guard let source = CGEventSource(stateID: .privateState),
              let down = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_ANSI_A), keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_ANSI_A), keyDown: false) else { return nil }
        let units = Array(text.utf16)
        for event in [down, up] {
            event.flags = []
            // NBTX，Hotkey.process 放行本机文字输入事件。
            event.setIntegerValueField(.eventSourceUserData, value: 0x4E425458)
            event.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
        }
        return (down, up)
    }

    /// 两句在同一光标开始，第一句已经精确读回才允许第二句接在它后面。
    func following(_ predecessor: Self, confirmedValue: String, caret: Int) -> Self? {
        guard let identity, identity == predecessor.identity, initial.selection.length == 0,
              initial.matches(predecessor.initial),
              let expected = State(value: confirmedValue, selection: NSRange(location: caret, length: 0),
                                   multiline: initial.multiline),
              isFocused(), expected.matches(read()) else { return nil }
        var next = self
        next.initial = expected
        return next
    }

    static func systemFocus(_ current: AXUIElement, belongsTo element: AXUIElement,
                            window: AXUIElement, editorHost: Bool) -> Bool {
        if CFEqual(element, current) { return true }
        // 有的跨进程编辑器把输入叶子交给应用焦点，系统焦点只到其窗口或 WebArea。
        guard editorHost else { return false }
        if CFEqual(window, current) { return true }
        guard EditWatcher.role(current) == "AXWebArea" else { return false }
        var ancestor = node(element, kAXParentAttribute)
        for _ in 0..<24 {
            guard let parent = ancestor, !CFEqual(parent, window) else { break }
            if CFEqual(parent, current) { return true }
            ancestor = node(parent, kAXParentAttribute)
        }
        return false
    }

    static func node(_ element: AXUIElement, _ key: String) -> AXUIElement? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, key as CFString, &value) == .success,
              let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }

    private static func state(of element: AXUIElement, textEvents: Bool, fieldEditorAcceptsTextLines: Bool) -> State? {
        state(attribute: { key in
            var value: CFTypeRef?
            let error = AXUIElementCopyAttributeValue(element, key as CFString, &value)
            return (error, value)
        }, writable: {
            var settable = DarwinBoolean(false)
            for key in textEvents ? [kAXSelectedTextAttribute, kAXSelectedTextRangeAttribute, kAXValueAttribute] : [kAXSelectedTextAttribute] {
                if AXUIElementIsAttributeSettable(element, key as CFString, &settable) == .success && settable.boolValue { return true }
            }
            return false
        }, textEvents: textEvents, fieldEditorAcceptsTextLines: fieldEditorAcceptsTextLines)
    }

    // AppKit 的 NSTextView 没有 AXEnabled。可选属性未提供时仍要求选区文字可写；
    // 查询失败、明确禁用、保护字段或多个选区都不得读取正文。
    static func state(attribute: (String) -> (AXError, CFTypeRef?), writable: () -> Bool, textEvents: Bool = false,
                      fieldEditorAcceptsTextLines: Bool = false) -> State? {
        func optional(_ key: String, accepts: (CFTypeRef?) -> Bool) -> Bool {
            let (status, value) = attribute(key)
            switch status {
            case .attributeUnsupported, .noValue: return true
            case .success: return accepts(value)
            default: return false
            }
        }
        func required(_ key: String) -> CFTypeRef? {
            let (status, value) = attribute(key)
            return status == .success ? value : nil
        }
        func range(_ value: CFTypeRef?) -> NSRange? {
            guard let value, CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
            var r = CFRange()
            guard AXValueGetValue(value as! AXValue, .cfRange, &r), r.location >= 0, r.length >= 0 else { return nil }
            return NSRange(location: r.location, length: r.length)
        }

        guard let role = required(kAXRoleAttribute) as? String, role == kAXTextAreaRole || role == kAXTextFieldRole,
              optional(kAXSubroleAttribute, accepts: { ($0 as? String).map { $0 != kAXSecureTextFieldSubrole } == true }),
              optional("AXProtectedContent", accepts: { $0 as? Bool == false }),
              (!textEvents || optional("AXReadOnly", accepts: { $0 as? Bool == false })),
              optional(kAXEnabledAttribute, accepts: { $0 as? Bool == true }), writable() else { return nil }
        let (countStatus, countValue) = attribute(kAXNumberOfCharactersAttribute)
        let count = (countValue as? NSNumber)?.intValue
        guard (countStatus == .success && count.map { (0...32_768).contains($0) } == true) ||
              (textEvents && (countStatus == .attributeUnsupported || countStatus == .noValue)),
              let selection = range(required(kAXSelectedTextRangeAttribute)),
              optional(kAXSelectedTextRangesAttribute, accepts: { values in
                  guard let list = values as? [AnyObject], list.count == 1 else { return false }
                  return range(list[0]) == selection
              }), let value = required(kAXValueAttribute) as? String else { return nil }
        let multiline = role == kAXTextAreaRole || (textEvents && fieldEditorAcceptsTextLines)
        if textEvents, selection == NSRange(location: 0, length: 0), count == 0, !value.isEmpty,
           let placeholder = required(kAXPlaceholderValueAttribute) as? String, value == placeholder {
            return State(value: "", selection: selection, multiline: multiline)
        }
        guard count == nil || count == value.utf16.count else { return nil }
        return State(value: value, selection: selection, multiline: multiline)
    }
}
