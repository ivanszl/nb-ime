import Cocoa

/// 三连按只重贴手势开始时的最终结果，并在入队和发键前核对原输入位置。
final class RecentRepeat {
    struct Context {
        let target: PasteTarget
        let element: AXUIElement
        let remote: RetypeFocus.Observation?
        var destination: PasteFocus? = nil

        var eligible: Bool {
            guard target.isRustDesk else {
                if let destination { return destination.matchesCurrent(front: target) }
                let role = EditWatcher.role(element)
                return EditWatcher.isEditable(element, role: role) ||
                    !["AXButton", "AXWindow", "AXDialog", "AXSheet", "AXToolbar", "AXMenu",
                      "AXMenuBar", "AXPopover", "AXStaticText"].contains(role)
            }
            if let remote, remote.target == target, CFEqual(remote.element, element), RetypeFocus.capture(remote) != nil {
                return true
            }
            return target.rustDeskSession != nil
        }

        func matches(_ other: Context?) -> Bool {
            guard let other, eligible, target == other.target else { return false }
            if target.isRustDesk {
                if let captured = RetypeFocus.capture(remote) { return captured.matches(other.remote) }
                return true
            }
            return destination?.matchesCurrent(front: other.target) ?? CFEqual(element, other.element)
        }

        static func focused(in pid: pid_t) -> AXUIElement? {
            // 全局焦点在部分窗口会暂时为空。直接查询手势所在的前台应用，并验证元素归属。
            let app = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(app, 0.3)
            var value: CFTypeRef?
            if AXUIElementCopyAttributeValue(app, kAXFocusedUIElementAttribute as CFString, &value) == .success,
               let value, CFGetTypeID(value) == AXUIElementGetTypeID() {
                let element = value as! AXUIElement
                var owner: pid_t = 0
                if AXUIElementGetPid(element, &owner) == .success, owner == pid { return element }
            }
            return EditWatcher.focused()
        }

        static func current() -> Context? {
            guard let target = PasteTarget.frontmost(), let element = focused(in: target.pid) else { return nil }
            var pid: pid_t = 0
            guard AXUIElementGetPid(element, &pid) == .success, pid == target.pid else { return nil }
            return Context(target: target, element: element,
                           remote: target.isRustDesk ? RetypeFocus.observe(beforeMenu: true, target: target) : nil)
        }
    }

    private let recent: () -> HistoryEntry?
    private let context: () -> Context?
    private let later: PasteDelivery.Later
    private var prepared: (entry: HistoryEntry, context: Context)?
    private var generation = 0

    init(recent: @escaping () -> HistoryEntry? = { History.items.first },
         context: @escaping () -> Context? = Context.current,
         later: @escaping PasteDelivery.Later = { delay, work in DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work) }) {
        self.recent = recent
        self.context = context
        self.later = later
    }

    func cancel() { generation += 1; prepared = nil }

    func prepare(expectedPID: pid_t? = nil, expectedElement: AXUIElement? = nil, destination: PasteFocus? = nil) {
        cancel()
        let version = generation
        guard let entry = recent(), entry.delivery.canRetype, !entry.text.isEmpty else { return }
        // 重的 AX 会话读取离开事件钩子回调；正常录音先开始，不等连击判定。
        later(0) { [weak self] in
            guard let self, self.generation == version, var original = self.context(),
                  expectedPID == nil || expectedPID == original.target.pid,
                  expectedElement == nil || CFEqual(expectedElement!, original.element) else { return }
            if let destination {
                guard destination.target == original.target, let element = destination.element,
                      CFEqual(element, original.element) else { return }
                original.destination = destination
            } else if original.destination == nil {
                original.destination = PasteFocus(target: original.target, element: original.element,
                    remote: RetypeFocus.capture(original.remote),
                    native: NativeTextDelivery.capture(target: original.target, element: original.element))
            }
            guard original.eligible else { return }
            self.prepared = (entry, original)
        }
    }

    func send(paste: @escaping (HistoryEntry, @escaping RetypeAction.Valid, PasteFocus?) -> Void, rejected: @escaping () -> Void) {
        let captured = prepared
        generation += 1
        prepared = nil
        later(0.15) { [weak self] in
            guard let self else { return }
            guard let captured else { rejected(); return }
            let valid = { [weak self] in
                guard let self else { return false }
                return self.recent()?.id == captured.entry.id && captured.context.matches(self.context())
            }
            guard self.recent()?.delivery == captured.entry.delivery, valid() else { rejected(); return }
            paste(captured.entry, valid, captured.context.destination)
        }
    }
}
