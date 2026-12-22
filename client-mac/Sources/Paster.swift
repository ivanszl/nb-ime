// 统一借用剪贴板投递，发键和恢复分别判断权限。
import Cocoa

enum Paster {
    private static let delivery = PasteDelivery(canPost: CGPreflightPostEventAccess)

    static func paste(_ text: String, restore: Bool, destination: PasteFocus?,
                      validating: (() -> Bool)? = nil,
                      observe: (() -> (() -> Bool)?)? = nil,
                      confirmed: ((String, Int) -> Void)? = nil,
                      measure: ((PasteDelivery.Timing) -> Void)? = nil,
                      report: ((PasteStatus) -> Void)? = nil) {
        delivery.paste(text, restore: restore, destination: destination, validating: validating,
                       observe: observe, confirmed: confirmed, measure: measure, report: report)
    }

    /// 显式选区编辑只允许一次原生写入。普通听写和重输沿用借板流程。
    static func editSelection(_ text: String, destination: PasteFocus?,
                              validating: () -> Bool = { true },
                              confirmed: (String, Int) -> Void = { _, _ in },
                              report: (PasteStatus) -> Void) {
        guard let destination, !destination.target.isRustDesk, destination.target.editorHost == nil,
              let native = destination.native else { report(.unsupported); return }
        guard !text.isEmpty, validating() else { report(.targetChanged); return }
        switch native.send(text, valid: validating, attempted: { report(.posted) }, confirmed: confirmed) {
        case .notSent: report(.targetChanged)
        case .unsupported: report(.unsupported)
        case .confirmed, .contentConfirmed: report(.observed)
        case .unconfirmed: break
        }
    }

    static var recoveryID: Int? { delivery.recoveryID }
    static func recover(_ id: Int) -> Bool { delivery.recover(id) }

    static func restoreClipboardBeforeExit() { delivery.restoreBeforeExit() }

    /// 只有用户点选「复制」时才写通用剪贴板。
    static func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}

enum PasteStatus: Equatable {
    case waitingForFocus, queued, syncing, posted, observed
    case targetChanged, clipboardChanged, unsupported, failed
    case clipboardRestoreFailed

    var needsRecovery: Bool { recoveryReason != nil }

    var recoveryReason: String? {
        switch self {
        case .targetChanged: return "target_changed"
        case .clipboardChanged: return "clipboard_changed"
        case .unsupported: return "direct_input_unavailable"
        case .failed: return "paste_failed"
        default: return nil
        }
    }
}

struct PasteTarget: Equatable {
    let pid: pid_t
    let bundleID: String?
    var rustDeskSession: RustDeskPasteSession? = nil
    var rustDeskSessionSource: String = "na"
    var isRustDesk: Bool { bundleID == "com.carriez.rustdesk" }
    var editorHost: String? {
        switch bundleID {
        case "com.openai.codex": return "codex"
        case "com.clawling.clawchat", "com.newbaselab.clawchat", "com.newbaselab.clawchattest": return "clawchat"
        default: return nil
        }
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.pid == rhs.pid && lhs.bundleID == rhs.bundleID && lhs.rustDeskSession == rhs.rustDeskSession
    }

    static func frontmost() -> PasteTarget? {
        NSWorkspace.shared.frontmostApplication.map(Self.init)
    }

    init(_ app: NSRunningApplication) {
        let pid = app.processIdentifier
        if app.bundleIdentifier == "com.carriez.rustdesk" {
            let resolved = RustDeskPaste.resolve(pid: pid)
            self.init(pid: pid, bundleID: app.bundleIdentifier, rustDeskSession: resolved.session, rustDeskSessionSource: resolved.source)
        } else {
            self.init(pid: pid, bundleID: app.bundleIdentifier)
        }
    }

    init(pid: pid_t, bundleID: String?, rustDeskSession: RustDeskPasteSession? = nil, rustDeskSessionSource: String = "na") {
        self.pid = pid
        self.bundleID = bundleID
        self.rustDeskSession = rustDeskSession
        self.rustDeskSessionSource = rustDeskSessionSource
    }
}

protocol NativeTextDestination {
    var textBeforeSelection: String { get }
    func isCurrentFocus() -> Bool
    func send(_ text: String, valid: () -> Bool, attempted: () -> Void,
              confirmed: (String, Int) -> Void) -> NativeTextDelivery.Result
}

protocol DeliveryBoard {
    var changeCount: Int { get }
    var accessBehavior: NSPasteboard.AccessBehavior { get }
    var pasteboardItems: [NSPasteboardItem]? { get }
    var types: [NSPasteboard.PasteboardType]? { get }
    func string(forType type: NSPasteboard.PasteboardType) -> String?
    func clearContents() -> Int
    func writeObjects(_ objects: [NSPasteboardWriting]) -> Bool
}
extension NSPasteboard: DeliveryBoard {}

final class PasteDelivery {
    typealias Later = (TimeInterval, @escaping () -> Void) -> Void
    typealias WriteItems = (DeliveryBoard, [NSPasteboardItem]) -> Bool

    struct Timing {
        var remote = false
        var viaClipboard = false
        var queueMS = 0
        var initialTargetMS = 0
        var clipboardMS: Int?
        var syncWaitMS: Int?
        var observationSetupMS: Int?
        var finalTargetMS: Int?
        var clipboardVerifyMS: Int?
        var keyPostMS: Int?
    }

    private struct Request {
        let text: String
        let restore: Bool
        let destination: PasteFocus?
        let target: PasteTarget?
        let validating: ((PasteTarget) -> Bool)?
        let observe: (() -> (() -> Bool)?)?
        let report: ((PasteStatus) -> Void)?
        let measure: ((Timing) -> Void)?
        let queuedAt: TimeInterval
        let clipboardRevision: Int
    }

    private struct Loan {
        let change: Int
        let original: Original
        let text: String
        let remote: Bool
    }

    private typealias Snapshot = [[(NSPasteboard.PasteboardType, Data)]]
    private struct Original {
        let snapshot: Snapshot
        let wasEmpty: Bool
        var partial = false
        var sensitive = false
        var withinLimit: Bool {
            snapshot.reduce(0, { $0 + $1.reduce(0) { $0 + $1.1.count } }) <= 8 * 1024 * 1024
        }
        var hasContent: Bool { !snapshot.isEmpty }
    }

    static let localSyncDelay: TimeInterval = 0.02
    static let localRestoreDelay: TimeInterval = 0.50
    private static let remoteSyncDelay: TimeInterval = 0.7
    private static let remoteReadWindow: TimeInterval = 2.0
    private static let transientTypes = [
        "org.nspasteboard.TransientType",
        "org.nspasteboard.AutoGeneratedType",
        "de.petermaurer.TransientPasteboardType",
    ].map { NSPasteboard.PasteboardType($0) }

    private let injectedBoard: DeliveryBoard?
    private lazy var pb: DeliveryBoard = injectedBoard ?? NSPasteboard.general
    private let target: () -> PasteTarget?
    private let post: (CGEvent) -> Void
    private let canPost: () -> Bool
    private let later: Later
    private let now: () -> TimeInterval
    private let log: (String) -> Void
    private let write: WriteItems
    private var pending: [Request] = []
    private var busy = false
    private var activeLoan: Loan?
    private var restoreOnExit = false
    private var knownChange: Int?
    private var clipboardRevision = 0

    init(pasteboard: DeliveryBoard? = nil,
         target: @escaping () -> PasteTarget? = PasteTarget.frontmost,
         post: @escaping (CGEvent) -> Void = { $0.post(tap: .cghidEventTap) },
         canPost: @escaping () -> Bool = { true },
         later: @escaping Later = { delay, work in DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work) },
         now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
         log: @escaping (String) -> Void = Log.w,
         write: @escaping WriteItems = { $0.writeObjects($1) }) {
        injectedBoard = pasteboard
        self.target = target
        self.post = post
        self.canPost = canPost
        self.later = later
        self.now = now
        self.log = log
        self.write = write
    }

    /// 统一投递入口：走剪贴板借用 + 粘贴 + 尽力恢复（兼容反重力/Electron、浏览器、终端、RustDesk 及所有原生 App）。
    func paste(_ text: String, restore: Bool = true, destination: PasteFocus?,
               validating: (() -> Bool)? = nil,
               observe: (() -> (() -> Bool)?)? = nil,
               confirmed: ((String, Int) -> Void)? = nil,
               measure: ((Timing) -> Void)? = nil,
               report: ((PasteStatus) -> Void)? = nil) {
        guard !text.isEmpty else {
            report?(.targetChanged)
            return
        }
        guard let destination else {
            report?(.targetChanged)
            return
        }
        let checkValid = validating ?? { true }
        enqueueClipboardPaste(text, restore: restore, destination: destination, target: destination.target,
                              validatingTarget: { _ in checkValid() }, observe: observe,
                              measure: measure, report: report)
    }

    /// 兼容旧签名：直接按 PasteTarget 走剪贴板粘贴（供单元测试及显式调用使用）。
    func paste(_ text: String, restore: Bool, validating: (() -> Bool)? = nil,
               destination: PasteTarget? = nil, validatingTarget: ((PasteTarget) -> Bool)? = nil,
               observe: (() -> (() -> Bool)?)? = nil, measure: ((Timing) -> Void)? = nil,
               report: ((PasteStatus) -> Void)? = nil) {
        let validation = validatingTarget ?? validating.map { check in { _ in check() } }
        enqueueClipboardPaste(text, restore: restore, destination: nil, target: destination ?? target(),
                              validatingTarget: validation, observe: observe, measure: measure, report: report)
    }

    private func enqueueClipboardPaste(_ text: String, restore: Bool, destination: PasteFocus?,
                                       target: PasteTarget?, validatingTarget: ((PasteTarget) -> Bool)?,
                                       observe: (() -> (() -> Bool)?)?, measure: ((Timing) -> Void)?,
                                       report: ((PasteStatus) -> Void)?) {
        let queuedAt = now()
        _ = currentChange()
        pending.append(Request(text: text, restore: restore, destination: destination, target: target,
                               validating: validatingTarget, observe: observe, report: report, measure: measure,
                               queuedAt: queuedAt, clipboardRevision: clipboardRevision))
        if busy { report?(.queued) }
        next()
    }

    /// 本机 macOS 应用使用隔离事件源的标准 2 事件 Cmd+V，打上豁免标签避免穿过自身热键钩子自回环。
    static func localShortcut() -> [CGEvent] {
        let source = CGEventSource(stateID: .privateState)
        guard let down = CGEvent(keyboardEventSource: source, virtualKey: 9, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: 9, keyDown: false) else { return [] }
        for event in [down, up] {
            event.flags = .maskCommand
            event.setIntegerValueField(.eventSourceUserData, value: Hotkey.textInputEventTag)
        }
        return [down, up]
    }

    /// 完整 4 事件（带左侧修饰键设备位）；Flutter / RustDesk 用它同步远端左右修饰键状态。
    static func shortcut(control: Bool = false) -> [CGEvent] {
        let source = CGEventSource(stateID: .privateState)
        let command = control ? CGEventFlags(rawValue: CGEventFlags.maskControl.rawValue | 0x1)
                              : CGEventFlags(rawValue: CGEventFlags.maskCommand.rawValue | 0x8)
        let modifier: CGKeyCode = control ? 59 : 55
        let keys: [(CGKeyCode, Bool, CGEventFlags)] = [
            (modifier, true, command), (9, true, command),
            (9, false, command), (modifier, false, []),
        ]
        let events = keys.compactMap { code, down, flags -> CGEvent? in
            guard let event = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: down) else { return nil }
            event.flags = flags
            event.setIntegerValueField(.eventSourceUserData, value: Hotkey.textInputEventTag)
            return event
        }
        return events.count == keys.count ? events : []
    }

    /// 新复制淘汰此前入队的请求。自己的借用、归还和回滚沿用同一修订号。
    private func currentChange() -> Int {
        let observed = pb.changeCount
        if let knownChange, observed != knownChange { clipboardRevision += 1 }
        knownChange = observed
        return observed
    }

    private func temporaryItem(_ text: String, remote: Bool) -> NSPasteboardItem? {
        let item = NSPasteboardItem()
        guard item.setString(text, forType: .string) else { return nil }
        // RustDesk 需要普通文本同步到远端；本机标记临时内容供剪贴板管理器忽略。
        if !remote {
            for type in Self.transientTypes where !item.setData(Data(), forType: type) { return nil }
        }
        return item
    }

    private static let fallbackTypes: Set<NSPasteboard.PasteboardType> = [
        .string, .rtf, .rtfd, .html, .tiff, .png, .fileURL, .URL,
    ]

    private func makeItems(_ snapshot: Snapshot, standardOnly: Bool = false) -> [NSPasteboardItem]? {
        var items: [NSPasteboardItem] = []
        for pairs in snapshot {
            let item = NSPasteboardItem()
            var anySet = false
            for (type, data) in pairs {
                if standardOnly && !Self.fallbackTypes.contains(type) { continue }
                if item.setData(data, forType: type) { anySet = true }
            }
            if anySet { items.append(item) }
        }
        return items.isEmpty ? nil : items
    }

    /// 尽力快照原剪贴板内容：跳过不可序列化的文件承诺等类型，绝不因无法无损克隆而阻止用户输入。
    private func captureOriginal() -> Original {
        let access = pb.accessBehavior
        guard access != .alwaysDeny, let items = pb.pasteboardItems else {
            log("PASTE_CLIPBOARD stage=capture access=\(access.rawValue) items=-1 saved=0 types=0 empty=false")
            return Original(snapshot: [], wasEmpty: false)
        }
        if items.isEmpty {
            let wasEmpty = pb.types?.isEmpty != false
            log("PASTE_CLIPBOARD stage=capture access=\(access.rawValue) items=0 saved=0 types=0 empty=\(wasEmpty)")
            return Original(snapshot: [], wasEmpty: wasEmpty)
        }
        var snapshot: Snapshot = []
        var totalTypes = 0
        var partial = false
        var sensitive = false
        for source in items {
            var pairs: [(NSPasteboard.PasteboardType, Data)] = []
            for type in source.types {
                let name = type.rawValue.lowercased()
                if name.contains("concealed") || name.contains("transient") ||
                    name.contains("password") || name.contains("autogenerated") ||
                    name.contains("sensitive") { sensitive = true }
                if name.hasPrefix("com.apple.pasteboard.promised-file") ||
                    name == "com.apple.nsfilepromiseitemmetadata" ||
                    name == "nsfilespromisepboardtype" {
                    partial = true
                    continue
                }
                if let data = source.data(forType: type) {
                    pairs.append((type, data))
                } else { partial = true }
            }
            if !pairs.isEmpty {
                totalTypes += pairs.count
                snapshot.append(pairs)
            }
        }
        log("PASTE_CLIPBOARD stage=capture access=\(access.rawValue) items=\(items.count) saved=\(snapshot.count) types=\(totalTypes) empty=false")
        return Original(snapshot: snapshot, wasEmpty: false, partial: partial || snapshot.count != items.count, sensitive: sensitive)
    }

    private enum Replacement {
        case written(Int), changed, failed(Int)
    }

    private func replace(_ items: [NSPasteboardItem], ifOwned expected: Int) -> Replacement {
        guard currentChange() == expected else { return .changed }
        let cleared = pb.clearContents()
        knownChange = cleared
        guard currentChange() == cleared else { return .changed }
        let written = items.isEmpty || write(pb, items)
        guard currentChange() == cleared else { return .changed }
        return written ? .written(cleared) : .failed(cleared)
    }

    private func fillEmpty(_ items: [NSPasteboardItem], ifOwned change: Int) -> Bool {
        guard !items.isEmpty, currentChange() == change, pb.pasteboardItems?.isEmpty == true,
              currentChange() == change else { return false }
        return write(pb, items) && currentChange() == change
    }

    // 版本变化后，即使文本相同也不能据此覆盖。仅发键允许远程同文回传。
    private func owns(_ loan: Loan) -> Bool {
        currentChange() == loan.change && pb.string(forType: .string) == loan.text &&
            currentChange() == loan.change
    }

    private var recovery: (id: Int, expires: TimeInterval, snapshot: Snapshot)?
    var recoveryID: Int? {
        guard !busy, let recovery, now() < recovery.expires else { return nil }
        return recovery.id
    }

    private func remember(_ loan: Loan, enabled: Bool) {
        recovery = nil
        let original = loan.original
        guard enabled, original.hasContent, !original.sensitive, !original.partial,
              original.withinLimit else { return }
        let id = loan.change
        recovery = (id, now() + 120, original.snapshot)
        later(120) { [weak self] in
            if self?.recovery?.id == id { self?.recovery = nil }
        }
    }

    // 仅在用户点选菜单时执行。菜单打开后有新一轮输入时，旧操作失效。
    func recover(_ id: Int) -> Bool {
        guard recoveryID == id, let recovery, let items = makeItems(recovery.snapshot),
              matchesSnapshot(items, recovery.snapshot) else { return false }
        let version = currentChange()
        let previous = captureOriginal()
        guard !previous.partial, previous.wasEmpty || previous.hasContent else { return false }
        switch replace(items, ifOwned: version) {
        case .written:
            self.recovery = nil
            return true
        case .failed(let cleared):
            if let rollback = makeItems(previous.snapshot) { _ = fillEmpty(rollback, ifOwned: cleared) }
            return false
        case .changed: return false
        }
    }

    private func matchesSnapshot(_ items: [NSPasteboardItem], _ snapshot: Snapshot) -> Bool {
        items.count == snapshot.count && zip(items, snapshot).allSatisfy { item, pairs in
            pairs.allSatisfy { item.data(forType: $0.0) == $0.1 }
        }
    }

    // 只读回刚写入的内容，后续观察只查版本号，不读取用户新复制的正文。
    private func verify(_ loan: Loan, version: Int, fallback: Bool = false) {
        let outcome: String
        if pb.changeCount != version {
            outcome = "changed"
        } else if fallback || loan.original.partial {
            outcome = "partial"
        } else if loan.original.sensitive || !loan.original.withinLimit {
            outcome = "unverified"
        } else if let items = pb.pasteboardItems {
            outcome = matchesSnapshot(items, loan.original.snapshot) ? "verified" : "mismatch"
        } else {
            outcome = "unverified"
        }
        log("PASTE_CLIPBOARD stage=verify version=\(version) outcome=\(outcome) remote=\(loan.remote)")
        for ms in [100, 500, 1500, 3000] {
            later(Double(ms) / 1000) { [weak self] in
                guard let self, self.knownChange == version else { return }
                let changed = self.pb.changeCount != version
                if changed || ms == 3000 {
                    self.log("PASTE_CLIPBOARD stage=watch version=\(version) ms=\(ms) changed=\(changed)")
                }
            }
        }
    }

    private func restore(_ loan: Loan, reportFailure: (() -> Void)? = nil) {
        let expected = loan.change
        if loan.original.wasEmpty {
            switch replace([], ifOwned: expected) {
            case .written(let version):
                verify(loan, version: version)
                log("PASTE_CLIPBOARD stage=restore outcome=empty_restored change=\(loan.change)->\(expected)")
            case .changed:
                log("PASTE_CLIPBOARD stage=restore outcome=skipped_changed change=\(loan.change)->\(currentChange())")
            case .failed:
                log("PASTE_CLIPBOARD stage=restore outcome=failed change=\(loan.change)->\(expected)")
            }
            return
        }
        guard loan.original.hasContent, let restoreItems = makeItems(loan.original.snapshot) else {
            log("PASTE_CLIPBOARD stage=restore outcome=skipped_no_snapshot")
            return
        }
        switch replace(restoreItems, ifOwned: expected) {
        case .written(let version):
            verify(loan, version: version)
            log("PASTE_CLIPBOARD stage=restore outcome=ok change=\(loan.change)->\(expected)")
            return
        case .changed:
            log("PASTE_CLIPBOARD stage=restore outcome=skipped_changed change=\(loan.change)->\(currentChange())")
            return
        case .failed(let change):
            if let standard = makeItems(loan.original.snapshot, standardOnly: true),
               fillEmpty(standard, ifOwned: change) {
                verify(loan, version: change, fallback: true)
                log("PASTE_CLIPBOARD stage=restore outcome=ok_fallback change=\(loan.change)->\(change)")
                return
            }
            guard currentChange() == change else { return }
            if let item = temporaryItem(loan.text, remote: loan.remote) { _ = fillEmpty([item], ifOwned: change) }
            log("PASTE_CLIPBOARD stage=restore outcome=failed change=\(loan.change)->\(change)")
            reportFailure?()
        }
    }

    func restoreBeforeExit() {
        if restoreOnExit, let activeLoan, owns(activeLoan) {
            restore(activeLoan)
        }
    }

    private func elapsed(_ start: TimeInterval) -> Int {
        Int(((now() - start) * 1000).rounded())
    }

    private func matches(_ destination: PasteTarget, request: Request) -> Bool {
        guard let current = target(), current == destination else { return false }
        return request.validating?(current) != false
    }

    private func next() {
        guard !busy, !pending.isEmpty else { return }
        busy = true
        let request = pending.removeFirst()
        var timing = Timing(remote: request.target?.isRustDesk == true, viaClipboard: true, queueMS: elapsed(request.queuedAt))
        func reject(_ status: PasteStatus) {
            request.measure?(timing)
            request.report?(status)
            finish()
        }

        let validationStart = now()
        let sameTarget = request.target.map { matches($0, request: request) } ?? false
        timing.initialTargetMS = elapsed(validationStart)
        guard let destination = request.target, sameTarget else {
            log("取消排队的粘贴：应用、会话或焦点已变，文字可从历史复制")
            reject(.targetChanged)
            return
        }
        let remote = destination.isRustDesk
        let events = remote ? Self.shortcut(control: destination.rustDeskSession?.useControl == true)
                            : Self.localShortcut()
        guard canPost(), !events.isEmpty else {
            reject(.failed)
            return
        }

        let clipboardStart = now()
        let originalChange = currentChange()
        guard clipboardRevision == request.clipboardRevision else {
            timing.clipboardMS = elapsed(clipboardStart)
            reject(.clipboardChanged)
            return
        }
        let original = captureOriginal()
        guard currentChange() == originalChange else {
            timing.clipboardMS = elapsed(clipboardStart)
            reject(.clipboardChanged)
            return
        }
        guard let item = temporaryItem(request.text, remote: remote) else {
            timing.clipboardMS = elapsed(clipboardStart)
            reject(.failed)
            return
        }
        let replacement = replace([item], ifOwned: originalChange)
        timing.clipboardMS = elapsed(clipboardStart)
        let loan: Loan
        switch replacement {
        case .written(let change):
            loan = Loan(change: change, original: original, text: request.text, remote: remote)
            activeLoan = loan
            remember(loan, enabled: request.restore)
            restoreOnExit = request.restore && (original.hasContent || original.wasEmpty)
        case .changed:
            reject(.clipboardChanged)
            return
        case .failed(let change):
            if original.hasContent, let rollback = makeItems(original.snapshot),
               !fillEmpty(rollback, ifOwned: change), currentChange() == change {
                log("PASTE_CLIPBOARD outcome=rollback_failed")
            }
            reject(.failed)
            return
        }

        let syncStart = now()
        let send = { [self] in
            if remote { timing.syncWaitMS = elapsed(syncStart) }
            let observationStart = now()
            let observation = remote ? nil : request.observe?()
            if request.observe != nil && !remote { timing.observationSetupMS = elapsed(observationStart) }
            let validationStart = now()
            let sameTarget = matches(destination, request: request)
            timing.finalTargetMS = elapsed(validationStart)
            let ownershipStart = now()
            let canPaste = owns(loan) || (remote && pb.string(forType: .string) == loan.text)
            timing.clipboardVerifyMS = elapsed(ownershipStart)
            let rejection: PasteStatus?
            if !sameTarget { rejection = .targetChanged }
            else if !canPost() { rejection = .failed }
            else if !canPaste { rejection = .clipboardChanged }
            else { rejection = nil }
            if let rejection {
                log("取消延迟的粘贴：原目标或剪贴板已变，或无法发键")
                if owns(loan) { restore(loan) }
                reject(rejection)
                return
            }
            let useControl = remote && destination.rustDeskSession?.useControl == true
            log("PASTE_KEY host=\(destination.bundleID ?? "unknown") key=\(useControl ? "ctrl+v" : "cmd+v") events=\(events.count) remote=\(remote) session=\(destination.rustDeskSessionSource)")
            let postStart = now()
            if events.count == 4 {
                post(events[0])
                post(events[1])
                later(0.015) { [self] in
                    post(events[2])
                    post(events[3])
                }
            } else if events.count == 2 {
                post(events[0])
                later(0.015) { [self] in
                    post(events[1])
                }
            } else {
                events.forEach(post)
            }
            timing.keyPostMS = elapsed(postStart)
            restoreOnExit = request.restore && (original.hasContent || original.wasEmpty)
            request.measure?(timing)
            request.report?(.posted)
            if let observation {
                // 只重读，不重发按键。三次检查均安排在 500ms 恢复窗口内。
                func probe(_ attempt: Int) {
                    guard self.activeLoan?.change == loan.change, self.currentChange() == loan.change,
                          self.matches(destination, request: request) else {
                        self.log("EDIT_PROBE stop=target_or_clipboard")
                        return
                    }
                    let matched = observation()
                    guard self.owns(loan) else {
                        self.log("EDIT_PROBE stop=clipboard_changed")
                        return
                    }
                    if matched {
                        request.report?(.observed)
                    } else if attempt < 3 {
                        self.later(0.14) { probe(attempt + 1) }
                    } else {
                        self.log("EDIT_PROBE stop=unconfirmed")
                    }
                }
                later(0.08) { probe(1) }
            }
            later(remote ? Self.remoteReadWindow : Self.localRestoreDelay) { [self] in
                if !restoreOnExit {
                    log("PASTE_CLIPBOARD stage=restore outcome=\(request.restore ? "no_snapshot" : "disabled")")
                } else if owns(loan) {
                    restore(loan) { request.report?(.clipboardRestoreFailed) }
                } else {
                    log("PASTE_CLIPBOARD stage=restore outcome=skipped_not_owned change=\(loan.change)->\(currentChange())")
                }
                finish()
            }
        }
        if remote {
            request.report?(.syncing)
            later(Self.remoteSyncDelay, send)
        } else {
            later(Self.localSyncDelay, send)
        }
    }

    private func finish() {
        activeLoan = nil
        restoreOnExit = false
        busy = false
        next()
    }
}
