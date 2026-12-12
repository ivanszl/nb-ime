// 设置窗口、引导窗口共用的极简设计系统与小部件：分组底色、清晰字阶、键帽与闭包回调。

import Cocoa

enum UI {
    static func dynamic(light: NSColor, dark: NSColor) -> NSColor {
        NSColor(name: nil) { $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light }
    }

    // MARK: 用相邻表面的明度区分侧栏、画布与分组
    static let windowBG = dynamic(light: NSColor(hex: 0xF6F7F9), dark: NSColor(hex: 0x1C1D21))
    static let sidebarBG = dynamic(light: NSColor(hex: 0xEEF0F4), dark: NSColor(hex: 0x15161A))
    static let cardBG = dynamic(light: .white, dark: NSColor(hex: 0x27292F))
    static let cardBorder = dynamic(light: NSColor(hex: 0xE5E7EB), dark: NSColor(white: 1, alpha: 0.09))
    static let hairline = dynamic(light: NSColor(hex: 0xECEEF2), dark: NSColor(white: 1, alpha: 0.08))
    static let rowDivider = dynamic(light: NSColor(hex: 0xE7E9ED), dark: NSColor(white: 1, alpha: 0.065))
    static let wellBG = dynamic(light: NSColor(hex: 0xF6F7F9), dark: NSColor(hex: 0x16181D))
    static let groupBG = dynamic(light: NSColor(hex: 0xF6F7F9), dark: NSColor(white: 1, alpha: 0.05))
    static let groupEdge = cardBorder
    static let chipBG = dynamic(light: .white, dark: NSColor(white: 1, alpha: 0.08))
    static let titleInk = dynamic(light: NSColor(hex: 0x111318), dark: NSColor(hex: 0xF3F4F6))
    static let mutedInk = dynamic(light: NSColor(hex: 0x6B7280), dark: NSColor(hex: 0x9CA3AF))
    static let subtleInk = dynamic(light: NSColor(hex: 0x9CA3AF), dark: NSColor(hex: 0x6B7280))
    static let green = NSColor(hex: 0x30d158), orange = NSColor(hex: 0xff9f0a)

    static func label(_ s: String, size: CGFloat = 13, weight: NSFont.Weight = .regular, color: NSColor = titleInk) -> NSTextField {
        let l = NSTextField(labelWithString: s)
        l.font = .systemFont(ofSize: size, weight: weight)
        l.textColor = color
        return l
    }

    static func wrapping(_ s: String, size: CGFloat = 12, color: NSColor = mutedInk, width: CGFloat) -> NSTextField {
        let l = NSTextField(wrappingLabelWithString: s)
        l.font = .systemFont(ofSize: size)
        l.textColor = color
        l.preferredMaxLayoutWidth = width
        l.isSelectable = false
        return l
    }

    static func sectionTitle(_ s: String) -> NSView {
        pad(label(s, size: 13.5, weight: .semibold, color: titleInk), NSEdgeInsets(top: 0, left: 2, bottom: 0, right: 0))
    }

    static func footnote(_ s: String, width: CGFloat = 520) -> NSView {
        pad(wrapping(s, size: 11.5, color: subtleInk, width: width), NSEdgeInsets(top: 0, left: 2, bottom: 0, right: 2))
    }

    static func pad(_ v: NSView, _ e: NSEdgeInsets) -> NSView {
        let box = NSView()
        v.translatesAutoresizingMaskIntoConstraints = false
        box.addSubview(v)
        NSLayoutConstraint.activate([
            v.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: e.left),
            v.trailingAnchor.constraint(lessThanOrEqualTo: box.trailingAnchor, constant: -e.right),
            v.topAnchor.constraint(equalTo: box.topAnchor, constant: e.top),
            v.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -e.bottom),
        ])
        return box
    }

    static func vstack(_ views: [NSView], spacing: CGFloat, align: NSLayoutConstraint.Attribute = .leading) -> NSStackView {
        let s = NSStackView(views: views)
        s.orientation = .vertical
        s.alignment = align
        s.spacing = spacing
        return s
    }

    static func hstack(_ views: [NSView], spacing: CGFloat) -> NSStackView {
        let s = NSStackView(views: views)
        s.orientation = .horizontal
        s.alignment = .centerY
        s.spacing = spacing
        return s
    }

    // 设置行只保留一个标题，补充信息供悬停和辅助功能读取。
    static func row(_ title: String, _ detail: String? = nil, _ accessory: NSView) -> NSView {
        let name = label(title, size: 13)
        name.setContentCompressionResistancePriority(.required, for: .horizontal)
        accessory.setAccessibilityLabel(title)
        accessory.setAccessibilityHelp(detail)
        let gap = NSView()
        gap.setContentHuggingPriority(.init(1), for: .horizontal)
        let row = hstack([name, gap, accessory], spacing: 10)
        row.toolTip = detail
        if let toggle = accessory as? NSSwitch {
            name.addGestureRecognizer(NSClickGestureRecognizer(target: toggle, action: #selector(NSControl.performClick(_:))))
        }
        row.edgeInsets = NSEdgeInsets(top: 12, left: 18, bottom: 12, right: 18)
        row.heightAnchor.constraint(greaterThanOrEqualToConstant: 54).isActive = true
        return row
    }

    static func disclosure(_ title: String, content: NSView) -> NSButton {
        content.isHidden = true
        let button = NSButton(title: title, target: nil, action: nil)
        button.bezelStyle = .inline
        button.isBordered = false
        button.imagePosition = .imageLeading
        button.font = .systemFont(ofSize: 13, weight: .medium)
        button.contentTintColor = mutedInk
        func update(_ b: NSButton) {
            b.image = NSImage(systemSymbolName: content.isHidden ? "chevron.right" : "chevron.down",
                              accessibilityDescription: content.isHidden ? "展开" : "收起")
            b.setAccessibilityExpanded(!content.isHidden)
        }
        button.onAction { sender in
            content.isHidden.toggle()
            update(sender as! NSButton)
        }
        update(button)
        return button
    }

    static func button(_ title: String, primary: Bool = false, _ f: @escaping () -> Void) -> NSButton {
        let b = NSButton(title: title, target: nil, action: nil)
        b.bezelStyle = .rounded
        b.controlSize = .regular
        if primary { b.keyEquivalent = "\r"; b.bezelColor = .controlAccentColor }
        b.onAction { _ in f() }
        return b
    }

    static func toggle(_ on: Bool, _ f: @escaping (Bool) -> Void) -> NSSwitch {
        let s = NSSwitch()
        s.controlSize = .small
        s.state = on ? .on : .off
        s.onAction { f(($0 as! NSSwitch).state == .on) }
        return s
    }

    static func segmented(_ labels: [String], selected: Int, _ f: @escaping (Int) -> Void) -> NSSegmentedControl {
        let s = NSSegmentedControl(labels: labels, trackingMode: .selectOne, target: nil, action: nil)
        for (i, label) in labels.enumerated() where label.count <= 2 { s.setWidth(42, forSegment: i) }
        s.selectedSegment = selected
        s.controlSize = .regular
        s.onAction { f(($0 as! NSSegmentedControl).selectedSegment) }
        return s
    }
}

// MARK: - 设置分组：底色区分层次，分隔线与行标题对齐

final class GroupView: NSView {
    let stack = NSStackView()
    var fillColor: NSColor = UI.cardBG { didSet { needsDisplay = true } }

    init(_ rows: [NSView], fill: NSColor = UI.cardBG) {
        self.fillColor = fill
        super.init(frame: .zero)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 0
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        for r in rows { add(r) }
    }

    required init?(coder: NSCoder) { fatalError() }

    func add(_ r: NSView) {
        stack.addArrangedSubview(r)
        r.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
    }

    override var isFlipped: Bool { true }

    override func draw(_ dirty: NSRect) {
        let p = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 10, yRadius: 10)
        fillColor.setFill()
        p.fill()
        if NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast {
            NSColor.separatorColor.setStroke()
            p.lineWidth = 1
            p.stroke()
        }
        UI.rowDivider.setFill()
        for v in stack.arrangedSubviews.filter({ !$0.isHidden }).dropFirst() {
            let y = convert(v.frame, from: stack).minY
            NSRect(x: 18, y: y, width: max(0, bounds.width - 36), height: 1 / (window?.backingScaleFactor ?? 2)).fill()
        }
    }

    override func layout() {
        super.layout()
        needsDisplay = true
    }
}

// MARK: - 键帽：「⌥ 右 Option」

final class KeyCap: NSView {
    var text: String { didSet { invalidateIntrinsicContentSize(); needsDisplay = true } }
    var font: NSFont { didSet { invalidateIntrinsicContentSize(); needsDisplay = true } }
    var recording = false { didSet { needsDisplay = true } }
    var pad: CGFloat

    init(_ text: String, size: CGFloat = 11, pad: CGFloat = 6) {
        self.text = text
        self.font = .systemFont(ofSize: size, weight: .medium)
        self.pad = pad
        super.init(frame: .zero)
        setContentHuggingPriority(.required, for: .horizontal)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: NSSize {
        let s = (text as NSString).size(withAttributes: [.font: font])
        return NSSize(width: ceil(s.width) + pad * 2, height: ceil(s.height) + pad * 0.6 + 2)
    }

    override func draw(_ dirty: NSRect) {
        let r = bounds.insetBy(dx: 0.5, dy: 0.5)
        let radius = min(7, r.height * 0.28)
        let p = NSBezierPath(roundedRect: r, xRadius: radius, yRadius: radius)
        if recording {
            NSColor.controlAccentColor.withAlphaComponent(0.28).setStroke()
            let halo = NSBezierPath(roundedRect: bounds.insetBy(dx: -2, dy: -2), xRadius: radius + 3, yRadius: radius + 3)
            halo.lineWidth = 2.5
            halo.stroke()
        }
        UI.wellBG.setFill()
        p.fill()
        (recording ? NSColor.controlAccentColor : UI.cardBorder).setStroke()
        p.lineWidth = 0.75
        p.stroke()
        let color: NSColor = recording ? .controlAccentColor : UI.titleInk
        let a: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
        let s = (text as NSString).size(withAttributes: a)
        (text as NSString).draw(at: NSPoint(x: (bounds.width - s.width) / 2, y: (bounds.height - s.height) / 2), withAttributes: a)
    }
}

// MARK: - 控件用闭包回调

private final class ActionBox: NSObject {
    let f: (NSControl) -> Void
    init(_ f: @escaping (NSControl) -> Void) { self.f = f }
    @objc func run(_ sender: NSControl) { f(sender) }
}

private var actionKey = 0

extension NSControl {
    func onAction(_ f: @escaping (NSControl) -> Void) {
        let box = ActionBox(f)
        objc_setAssociatedObject(self, &actionKey, box, .OBJC_ASSOCIATION_RETAIN)
        target = box
        action = #selector(ActionBox.run(_:))
    }
}
