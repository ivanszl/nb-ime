import Cocoa

enum CapsuleSkin: String, CaseIterable {
    case antigravity, ghost, intelligence, glass, minimal

    init(storedValue: String?) {
        self = storedValue.flatMap(Self.init(rawValue:)) ?? .intelligence
    }

    /// 常驻桌面伴侣形态：平时留在固定角落轻呼吸互动，可拖动与右键唤出菜单，说话时原地吐出气泡。
    var isPersistentCompanion: Bool { self == .ghost }

    var title: String {
        switch self {
        case .antigravity: return "Antigravity"
        case .ghost: return "小幽灵"
        case .intelligence: return "AI 流光"
        case .glass: return "通透玻璃"
        case .minimal: return "极简平面"
        }
    }

    var detail: String {
        switch self {
        case .antigravity: return "收音时，多彩光晕随音量从中央向两侧扩散"
        case .ghost: return "常驻桌角的极简小幽灵，纯图形表达收音、思考与完成，可拖动与右键菜单"
        case .intelligence: return "连续环绕光学流光与柔晕，层次清晰醒目"
        case .glass: return "真实磨砂玻璃与菲涅尔高光边，清透且主次分明"
        case .minimal: return "1px 精密轮廓与微雕比例，纯色平面安静利落"
        }
    }

    var rowHeight: CGFloat {
        switch self {
        case .minimal: return 28
        case .antigravity, .glass: return 40
        case .intelligence: return 44
        case .ghost: return 76
        }
    }

    var lineHeight: CGFloat {
        switch self {
        case .minimal: return 18
        case .antigravity, .ghost: return 22
        case .glass: return 23
        case .intelligence: return 25
        }
    }

    var expandedWidth: CGFloat {
        switch self {
        case .minimal: return 300
        case .glass: return 360
        case .ghost: return 364
        case .antigravity: return 372
        case .intelligence: return 396
        }
    }

    var radius: CGFloat {
        switch self {
        case .minimal: return 8
        case .ghost: return 14
        case .antigravity, .glass, .intelligence: return rowHeight / 2
        }
    }

    var inset: CGFloat {
        switch self {
        case .minimal: return 12
        case .antigravity, .ghost: return 16
        case .glass: return 18
        case .intelligence: return 20
        }
    }

    var topInset: CGFloat {
        switch self {
        case .minimal: return 11
        case .antigravity, .ghost: return 14
        case .glass: return 15
        case .intelligence: return 16
        }
    }

    /// 展开态最后一行文字与底部状态行之间的呼吸间距
    var previewBottomGap: CGFloat {
        switch self {
        case .minimal: return 6
        case .antigravity, .ghost: return 10
        case .glass, .intelligence: return 8
        }
    }

    /// 严格同心左边距：非极简皮肤与上下 (rowHeight - badgeSize) / 2 保持一致，极简与右边距对称。
    var badgeX: CGFloat {
        switch self {
        case .minimal: return 10
        case .ghost: return 11
        case .antigravity, .glass, .intelligence: return 8
        }
    }

    var badgeSize: CGFloat {
        switch self {
        case .minimal: return 14
        case .glass, .antigravity: return 24
        case .intelligence: return 28
        case .ghost: return 36
        }
    }

    var contentX: CGFloat {
        if self == .ghost { return 70 }
        return badgeX + badgeSize + (self == .minimal ? 7 : 10)
    }

    var trailingInset: CGFloat {
        switch self {
        case .minimal: return 10
        case .antigravity, .ghost: return 14
        case .glass, .intelligence: return 16
        }
    }

    var waveWidth: CGFloat {
        switch self {
        case .minimal: return 68
        case .antigravity: return 0
        case .ghost: return 92
        case .glass: return 112
        case .intelligence: return 116
        }
    }

    var textFont: NSFont {
        switch self {
        case .minimal: return .systemFont(ofSize: 12, weight: .regular)
        case .antigravity, .ghost: return .systemFont(ofSize: 14.5, weight: .medium)
        case .glass: return .systemFont(ofSize: 15, weight: .medium)
        case .intelligence: return .systemFont(ofSize: 15.5, weight: .medium)
        }
    }

    var messageFont: NSFont {
        switch self {
        case .minimal: return .systemFont(ofSize: 11.5, weight: .medium)
        case .antigravity, .ghost, .glass, .intelligence: return .systemFont(ofSize: 13, weight: .medium)
        }
    }

    var smallFont: NSFont {
        switch self {
        case .minimal: return .systemFont(ofSize: 10.5)
        case .antigravity, .ghost, .glass, .intelligence: return .systemFont(ofSize: 12)
        }
    }

    var timeFont: NSFont {
        switch self {
        case .minimal: return .monospacedDigitSystemFont(ofSize: 10.5, weight: .regular)
        case .antigravity, .ghost: return .monospacedDigitSystemFont(ofSize: 11.5, weight: .medium)
        case .glass: return .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        case .intelligence: return .monospacedDigitSystemFont(ofSize: 12.5, weight: .regular)
        }
    }

    var hasPanelShadow: Bool { self != .minimal && self != .ghost }

    // MARK: - 颜色系统

    struct GooglePalette {
        let blue: NSColor
        let red: NSColor
        let yellow: NSColor
        let green: NSColor
        let ink: NSColor
        let secondaryInk: NSColor
        let border: NSColor
        let divider: NSColor

        var spectrum: [NSColor] { [blue, red, yellow, green] }
    }

    private static func srgb(_ hex: UInt32, alpha: CGFloat = 1) -> NSColor {
        NSColor(srgbRed: CGFloat((hex >> 16) & 0xff) / 255,
                green: CGFloat((hex >> 8) & 0xff) / 255,
                blue: CGFloat(hex & 0xff) / 255,
                alpha: alpha)
    }

    static func googlePalette(dark: Bool) -> GooglePalette {
        if dark {
            return GooglePalette(
                blue: srgb(0x669DF6),
                red: srgb(0xF28B82),
                yellow: srgb(0xFDD663),
                green: srgb(0x81C995),
                ink: srgb(0xF1F3F4),
                secondaryInk: srgb(0x9AA0A6),
                border: NSColor(white: 1, alpha: 0.065),
                divider: NSColor(white: 1, alpha: 0.08)
            )
        }
        return GooglePalette(
            blue: srgb(0x4285F4),
            red: srgb(0xEA4335),
            yellow: srgb(0xFBBC05),
            green: srgb(0x34A853),
            ink: srgb(0x1F1F1F),
            secondaryInk: srgb(0x5F6368),
            border: srgb(0x0F172A, alpha: 0.045),
            divider: srgb(0x0F172A, alpha: 0.07)
        )
    }

    func glassInk(dark: Bool) -> NSColor {
        NSColor(srgbRed: dark ? 1 : 0.06, green: dark ? 1 : 0.06, blue: dark ? 1 : 0.06, alpha: 1)
    }

    func glassSecondaryInk(dark: Bool) -> NSColor {
        glassInk(dark: dark).withAlphaComponent(dark ? 0.68 : 0.62)
    }

    func minimalBorder(dark: Bool) -> NSColor {
        dark ? NSColor(white: 1, alpha: 0.13) : Self.srgb(0x0F172A, alpha: 0.12)
    }

    func background(dark: Bool, reduceTransparency: Bool) -> NSColor {
        if self == .antigravity {
            // 乳白底保留桌面色调，文字和光晕由上层独立绘制。
            let opaque = reduceTransparency || NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
            return dark ? Self.srgb(0x10141A, alpha: opaque ? 1 : 0.62)
                        : Self.srgb(0xFFFFFF, alpha: opaque ? 1 : 0.60)
        }
        if self == .ghost {
            let alpha: CGFloat = reduceTransparency ? 1 : 0.97
            return dark
                ? Self.srgb(0x16191F, alpha: alpha)
                : Self.srgb(0xFFFFFF, alpha: alpha)
        }
        // 浮窗和下方应用可能明暗相反；半透明底与字色配对，配合底层真毛玻璃同时保留下方色彩和 4.5:1 以上可读性。
        if self == .glass {
            if reduceTransparency {
                return dark ? Self.srgb(0x181A20) : Self.srgb(0xF7F8FA)
            }
            return dark
                ? NSColor(srgbRed: 0.02, green: 0.025, blue: 0.035, alpha: 0.58)
                : NSColor(srgbRed: 0.985, green: 0.99, blue: 1.0, alpha: 0.54)
        }
        if self == .minimal || reduceTransparency {
            return dark ? Self.srgb(0x1C1E23) : Self.srgb(0xFCFCFD)
        }
        let alpha: CGFloat = dark ? 0.34 : 0.42
        return dark
            ? NSColor(srgbRed: 0.06, green: 0.07, blue: 0.10, alpha: alpha)
            : NSColor(srgbRed: 0.99, green: 0.995, blue: 1.0, alpha: alpha)
    }
}

/// 设置预览与实际浮窗共用同一个表面：
/// - AI 流光使用原生 Liquid Glass (`NSGlassEffectView`)；
/// - Antigravity 和通透玻璃在底层铺真实 `NSVisualEffectView` 磨砂层，前景 `content` 独立叠加在正上方以保持 100% 锐利文字；
/// - 小幽灵与极简平面不经玻璃合成。
final class CapsuleSurface: NSView {
    let content = CapsuleView()
    private let glass = NSGlassEffectView()
    private let frost = NSVisualEffectView()
    var skin = CapsuleSkin.intelligence { didSet { applySkin() } }
    /// 设置页预览窗口内设为 true（混合同窗口背景）；实际桌面浮窗保持 false（混合桌面后方窗口）。
    var blurWithinWindow = false {
        didSet { frost.blendingMode = blurWithinWindow ? .withinWindow : .behindWindow }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        glass.style = .clear
        glass.frame = bounds
        glass.autoresizingMask = [.width, .height]

        frost.blendingMode = .behindWindow
        frost.state = .active
        frost.wantsLayer = true
        frost.layer?.masksToBounds = true
        frost.frame = bounds
        frost.autoresizingMask = [.width, .height]

        applySkin()
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        if frost.superview != nil { layoutFrost() }
    }

    func applyCardShadow() {
        wantsLayer = true
        guard skin.hasPanelShadow else { clearCardShadow(); return }
        shadow = NSShadow()
        layer?.shadowColor = NSColor.black.cgColor
        layer?.shadowOpacity = skin == .antigravity ? 0.10 : 0.14
        layer?.shadowRadius = skin == .intelligence ? 14 : 12
        layer?.shadowOffset = CGSize(width: 0, height: -4)
    }

    func clearCardShadow() {
        shadow = nil
        layer?.shadowOpacity = 0
    }

    private func layoutFrost() {
        frost.frame = bounds
        frost.layer?.cornerRadius = skin.radius
        let reduce = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
        frost.alphaValue = reduce ? 0 : (skin == .antigravity ? 1 : 0.78)
    }

    private func applySkin() {
        content.skin = skin
        glass.cornerRadius = skin.radius
        glass.contentView = nil
        content.removeFromSuperview()
        glass.removeFromSuperview()
        frost.removeFromSuperview()

        if skin == .intelligence {
            glass.frame = bounds
            addSubview(glass)
            glass.contentView = content
        } else {
            if skin == .glass || skin == .antigravity {
                frost.material = skin == .antigravity ? .popover : .hudWindow
                frost.layer?.cornerCurve = skin == .antigravity ? .circular : .continuous
                frost.blendingMode = blurWithinWindow ? .withinWindow : .behindWindow
                layoutFrost()
                addSubview(frost)
            }
            // NSGlassEffectView 会接管内容布局；移出后恢复按父视图伸缩。
            content.translatesAutoresizingMaskIntoConstraints = true
            addSubview(content)
        }
        content.frame = bounds
        content.autoresizingMask = [.width, .height]
        content.needsDisplay = true
    }
}
