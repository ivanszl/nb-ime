// 普通听写专用。只在发键前等焦点期间操作最初保存的窗口和输入框，不搜索替代控件。
import Cocoa
import Carbon.HIToolbox

final class FocusRecovery {
    private let original: PasteFocus
    private let usesAppFocus: Bool
    private let intent: Hotkey.FocusIntent
    private let app: NSRunningApplication
    private let application: AXUIElement
    private let window: AXUIElement
    private let field: AXUIElement
    private let before: NativeTextDelivery.State
    private let context: [String?]
    private var interrupted = false
    private var activated = false
    private var raised = false
    private var refocused = false
    private var restoredCaret = false
    private var reported = false

    init?(_ source: PasteFocus, intent: Hotkey.FocusIntent) {
        guard !source.target.isRustDesk, let app = NSRunningApplication(processIdentifier: source.target.pid),
              app.isActive, !IsSecureEventInputEnabled(), let system = source.element,
              source.stillAtEditor?() != false else { return nil }
        let application = AXUIElementCreateApplication(source.target.pid)
        AXUIElementSetMessagingTimeout(application, 0.08)
        let useLeaf = source.target.editorHost != nil && ["AXWindow", "AXWebArea"].contains(EditWatcher.role(system))
        guard let field = useLeaf ? NativeTextDelivery.node(application, kAXFocusedUIElementAttribute) : system,
              let window = NativeTextDelivery.node(field, kAXWindowAttribute),
              NativeTextDelivery.systemFocus(system, belongsTo: field, window: window, editorHost: useLeaf)
        else { return nil }
        for node in [field, window] { AXUIElementSetMessagingTimeout(node, 0.08) }
        guard let focused = NativeTextDelivery.node(application, kAXFocusedWindowAttribute), CFEqual(focused, window),
              let before = EditWatcher.readableState(field), before.selection.length == 0,
              let current = EditWatcher.focused(), CFEqual(system, current), app.isActive else { return nil }
        self.original = source
        usesAppFocus = useLeaf
        self.intent = intent
        self.app = app
        self.application = application
        self.field = field
        self.window = window
        self.before = before
        context = Self.identity(window)
    }

    private static func value(_ element: AXUIElement, _ key: String) -> CFTypeRef? {
        var result: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, key as CFString, &result) == .success ? result : nil
    }

    private static func identity(_ window: AXUIElement) -> [String?] {
        [kAXDocumentAttribute, kAXTitleAttribute].map { value(window, $0) as? String }
    }

    private var originalWindow: Bool {
        guard let current = NativeTextDelivery.node(application, kAXFocusedWindowAttribute) else { return false }
        return CFEqual(current, window)
    }

    private var intact: Bool {
        guard !app.isTerminated, !app.isHidden, !IsSecureEventInputEnabled(),
              let owner = NativeTextDelivery.node(field, kAXWindowAttribute), CFEqual(owner, window),
              Self.identity(window) == context,
              Self.value(window, kAXMinimizedAttribute) as? Bool != true,
              Self.value(window, kAXModalAttribute) as? Bool != true else { return false }
        if let children = Self.value(window, kAXChildrenAttribute) as? [AXUIElement],
           children.contains(where: { EditWatcher.role($0) == "AXSheet" }) { return false }
        return true
    }

    private func atField() -> Bool {
        if usesAppFocus {
            guard app.isActive, let leaf = NativeTextDelivery.node(application, kAXFocusedUIElementAttribute),
                  CFEqual(leaf, field), let current = EditWatcher.focused(), originalWindow else { return false }
            return NativeTextDelivery.systemFocus(current, belongsTo: field, window: window, editorHost: true)
        }
        // 点击只在本轮、同一原框通过全文及光标核对后允许。其他投递入口仍保留原保护。
        var target = original
        if case .clicked = intent.kind { target.stillAtEditor = nil }
        return target.matchesCurrent()
    }

    func matchesAfterPost() -> Bool { atField() && originalWindow }

    func ready(currentRound: Bool) -> Bool {
        let focused = atField()
        if !interrupted && intent.untouched && focused { return original.stillAtEditor?() != false }
        interrupted = true
        guard currentRound, focused else { return false }
        switch intent.kind {
        case .untouched: break
        case .clicked(let point):
            guard Caret.axFrame(field)?.contains(point) == true else { return false }
        case .pressing, .cancelled: return false
        }
        guard intact, originalWindow, before.matches(EditWatcher.readableState(field)) else { return false }
        if !reported {
            reported = true
            Log.w("FOCUS_RETURN result=verified mode=\(intent.untouched ? "passive" : "click")")
        }
        return true
    }

    // 每次轮询最多发起一个操作，下一次必须重新检查人的操作和真实焦点。
    func advance() {
        guard interrupted, intent.untouched, !IsSecureEventInputEnabled(),
              let front = NSWorkspace.shared.frontmostApplication, front.activationPolicy == .regular else { return }
        let foreground = AXUIElementCreateApplication(front.processIdentifier)
        AXUIElementSetMessagingTimeout(foreground, 0.08)
        guard let active = NativeTextDelivery.node(foreground, kAXFocusedWindowAttribute),
              AXUIElementSetMessagingTimeout(active, 0.08) == .success,
              Self.value(active, kAXModalAttribute) as? Bool != true,
              !["AXSheet", "AXDialog"].contains(EditWatcher.role(active)),
              !["AXDialog", "AXSystemDialog"].contains(Self.value(active, kAXSubroleAttribute) as? String ?? ""),
              intact, !EditWatcher.isSecure(field), let value = EditWatcher.value(field), value.utf16.elementsEqual(before.value.utf16)
                || (before.value.isEmpty && Self.value(field, kAXPlaceholderValueAttribute) as? String == value)
        else { return }
        if !app.isActive {
            guard !activated else { return }
            activated = true
            Log.w("FOCUS_RETURN action=activate")
            _ = app.activate(options: [])
            return
        }
        if !originalWindow {
            guard !raised else { return }
            raised = true
            Log.w("FOCUS_RETURN action=raise")
            _ = AXUIElementPerformAction(window, kAXRaiseAction as CFString)
            return
        }
        guard let current = EditWatcher.readableState(field),
              current.value.utf16.elementsEqual(before.value.utf16) else { return }
        if !atField() {
            guard !refocused else { return }
            refocused = true
            Log.w("FOCUS_RETURN action=focus")
            _ = AXUIElementSetAttributeValue(field, kAXFocusedAttribute as CFString, kCFBooleanTrue)
        } else if current.selection != before.selection && !restoredCaret {
            restoredCaret = true
            var range = CFRange(location: before.selection.location, length: 0)
            if let caret = AXValueCreate(.cfRange, &range) {
                Log.w("FOCUS_RETURN action=caret")
                _ = AXUIElementSetAttributeValue(field, kAXSelectedTextRangeAttribute as CFString, caret)
            }
        }
    }
}
