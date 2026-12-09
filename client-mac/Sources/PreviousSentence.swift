// 前句只来自已读回的粘贴。可复用的聊天窗口和输入元素还需要可辨认的文档或会话标识。
import Cocoa
import CryptoKit

struct SentenceTarget: Equatable {
    let element: AXUIElement
    let window: AXUIElement
    let document: SHA256.Digest

    static func capture(_ focus: PasteFocus?) -> Self? {
        guard let focus, focus.native != nil, !focus.target.isRustDesk, let element = focus.element,
              focus.target == PasteTarget.frontmost(), let current = EditWatcher.focused(),
              CFEqual(current, element), !EditWatcher.isSecure(element) else { return nil }
        func attribute(_ el: AXUIElement, _ key: String) -> CFTypeRef? {
            var value: CFTypeRef?
            guard AXUIElementCopyAttributeValue(el, key as CFString, &value) == .success else { return nil }
            return value
        }
        func node(_ el: AXUIElement, _ key: String) -> AXUIElement? {
            guard let v = attribute(el, key), CFGetTypeID(v) == AXUIElementGetTypeID() else { return nil }
            return (v as! AXUIElement)
        }
        let role = EditWatcher.role(element)
        let subrole = attribute(element, kAXSubroleAttribute) as? String
        guard role == "AXTextArea" || (role == "AXTextField" && subrole != nil),
              subrole != kAXSecureTextFieldSubrole, attribute(element, "AXProtectedContent") as? Bool != true,
              let window = node(element, kAXWindowAttribute) else { return nil }
        func target(_ url: URL) -> Self {
            Self(element: element, window: window, document: SHA256.hash(data: Data(url.absoluteString.utf8)))
        }
        if focus.target.bundleID == "com.apple.TextEdit",
           let doc = attribute(window, kAXDocumentAttribute) as? String,
           let url = URL(string: doc), url.isFileURL, !url.path.isEmpty { return target(url) }

        var ancestor = node(element, kAXParentAttribute)
        for _ in 0..<16 {
            guard let el = ancestor, !CFEqual(el, window) else { break }
            if EditWatcher.role(el) == "AXWebArea" {
                guard let url = attribute(el, kAXURLAttribute) as? URL, isConversation(url) else { return nil }
                return target(url)
            }
            ancestor = node(el, kAXParentAttribute)
        }
        return nil
    }

    static func isConversation(_ url: URL) -> Bool {
        let parts = url.pathComponents
        return url.scheme == "https" && url.host == "chatgpt.com" && parts.count == 3
            && parts[1] == "c" && UUID(uuidString: parts[2]) != nil
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        CFEqual(lhs.element, rhs.element) && CFEqual(lhs.window, rhs.window) && lhs.document == rhs.document
    }
}

struct SentencePosition: Equatable {
    let target: SentenceTarget
    let caret: Int
    let digest: SHA256.Digest

    init(target: SentenceTarget, value: String, caret: Int) {
        self.target = target
        self.caret = caret
        digest = SHA256.hash(data: Data(value.utf8))
    }

    static func read(_ target: SentenceTarget) -> Self? {
        guard !EditWatcher.isSecure(target.element), let range = EditWatcher.selection(target.element), range.length == 0,
              let value = EditWatcher.value(target.element), value.utf16.count <= 32768,
              range.location <= value.utf16.count else { return nil }
        return Self(target: target, value: value, caret: range.location)
    }
}

final class PreviousSentence {
    private(set) var round: UUID?
    private(set) var target: SentenceTarget?
    private var reference: (text: String, position: SentencePosition)?
    private var confirmedAt: TimeInterval?
    private var expiry: DispatchWorkItem?

    func clear() {
        expiry?.cancel()
        expiry = nil
        round = nil
        target = nil
        reference = nil
        confirmedAt = nil
    }

    func begin(_ id: UUID, target next: SentenceTarget?, pressed: TimeInterval,
               position: (SentenceTarget) -> SentencePosition? = SentencePosition.read) {
        let saved = reference
        let stamp = confirmedAt
        clear()
        guard let next else { return }
        round = id
        target = next
        if let stamp, (0...20).contains(pressed - stamp), let saved, saved.position.target == next,
           position(next) == saved.position { reference = saved }
    }

    func posted(_ id: UUID) {
        if round == id { reference = nil }
    }

    func observed(_ id: UUID, text: String, position: SentencePosition, now: TimeInterval) {
        guard round == id, target == position.target else { return }
        let endings: Set<Character> = ["。", "！", "？", ".", "!", "?"]
        let closers: Set<Character> = ["」", "』", "”", "’", "）", ")", "】", "》", "\""]
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        func isEnd(_ character: Character) -> Bool { endings.contains(character) || character.isNewline }
        guard let lastWord = trimmed.lastIndex(where: { !isEnd($0) && !closers.contains($0) }) else { clear(); return }
        let start = trimmed[..<lastWord].lastIndex(where: isEnd).map { trimmed.index(after: $0) } ?? trimmed.startIndex
        let sentence = String(trimmed[start...].suffix(80))
        reference = (sentence, position)
        confirmedAt = now
        let timer = DispatchWorkItem { [weak self] in
            if self?.round == id { self?.clear() }
        }
        expiry = timer
        DispatchQueue.main.asyncAfter(deadline: .now() + 20, execute: timer)
    }

    func text(for id: UUID, at position: @autoclosure () -> SentencePosition?) -> String? {
        guard round == id, confirmedAt == nil, let reference else { return nil }
        guard position() == reference.position else { self.reference = nil; return nil }
        return reference.text
    }
}
