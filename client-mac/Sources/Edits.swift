// 改字记录：语音输入粘贴以后，盯着那个输入框看你把这段字改成了什么，只记在本机，给以后的主动优化攒数据（评测集、热词建议、调润色）。
// 做法：粘贴后用辅助功能接口读输入框的全文，记下这段字前后各 16 个字当锚点；之后每秒读一次，两个锚点中间的就是它现在的样子。
// 焦点离开这个输入框、又按下快捷键、锚点找不到了（比如聊天框发出去被清空）、或者过了 2 分钟，就停，按最后一次读到的记。
// 发送后辅助功能有时把占位提示当作值返回；结合字数、选区和占位属性结束观察，保留发送前正文。
// 密码框不读；无法核实同一输入框、完整文字和光标变化时跳过。
// 记录在数据文件夹的 edits/edits.jsonl，一行一条；改过的那几条把录音另存一份到 edits/，不跟着「最近 20 段」被删。

import Cocoa
import Carbon.HIToolbox

final class EditWatcher {
    struct Inserted {
        let recognized: String    // 识别结果（热词换好、润色之前）
        let typed: String         // 实际粘进去的
        let app: String
        let audio: String?
        let seconds: Double
    }

    // 只核对这一次发键。冻结发键前的选区，不能用「框里已经有这句话」作为回执。
    struct PasteObservation {
        fileprivate let element: AXUIElement
        fileprivate let range: NSRange
        fileprivate let expected: NativeTextDelivery.State
        fileprivate let read: () -> NativeTextDelivery.State?

        func matches() -> Bool { expected.matches(read()) }
    }

    static func expectedPaste(_ text: String, in before: NativeTextDelivery.State) -> NativeTextDelivery.State? {
        guard !text.isEmpty else { return nil }
        let value = (before.value as NSString).replacingCharacters(in: before.selection, with: text)
        guard !value.utf16.elementsEqual(before.value.utf16) else { return nil }
        return .init(value: value, selection: NSRange(location: before.selection.location + text.utf16.count, length: 0),
                     multiline: before.multiline)
    }

    static func readableState(_ element: AXUIElement) -> NativeTextDelivery.State? {
        guard !IsSecureEventInputEnabled() else { return nil }
        return NativeTextDelivery.state(attribute: { key in
            var value: CFTypeRef?
            let error = AXUIElementCopyAttributeValue(element, key as CFString, &value)
            return (error, value)
        }, writable: { true }, textEvents: true)
    }

    static func pasteObservation(for text: String, at destination: PasteFocus) -> PasteObservation? {
        guard !destination.target.isRustDesk, let element = destination.element else { return nil }
        var pid: pid_t = 0
        guard AXUIElementGetPid(element, &pid) == .success, pid == destination.target.pid else { return nil }
        func sameField() -> Bool {
            guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
                  let focus = focused(), CFEqual(element, focus), !IsSecureEventInputEnabled() else { return false }
            return true
        }
        func read() -> NativeTextDelivery.State? {
            guard sameField() else { return nil }
            // 复用原生输入的保护字段、单选区、字数及 UTF-16 检查。只读回，无需 AX 写权限。
            let state = readableState(element)
            guard let state, sameField() else { return nil }
            return state
        }
        guard let before = read(), let expected = expectedPaste(text, in: before) else { return nil }
        let range = NSRange(location: before.selection.location, length: text.utf16.count)
        return PasteObservation(element: element, range: range, expected: expected, read: read)
    }

    private struct Watch {
        let info: Inserted
        let element: AXUIElement
        let head: String          // 这段字前面的锚点
        let tail: String          // 后面的锚点
        let leading: Int          // 两个锚点以外的 UTF-16 长度
        let trailing: Int
        let started: Date
        var latest: String        // 最后一次找到的样子
    }

    static let anchor = 16, maxSeconds = 120.0
    private var watch: Watch?
    private var timer: Timer?
    private var generation = 0
    private var unreadable = Set<String>()   // 读不到的应用，日志里只提一次

    /// 直接从已核验的位置开始观察，避免延迟后重新查找同文，或漏掉最早的手改。
    func start(_ info: Inserted, verified paste: PasteObservation) {
        let value = paste.expected.value as NSString
        guard Settings.current.trackEdits,
              value.substring(with: paste.range).utf16.elementsEqual(info.typed.utf16) else { return }
        finish()
        beginWatching(info, at: paste.element, in: value, range: paste.range)
    }

    /// 仅 --edit-test 没有真实发键，允许在当前框中找模拟输入。
    func startTest(_ info: Inserted) {
        guard EditLog.dryRun else { return }
        finish()
        let version = generation
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
            self?.beginTest(info, generation: version)
        }
    }

    private func beginTest(_ info: Inserted, generation version: Int, retried: Bool = false) {
        guard version == generation, let el = Self.focused(), !Self.isSecure(el) else { return }
        guard let value = Self.value(el) else {
            // Electron 应用（Claude、Slack……）默认不开辅助功能树，读不到输入框；请它打开一次再读
            if !retried, let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier {
                Self.exposeTree(pid)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
                    self?.beginTest(info, generation: version, retried: true)
                }
                return
            }
            if unreadable.insert(info.app).inserted { Log.w("改字记录：\(info.app) 读不到输入框的文字（焦点在 \(Self.role(el))），跳过") }
            return
        }
        let v = value as NSString
        guard let r = EditField.insertedRange(of: info.typed, in: v, caret: Self.caret(el)) else {
            if unreadable.insert(info.app).inserted { Log.w("改字记录：\(info.app) 的输入框里找不到刚输入的字，跳过") }
            return
        }
        beginWatching(info, at: el, in: v, range: r)
    }

    private func beginWatching(_ info: Inserted, at el: AXUIElement, in v: NSString, range r: NSRange) {
        let head = String(v.substring(to: r.location).suffix(Self.anchor))
        let tail = String(v.substring(from: NSMaxRange(r)).prefix(Self.anchor))
        watch = Watch(info: info, element: el, head: head, tail: tail,
                      leading: r.location - head.utf16.count, trailing: v.length - NSMaxRange(r) - tail.utf16.count,
                      started: Date(), latest: info.typed)
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.poll() }
    }

    private func poll() {
        guard var w = watch else { return }
        // 焦点换了地方、超时、或者这段字找不到了，就按最后一次的记
        guard Settings.current.trackEdits || EditLog.dryRun,
              let el = Self.focused(), CFEqual(el, w.element), !Self.isSecure(el), Date().timeIntervalSince(w.started) < Self.maxSeconds,
              let now = Self.field(el)?.segment(head: w.head, tail: w.tail, app: w.info.app, latest: w.latest,
                                                leading: w.leading, trailing: w.trailing) else {
            finish()
            return
        }
        w.latest = now
        watch = w
    }

    /// 停下来，记一条
    func finish() {
        generation += 1
        timer?.invalidate()
        timer = nil
        guard let w = watch else { return }
        watch = nil
        guard Settings.current.trackEdits || EditLog.dryRun else { return }
        EditLog.add(w.info, final: w.latest)
    }

    // MARK: 辅助功能接口

    static func focused() -> AXUIElement? {
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, 0.3)
        var f: CFTypeRef?
        guard AXUIElementCopyAttributeValue(system, kAXFocusedUIElementAttribute as CFString, &f) == .success,
              let f, CFGetTypeID(f) == AXUIElementGetTypeID() else { return nil }
        let el = f as! AXUIElement
        AXUIElementSetMessagingTimeout(el, 0.3)   // 目标应用卡住时别把我们也拖住
        return el
    }

    static func isEditable(_ el: AXUIElement, role name: String? = nil) -> Bool {
        ["AXTextField", "AXTextArea", "AXComboBox"].contains(name ?? role(el)) || selection(el) != nil
    }

    /// Electron 应用（Claude、Slack……）默认不开辅助功能树，焦点只读得到整个窗口；请它打开
    static func exposeTree(_ pid: pid_t) {
        AXUIElementSetAttributeValue(AXUIElementCreateApplication(pid), "AXManualAccessibility" as CFString, kCFBooleanTrue)
    }

    static func role(_ el: AXUIElement) -> String {
        var r: CFTypeRef?
        AXUIElementCopyAttributeValue(el, kAXRoleAttribute as CFString, &r)
        return r as? String ?? "?"
    }

    static func isSecure(_ el: AXUIElement) -> Bool {
        guard !IsSecureEventInputEnabled() else { return true }
        func unsafe(_ key: String, allows: (CFTypeRef?) -> Bool) -> Bool {
            var value: CFTypeRef?
            switch AXUIElementCopyAttributeValue(el, key as CFString, &value) {
            case .success: return !allows(value)
            case .noValue, .attributeUnsupported: return false
            default: return true
            }
        }
        return unsafe(kAXSubroleAttribute) { ($0 as? String).map { $0 != kAXSecureTextFieldSubrole } == true }
            || unsafe("AXProtectedContent") { $0 as? Bool == false }
    }

    static func value(_ el: AXUIElement) -> String? {
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, kAXValueAttribute as CFString, &v) == .success else { return nil }
        return v as? String
    }

    private static func field(_ el: AXUIElement) -> EditField? {
        guard let value = value(el) else { return nil }
        var placeholder: CFTypeRef?, count: CFTypeRef?
        AXUIElementCopyAttributeValue(el, kAXPlaceholderValueAttribute as CFString, &placeholder)
        AXUIElementCopyAttributeValue(el, kAXNumberOfCharactersAttribute as CFString, &count)
        return EditField(value: value, placeholder: placeholder as? String,
                         characterCount: (count as? NSNumber)?.intValue, selection: selection(el))
    }

    /// 光标位置（UTF-16 下标）
    private static func caret(_ el: AXUIElement) -> Int? {
        selection(el)?.location
    }

    static func selection(_ el: AXUIElement) -> NSRange? {
        var r: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, kAXSelectedTextRangeAttribute as CFString, &r) == .success,
              let r, CFGetTypeID(r) == AXValueGetTypeID() else { return nil }
        var range = CFRange()
        guard AXValueGetValue(r as! AXValue, .cfRange, &range) else { return nil }
        guard range.location >= 0, range.length >= 0 else { return nil }
        return NSRange(location: range.location, length: range.length)
    }
}

// MARK: - 存

enum EditLog {
    static var dir: URL { Settings.dir.appendingPathComponent("edits") }
    static var url: URL { dir.appendingPathComponent("edits.jsonl") }
    static let keepAudio = 300                 // 改过的录音最多另存这么多段
    static var dryRun = false                  // --edit-test 时只写日志，不进记录
    private static let queue = DispatchQueue(label: "nbime.edits")

    static func add(_ i: EditWatcher.Inserted, final: String) {
        let changed = Self.changed(typed: i.typed, final: final)
        let row: [String: Any] = [
            "time": ISO8601DateFormatter().string(from: Date()), "app": i.app, "audio": i.audio ?? "",
            "seconds": i.seconds, "recognized": i.recognized, "typed": i.typed,
            "final": String(final.prefix(2000)), "changed": changed,
        ]
        Log.w("改字记录 \(i.app)：" + (changed ? "「\(i.typed)」→「\(final.prefix(200))」" : "没改"))
        if dryRun { return }
        if changed, let audio = i.audio { History.markEdited(audio: audio, final: final) }
        queue.async {
            let fm = FileManager.default
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
            guard var line = try? JSONSerialization.data(withJSONObject: row, options: [.sortedKeys]) else { return }
            line.append(0x0a)
            if let h = try? FileHandle(forWritingTo: url) {
                h.seekToEndOfFile()
                h.write(line)
                try? h.close()
            } else {
                try? line.write(to: url)
            }
            // 改过的录音另存，评测要用；只留最近 300 段
            guard changed, let audio = i.audio else { return }
            try? fm.copyItem(at: Recordings.url(audio), to: dir.appendingPathComponent(audio))
            let all = ((try? fm.contentsOfDirectory(atPath: dir.path)) ?? []).filter { $0.hasSuffix(".wav") }.sorted()
            for old in all.dropLast(keepAudio) { try? fm.removeItem(at: dir.appendingPathComponent(old)) }
        }
    }

    /// 只差首尾的空白、换行不算改；只剩空白的是发出去了（旧记录里有这样记的），也不算
    static func changed(typed: String, final: String) -> Bool {
        let f = final.trimmingCharacters(in: .whitespacesAndNewlines)
        return !f.isEmpty && f != typed.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
