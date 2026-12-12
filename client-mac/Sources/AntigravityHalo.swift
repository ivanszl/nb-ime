import Cocoa

/// 中央先响应，两侧依次跟随。用时间常数统一设置预览和浮窗的不同帧率。
struct AntigravityHalo {
    private(set) var crown: CGFloat = 0
    private(set) var shoulders: CGFloat = 0
    private(set) var wings: CGFloat = 0

    private var elapsed: TimeInterval = 0
    static let resting = AntigravityHalo(crown: 0.46, shoulders: 0.46, wings: 0.46)

    /// 松手保留收音末帧，随后整片同步呼吸，不再响应麦克风。
    mutating func settle(dt: TimeInterval, reduceMotion: Bool) {
        if reduceMotion {
            self = .resting
            return
        }
        elapsed += dt
        let goal = Self.resting.crown + 0.08 * sin(elapsed * .pi)
        let blend = 1 - exp(-dt / 0.17)
        crown += (goal - crown) * blend
        shoulders += (goal - shoulders) * blend
        wings += (goal - wings) * blend
    }

    mutating func tick(target: Float, dt: TimeInterval) {
        let volume = CGFloat(min(1, max(0, target)))
        func follow(_ value: CGFloat, _ goal: CGFloat, _ seconds: Double) -> CGFloat {
            value + (goal - value) * CGFloat(1 - exp(-dt / seconds))
        }
        wings = follow(wings, shoulders, 0.065)
        shoulders = follow(shoulders, crown, 0.055)
        crown = follow(crown, volume, volume > crown ? 0.055 : 0.19)
    }

    // 固定色序，渐变在单位圆内生成，绘制时拉伸成椭圆。只缩放光晕，不缩放文字。
    private static func glow(_ hex: UInt32) -> CGGradient {
        let color = NSColor(hex: hex)
        let stops = [CGFloat(1), 0.62, 0.14, 0.0].map { color.withAlphaComponent($0).cgColor }
        return CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: stops as CFArray,
                          locations: [0, 0.38, 0.76, 1])!
    }
    private static let blue = glow(0x4391FF)
    private static let cyan = glow(0x3CC2F6)
    private static let green = glow(0x3ACA7A)
    private static let yellow = glow(0xFFCE2A)
    private static let coral = glow(0xFF573B)

    func draw(_ ctx: CGContext, in rect: CGRect, dark: Bool, expanded: Bool, reduceMotion: Bool) {
        let peak = min(1, crown * 1.19)
        let span = reduceMotion ? 0.62 : shoulders
        let rise = reduceMotion ? 0.65 : peak
        let edge = reduceMotion ? 0.62 : wings
        let gain: CGFloat = (dark ? 0.65 : 1) * (expanded ? 0.48 : 1)
        func light(_ gradient: CGGradient, _ x: CGFloat, _ y: CGFloat,
                   _ rx: CGFloat, _ ry: CGFloat, _ opacity: CGFloat) {
            ctx.saveGState()
            ctx.translateBy(x: rect.midX + x * rect.width, y: rect.minY + y * rect.height)
            ctx.scaleBy(x: rx * rect.width, y: ry * rect.height)
            ctx.setAlpha(gain * opacity)
            ctx.drawRadialGradient(gradient, startCenter: .zero, startRadius: 0,
                                   endCenter: .zero, endRadius: 1, options: [])
            ctx.restoreGState()
        }

        for side: CGFloat in [-1, 1] {
            light(Self.blue, side * (0.26 + 0.16 * edge), 0.72, 0.45, 1.03, 0.025 + 0.615 * wings)
            light(Self.cyan, side * (0.12 + 0.15 * span), 0.58, 0.29, 0.78, 0.01 + 0.37 * shoulders)
        }
        let top = 0.58 - 0.49 * rise
        light(Self.green, -0.10 - 0.13 * span, 0.60 - 0.36 * span,
              0.17 + 0.11 * span, 0.60, 0.015 + 0.715 * shoulders)
        light(Self.yellow, -0.04 - 0.04 * span, top, 0.14 + 0.08 * span, 0.53, 0.015 + 0.715 * peak)
        light(Self.coral, 0.05 + 0.08 * span, top, 0.16 + 0.12 * span, 0.58, 0.015 + 0.755 * peak)
    }
}
