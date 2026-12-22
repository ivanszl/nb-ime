import Cocoa

// 只生成非激活面板里的富文本。投递只取草稿原始字符串，绝不把删除线内容带入宿主。
enum SelectionPreview {
    static let accent = UI.dynamic(light: NSColor(hex: 0x165FBC), dark: NSColor(hex: 0x87BCFF))

    // 默认完整朗读改稿。详细对照才插入被删除的原字。
    static func text(_ value: String, comparedTo source: String? = nil, showDeletions: Bool = false) -> NSAttributedString {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 4
        paragraph.lineBreakMode = .byWordWrapping
        let output = NSMutableAttributedString()
        func append(_ part: String, added: Bool? = nil) {
            guard !part.isEmpty, added != false || showDeletions else { return }
            var attributes: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 16), .foregroundColor: UI.titleInk, .paragraphStyle: paragraph
            ]
            if added == true {
                attributes[.font] = NSFont.systemFont(ofSize: 16, weight: .semibold)
                attributes[.foregroundColor] = accent
                if showDeletions || NSWorkspace.shared.accessibilityDisplayShouldDifferentiateWithoutColor {
                    attributes[.underlineStyle] = NSUnderlineStyle.single.rawValue
                }
            } else if added == false {
                attributes[.foregroundColor] = UI.mutedInk
                attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
            }
            output.append(NSAttributedString(string: part, attributes: attributes))
        }
        guard let source, source != value else { append(value); return output }
        let old = Array(source), new = Array(value)
        // 避免在主线程对长文或大段重写做高开销的逐字比较。
        if old.count + new.count > 900 {
            let prefix = zip(old, new).prefix(while: { $0 == $1 }).count
            let suffix = zip(old.dropFirst(prefix).reversed(), new.dropFirst(prefix).reversed()).prefix(while: { $0 == $1 }).count
            // 整段重写时保留正文色，避免把几屏文字都染蓝。
            if !showDeletions && prefix + suffix < new.count / 2 { append(value); return output }
            append(String(old.prefix(prefix)))
            append(String(old.dropFirst(prefix).dropLast(suffix)), added: false)
            append(String(new.dropFirst(prefix).dropLast(suffix)), added: true)
            append(String(old.suffix(suffix)))
            return output
        }
        var removed = Set<Int>(), inserted = Set<Int>()
        for change in new.difference(from: old) {
            switch change {
            case .remove(let i, _, _): removed.insert(i)
            case .insert(let j, _, _): inserted.insert(j)
            }
        }
        if !showDeletions && inserted.count * 2 > new.count { append(value); return output }
        var i = 0, j = 0
        while i < old.count || j < new.count {
            if removed.contains(i) { append(String(old[i]), added: false); i += 1 }
            else if inserted.contains(j) { append(String(new[j]), added: true); j += 1 }
            else { append(String(new[j])); i += 1; j += 1 }
        }
        return output
    }
}
