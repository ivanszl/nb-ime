import Cocoa

/// 听写和菜单操作各自携带捕获时的应用与焦点，重认、等待和排队期间不重选目标。
struct PasteFocus {
    let target: PasteTarget
    let element: AXUIElement?
    let remote: RetypeFocus?
    var native: NativeTextDestination? = nil
    var stillAtEditor: (() -> Bool)? = nil

    static func capture(app: NSRunningApplication?, beforeMenu: Bool = false) -> PasteFocus? {
        guard let app else { return nil }
        let target = PasteTarget(app)
        let remote = target.isRustDesk ? RetypeFocus.capture(RetypeFocus.observe(beforeMenu: beforeMenu, target: target)) : nil
        let element = remote?.observed.element ?? (beforeMenu ? RecentRepeat.Context.focused(in: target.pid) : EditWatcher.focused())
        let owned = Self.owned(element, by: target.pid)
        return PasteFocus(target: target, element: owned, remote: remote, native: nil)
    }

    func matchesCurrent(front: PasteTarget? = PasteTarget.frontmost()) -> Bool {
        guard front == target, stillAtEditor?() != false else { return false }
        if let remote { return remote.matches(RetypeFocus.observe(target: target)) }
        if target.isRustDesk { return true }
        if native?.isCurrentFocus() == true { return true }
        let focus = EditWatcher.focused()
        if let focus, Self.owned(focus, by: target.pid) == nil { return false }
        if element != nil, !sameElement(focus) { return false }
        let role = focus.map(EditWatcher.role)
        let editable = focus.map { EditWatcher.isEditable($0, role: role) } ?? false
        return allows(focus, editable: editable, role: role)
    }

    func allows(_ focus: AXUIElement?, editable: Bool, role: String?) -> Bool {
        if target.isRustDesk { return true }
        if element == nil { return focus == nil || editable }
        guard sameElement(focus) else { return false }
        // 原焦点仍在时兼容自绘编辑器。能明确识别的按钮、窗口和菜单仍需等待。
        return editable || !["AXButton", "AXWindow", "AXDialog", "AXSheet", "AXToolbar", "AXMenu",
                             "AXMenuBar", "AXPopover", "AXStaticText"].contains(role ?? "")
    }

    private func sameElement(_ focus: AXUIElement?) -> Bool {
        guard let element, let focus else { return false }
        return CFEqual(element, focus)
    }

    private static func owned(_ element: AXUIElement?, by pid: pid_t) -> AXUIElement? {
        guard let element else { return nil }
        var owner: pid_t = 0
        return AXUIElementGetPid(element, &owner) == .success && owner == pid ? element : nil
    }
}

/// 等焦点的计时器和 Paster 回调按历史条目关联，显式重贴不能再次提交同一条在途请求。
final class PasteFlow {
    struct FocusTiming {
        var elapsedMS = 0
        var checkMS = 0
        var checks = 0
    }

    private let now: () -> TimeInterval
    private let later: PasteDelivery.Later
    private var inFlight = Set<UUID>()
    var isBusy: Bool { !inFlight.isEmpty }
    func contains(_ id: UUID) -> Bool { inFlight.contains(id) }

    init(now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
         later: @escaping PasteDelivery.Later = { delay, work in DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work) }) {
        self.now = now
        self.later = later
    }

    @discardableResult
    func submit(_ id: UUID, wait: TimeInterval, valid: @escaping () -> Bool,
                recover: (() -> Void)? = nil,
                send: @escaping (@escaping (PasteStatus) -> Void) -> Void,
                measure: ((FocusTiming) -> Void)? = nil,
                report: @escaping (PasteStatus) -> Void) -> Bool {
        guard inFlight.insert(id).inserted else { return false }
        let submitted = now()
        let deadline = submitted + wait
        var focus = FocusTiming()
        var checkTime = 0.0
        func check() -> Bool {
            let start = now()
            let focused = valid()
            checkTime += now() - start
            focus.checks += 1
            return focused
        }
        func endFocus() {
            focus.elapsedMS = Int(((now() - submitted) * 1000).rounded())
            focus.checkMS = Int((checkTime * 1000).rounded())
            measure?(focus)
        }
        func update(_ status: PasteStatus) {
            if status == .posted || status.needsRecovery { inFlight.remove(id) }
            report(status)
        }
        func poll() {
            if now() < deadline { recover?() }
            let focused = now() < deadline && check()
            let remaining = deadline - now()
            if remaining <= 0 {
                endFocus()
                update(.targetChanged)
            } else if focused {
                endFocus()
                send(update)
            } else {
                later(min(0.1, remaining), poll)
            }
        }
        if check(), wait == 0 || now() < deadline {
            endFocus()
            send(update)
        } else if wait > 0 {
            update(.waitingForFocus)
            later(max(0, min(0.1, deadline - now())), poll)
        } else {
            endFocus()
            update(.targetChanged)
        }
        return true
    }
}
