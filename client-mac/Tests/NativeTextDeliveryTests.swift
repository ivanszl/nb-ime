// 合成 AppKit 宿主，不激活窗口／发键／使用通用剪贴板。
// 使用 NSTextView 实际向 AX 导出的属性；只在测试边界做系统 IPC 同样的 NSRange→AXValue 桥接。
import Cocoa

@main enum NativeTextDeliveryTests {
    static var passed = 0, failed = 0

    static func check(_ value: Bool, _ label: String) {
        if value { passed += 1 } else { failed += 1; print("FAIL \(label)") }
    }

    static func exported(_ view: NSObject, key: String) -> (AXError, CFTypeRef?) {
        let name = NSAccessibility.Attribute(rawValue: key)
        guard view.accessibilityAttributeNames().contains(name) else { return (.attributeUnsupported, nil) }
        guard let value = view.accessibilityAttributeValue(name) else { return (.noValue, nil) }
        func axRange(_ ns: NSRange) -> AXValue {
            var r = CFRange(location: ns.location, length: ns.length)
            return AXValueCreate(.cfRange, &r)!
        }
        if key == kAXSelectedTextRangeAttribute, let v = value as? NSValue { return (.success, axRange(v.rangeValue)) }
        if key == kAXSelectedTextRangesAttribute, let list = value as? [NSValue] {
            return (.success, list.map { axRange($0.rangeValue) } as CFArray)
        }
        return (.success, value as AnyObject)
    }

    static func main() {
        _ = NSApplication.shared
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 440, height: 160),
                              styleMask: [.titled], backing: .buffered, defer: false)
        let editor = NSTextView(frame: window.contentView!.bounds)
        editor.allowsUndo = true
        editor.isRichText = true
        window.contentView!.addSubview(editor)
        window.makeFirstResponder(editor)
        var fixtureFocus = true, mutations = 0, attempts = 0
        let owned = AXUIElementCreateApplication(getpid())
        let identity = NativeTextDelivery.Identity(pid: getpid(), window: owned, element: owned)

        func capture(_ afterWrite: @escaping () -> Void = {}) -> NativeTextDelivery? {
            NativeTextDelivery(identity: identity, read: {
                NativeTextDelivery.state(attribute: { exported(editor, key: $0) },
                                         writable: { editor.accessibilityIsAttributeSettable(.selectedText) })
            }, isFocused: { fixtureFocus }, replaceSelection: { text in
                mutations += 1
                editor.setAccessibilitySelectedText(text)
                afterWrite()
            })
        }

        var receipt: (String, Int)?
        func submit(_ delivery: NativeTextDelivery, _ text: String) -> NativeTextDelivery.Result {
            receipt = nil
            return delivery.send(text, valid: { true }, attempted: { attempts += 1 },
                                 confirmed: { receipt = ($0, $1) })
        }
        let initial = "A原来Z"
        editor.string = initial
        editor.textStorage?.addAttribute(.foregroundColor, value: NSColor.blue, range: NSRange(location: 0, length: 1))
        editor.textStorage?.addAttribute(.underlineStyle, value: 1, range: NSRange(location: 3, length: 1))
        editor.setSelectedRange(NSRange(location: 1, length: 2))
        let original = NSAttributedString(attributedString: editor.attributedString())
        let text = "中👩🏽‍💻e\u{0301}\n第二行"
        guard let selected = capture() else { print("FAIL: NSTextView exported capability"); exit(1) }
        check(selected.textBeforeSelection.isEmpty, "selected text never used as punctuation prefix")
        check(submit(selected, text) == .confirmed, "confirmed selection replacement")
        let expected = "A" + text + "Z"
        check(editor.string.utf16.elementsEqual(expected.utf16), "exact Unicode and newline in NSTextView")
        check(receipt?.0.utf16.elementsEqual(expected.utf16) == true && receipt?.1 == 1 + text.utf16.count,
              "exact value and UTF-16 caret receipt")
        check(editor.selectedRange() == NSRange(location: 1 + text.utf16.count, length: 0), "real caret after insertion")
        let styled = editor.attributedString()
        check((styled.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor) == .blue, "prefix color")
        check((styled.attribute(.underlineStyle, at: styled.length - 1, effectiveRange: nil) as? Int) == 1, "suffix underline")
        check(editor.undoManager?.canUndo == true, "undo command available")
        editor.undoManager?.undo()
        check(editor.attributedString().isEqual(to: original), "one undo restores original text and formatting")
        let selectionAfterUndo = editor.selectedRange()
        editor.setSelectedRange(NSRange(location: 1, length: 2))
        editor.insertText(text, replacementRange: editor.selectedRange())
        editor.undoManager?.undo()
        check(editor.selectedRange() == selectionAfterUndo, "undo caret matches regular AppKit insertion")

        editor.setSelectedRange(NSRange(location: 1, length: 0))
        let first = capture()!, second = capture()!
        check(first.textBeforeSelection == "A", "prefix at anchored caret")
        check(submit(first, "甲") == .confirmed, "first overlapping sentence")
        let firstReceipt = receipt!
        check(submit(second, "乙") == .notSent, "stale origin cannot insert")
        let next = second.following(first, confirmedValue: firstReceipt.0, caret: firstReceipt.1)
        check(next != nil, "same original editor/range and exact confirmed successor")
        check(next.map { submit($0, "乙") } == .confirmed && editor.string == "A甲乙原来Z", "ordered overlapping sentences")

        editor.setSelectedRange(NSRange(location: 0, length: 0))
        check(second.following(first, confirmedValue: firstReceipt.0, caret: firstReceipt.1) == nil,
              "later caret change refuses continuation")
        let stale = capture()!
        editor.insertText("手", replacementRange: editor.selectedRange())
        editor.setSelectedRange(NSRange(location: 0, length: 0))
        let beforeBlocked = mutations
        check(submit(stale, "取消") == .notSent && mutations == beforeBlocked, "edited value at same caret refuses")
        let focusChange = capture()!
        fixtureFocus = false
        check(submit(focusChange, "取消") == .notSent && mutations == beforeBlocked, "focus moved before editing refuses")
        fixtureFocus = true
        let uncertain = capture { fixtureFocus = false }!
        check(submit(uncertain, "待核对") == .unconfirmed && receipt == nil, "post-write focus loss is uncertain")
        check(mutations == beforeBlocked + 1 && attempts == mutations && editor.string.hasPrefix("待核对手"),
              "uncertain result modifies host exactly once")
        fixtureFocus = true
        let newInput = capture()!
        var allowedBeforeWrite = true
        let anchored = newInput.send("继续", valid: { allowedBeforeWrite }, attempted: { allowedBeforeWrite = false },
                                     confirmed: { _, _ in })
        check(anchored == .confirmed, "receipt survives consumed precondition")

        let secure = NSSecureTextField(frame: .zero)
        secure.stringValue = "fixture"
        window.contentView!.addSubview(secure)
        let secureCell = NSAccessibility.unignoredDescendant(of: secure) as! NSObject
        var bodyReads = 0
        let secureOrigin = NativeTextDelivery.state(attribute: { key in
            if key == kAXValueAttribute { bodyReads += 1 }
            return exported(secureCell, key: key)
        }, writable: { true })
        check(secureOrigin == nil && bodyReads == 0, "real secure field refused before body")
        let ordinary = NSTextField(frame: NSRect(x: 0, y: 0, width: 100, height: 22))
        ordinary.stringValue = "左旧右"
        window.contentView!.addSubview(ordinary)
        window.makeFirstResponder(ordinary)
        ordinary.selectText(nil)
        ordinary.currentEditor()?.selectedRange = NSRange(location: 1, length: 1)
        let fieldCell = NSAccessibility.unignoredDescendant(of: ordinary) as! NSObject
        let protectedSubrole = exported(secureCell, key: kAXSubroleAttribute)
        check(protectedSubrole.1 as? String == kAXSecureTextFieldSubrole, "secure field exports secure subrole")
        var fieldWrites = 0
        let fieldDestination = NativeTextDelivery(read: {
            NativeTextDelivery.state(attribute: { exported(fieldCell, key: $0) },
                                     writable: { fieldCell.accessibilityIsAttributeSettable(.selectedText) })
        }, replaceSelection: { text in
            fieldWrites += 1
            fieldCell.accessibilitySetValue(text, forAttribute: .selectedText)
        })
        check(fieldDestination.map { submit($0, "两\n行") } == .unsupported && fieldWrites == 0,
              "single-line field rejects newline without any write")
        check(fieldDestination.map { submit($0, "🦋") } == .confirmed && fieldWrites == 1 && ordinary.stringValue == "左🦋右",
              "same single-line field accepts exact selected Unicode replacement")
        let appField = NativeTextDelivery.state(attribute: { exported(fieldCell, key: $0) }, writable: { true },
                                                textEvents: true, fieldEditorAcceptsTextLines: true)
        check(appField?.multiline == true, "known Flutter field editor can accept text lines despite AXTextField role")
        func refused(_ key: String, _ result: (AXError, CFTypeRef?), writable: Bool = true) -> Bool {
            var readBody = false
            let state = NativeTextDelivery.state(attribute: { requested in
                if requested == kAXValueAttribute { readBody = true }
                return requested == key ? result : exported(editor, key: requested)
            }, writable: { writable })
            return state == nil && !readBody
        }
        check(refused("AXProtectedContent", (.success, kCFBooleanTrue)), "protected field")
        check(refused(kAXSubroleAttribute, (.cannotComplete, nil)), "security metadata timed out")
        check(refused(kAXEnabledAttribute, (.success, kCFBooleanFalse)), "disabled field")
        check(refused("", (.noValue, nil), writable: false), "non-writable selection")
        check(refused(kAXSelectedTextRangesAttribute, (.success, [] as CFArray)), "ambiguous selections")
        check(NativeTextDelivery.State(value: "🙂", selection: NSRange(location: 1, length: 0)) == nil, "split surrogate boundary")

        let mixed = "0123456789中英👩🏽‍💻e\u{301}AA\n下一行"
        check(NativeTextDelivery.isTextPayload(mixed, allowsLineBreaks: true),
              "multiline Unicode can be one editor transaction")
        check(!NativeTextDelivery.isTextPayload(mixed, allowsLineBreaks: false),
              "unidentified text fields cannot receive line breaks")
        check(["\n", "\r", "\t", "a\u{1b}", "a\u{f700}"].allSatisfy {
            !NativeTextDelivery.isTextPayload($0, allowsLineBreaks: true)
        }, "reject command characters and solitary newline without sending")
        check(NativeTextDelivery.isWebComposer(classes: ["ProseMirror"], identifier: nil) &&
              !NativeTextDelivery.isWebComposer(classes: [], identifier: nil),
              "multiline web editor requires positive identity")
        let eventPair = NativeTextDelivery.textKeyEvents(for: mixed)
        check(eventPair?.0.type == .keyDown && eventPair?.1.type == .keyUp,
              "one key-down and one key-up per sentence")
        let events = eventPair.map { [$0.0, $0.1] } ?? []
        check(events.count == 2 && events.allSatisfy { $0.getIntegerValueField(.keyboardEventKeycode) == 0 },
              "both events use the non-Return physical key")
        let modifiers: CGEventFlags = [.maskCommand, .maskAlternate, .maskControl, .maskShift, .maskSecondaryFn]
        check(events.count == 2 && events.allSatisfy { $0.flags.intersection(modifiers).isEmpty },
              "both events have no shortcut modifiers")
        check(events.count == 2 && events.allSatisfy { $0.getIntegerValueField(.eventSourceUserData) == 0x4E425458 },
              "both events tagged for hotkey passthrough")
        // AppKit 的 keyUp.characters 是键位字符，文字输入取 keyDown.characters。
        check(eventPair.flatMap { NSEvent(cgEvent: $0.0)?.characters }?.utf16.elementsEqual(mixed.utf16) == true,
              "key-down carries the exact Unicode string")
        func eventState() -> NativeTextDelivery.State? {
            NativeTextDelivery.State(value: editor.string, selection: editor.selectedRange())
        }
        editor.string = "前替换后"
        editor.setSelectedRange(NSRange(location: 1, length: 2))
        var directCalls = 0, emitted = [String]()
        let eventDestination = NativeTextDelivery(read: eventState, typeText: { part in
            emitted.append(part)
            editor.insertText(part, replacementRange: editor.selectedRange())
            return true
        }, replaceSelection: { _ in directCalls += 1 })!
        let beforeEvents = attempts
        check(submit(eventDestination, mixed) == .confirmed && editor.string == "前" + mixed + "后" &&
              emitted == [mixed] && attempts == beforeEvents + 1 && directCalls == 0,
              "text input route replaces selection once in a single transaction")
        func emptyLine(_ isWebComposer: Bool, retainsLine: Bool) -> NativeTextDelivery {
            editor.string = "\n"
            editor.setSelectedRange(NSRange(location: 0, length: 0))
            return NativeTextDelivery(read: eventState, typeText: { text in
                editor.string = retainsLine ? text + "\n" : text
                editor.setSelectedRange(NSRange(location: text.utf16.count, length: 0))
                return true
            }, webEmptyLine: isWebComposer, replaceSelection: { _ in directCalls += 1 })!
        }
        check(submit(emptyLine(true, retainsLine: false), mixed) == .confirmed && receipt?.0 == mixed,
              "empty web paragraph can lose its AX sentinel; receipt uses actual value")
        check(submit(emptyLine(true, retainsLine: true), mixed) == .confirmed && receipt?.0 == mixed + "\n",
              "retained web sentinel remains part of the receipt")
        check(submit(emptyLine(false, retainsLine: false), mixed) == .unconfirmed,
              "a real newline outside this editor cannot silently disappear")
        editor.string = ""
        editor.setSelectedRange(NSRange(location: 0, length: 0))
        let movedCaret = NativeTextDelivery(read: eventState, typeText: { text in
            editor.string = text
            editor.setSelectedRange(NSRange(location: 1, length: 0))
            return true
        }, replaceSelection: { _ in directCalls += 1 })!
        check(submit(movedCaret, mixed) == .contentConfirmed && receipt == nil,
              "exact changed content with an unexpected caret has no continuation receipt")
        editor.string = "原句"
        editor.setSelectedRange(NSRange(location: 0, length: 2))
        let unchanged = NativeTextDelivery(read: eventState, typeText: { _ in true },
                                           replaceSelection: { _ in directCalls += 1 })!
        check(submit(unchanged, "原句") == .unconfirmed && receipt == nil,
              "matching old text cannot attest to a replacement without caret evidence")
        editor.string = "原"
        editor.setSelectedRange(NSRange(location: 1, length: 0))
        emitted = []
        let changed = NativeTextDelivery(read: eventState, typeText: { part in
            emitted.append(part)
            editor.string = "其他会话"
            return true
        }, replaceSelection: { _ in directCalls += 1 })!
        check(submit(changed, mixed) == .unconfirmed && emitted == [mixed] && directCalls == 0,
              "unconfirmed delivery never repeats or falls back")
        editor.setSelectedRange(NSRange(location: 0, length: 0))
        let unavailable = NativeTextDelivery(read: eventState, typeText: { _ in false },
                                             replaceSelection: { _ in directCalls += 1 })!
        let beforeFailure = attempts
        check(submit(unavailable, "未发") == .notSent && attempts == beforeFailure && directCalls == 0,
              "failed event allocation before posting remains unsent")
        let secureEvent = NativeTextDelivery.state(attribute: { key in
            if key == kAXValueAttribute { bodyReads += 1 }
            return exported(secureCell, key: key)
        }, writable: { true }, textEvents: true)
        check(secureEvent == nil && bodyReads == 0, "event route rejects secure field before reading")
        check(PasteTarget(pid: 9, bundleID: "com.openai.codex").editorHost == "codex" &&
              PasteTarget(pid: 9, bundleID: "com.newbaselab.clawchattest").editorHost == "clawchat" &&
              PasteTarget(pid: 9, bundleID: "com.clawling.clawchat").editorHost == "clawchat" &&
              PasteTarget(pid: 9, bundleID: "com.apple.Terminal").editorHost == nil, "event hosts use exact bundle identifiers")
        withExtendedLifetime(window) {}
        print("NativeTextDelivery: \(passed) passed, \(failed) failed")
        exit(failed == 0 ? 0 : 1)
    }
}
