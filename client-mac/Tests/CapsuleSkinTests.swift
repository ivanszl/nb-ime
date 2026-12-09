// swiftc -module-cache-path /tmp/nbime-skin-module-cache -swift-version 5 $(rg --files Sources -g '*.swift' | rg -v '/main.swift$') Tests/CapsuleSkinTests.swift -o /tmp/nbime-skin-tests
import Cocoa

@main enum CapsuleSkinTests {
    static var passed = 0, failed = 0
    static func check(_ ok: @autoclosure () -> Bool, _ name: String) {
        if ok() { passed += 1 } else { failed += 1; print("FAIL: \(name)") }
    }

    static func main() throws {
        _ = NSApplication.shared
        let capsule = Capsule()
        var switches = 0
        capsule.show(.note("mic.slash", "没听到声音 · Wireless Mic Rx"), for: nil, switchMicrophone: { switches += 1 })
        guard let panel = NSApp.windows.compactMap({ $0 as? NSPanel }).first(where: { $0.contentView is CapsuleSurface }),
              let warningSurface = panel.contentView as? CapsuleSurface,
              let button = warningSurface.content.subviews.compactMap({ $0 as? NSButton }).first else {
            print("FAIL: 找不到静音提醒的切换按钮"); exit(1)
        }
        check(!panel.ignoresMouseEvents && panel.styleMask.contains(.nonactivatingPanel) && button.acceptsFirstMouse(for: nil),
              "静音时可直接点按钮，浮窗不激活输入法")
        for skin in CapsuleSkin.allCases {
            warningSurface.skin = skin
            panel.setContentSize(warningSurface.content.desiredSize())
            panel.layoutIfNeeded()
            check(warningSurface.content.bounds.contains(button.frame) && button.frame.minX > skin.contentX,
                  "\(skin)：切换按钮完整显示在提示文字后")
        }
        button.performClick(nil)
        check(switches == 1, "原生按钮执行一次切换")
        capsule.resumeListening()
        check(button.superview == nil && !button.isEnabled && panel.ignoresMouseEvents, "恢复收音立即收回切换入口，恢复鼠标穿透")
        capsule.show(.note("mic.slash", "没听到声音"), for: 5)
        check(panel.ignoresMouseEvents, "没有内建麦时提示不会截取鼠标")
        capsule.hide()
        check(CapsuleSkin(storedValue: nil) == .intelligence, "旧配置保留 AI 流光")
        check(CapsuleSkin(storedValue: "unknown") == .intelligence, "未知皮肤安全回退")
        let surface = CapsuleSurface()
        let view = surface.content
        for skin in [CapsuleSkin.intelligence, .ghost] {
            surface.skin = skin
            for status: PasteStatus in [.waitingForFocus, .targetChanged, .unsupported] {
                guard let notice = Capsule.Mode.pasteNotice(status) else {
                    check(false, "\(skin) / \(status)：保留等待或恢复提示")
                    continue
                }
                view.mode = notice
                let size = view.desiredSize()
                check(size.width > skin.rowHeight && size.width < 350 && size.height == skin.rowHeight,
                      "\(skin) / \(status)：状态文案保留单行和正常高度")
            }
            warningSurface.skin = skin
            capsule.showThinking()
            capsule.updatePasteFeedback(.posted, isCurrent: true)
            RunLoop.current.run(until: Date().addingTimeInterval(0.25))
            let folded = { skin == .ghost ? warningSurface.content.mode == .idle : !panel.isVisible }
            check(folded(), "\(skin)：发键后收起，不显示成功面板")
            capsule.updatePasteFeedback(.observed, isCurrent: true)
            check(folded(), "\(skin)：落字观测到得晚也不会重新打开提示")
            capsule.showThinking()
            capsule.updatePasteFeedback(.targetChanged, isCurrent: true, canShowNotice: false)
            RunLoop.current.run(until: Date().addingTimeInterval(0.25))
            check(folded(), "\(skin)：短按新热键时上一句取消，旧等待状态收起且不弹出提示")
            capsule.showListening()
            capsule.updatePasteFeedback(.posted, isCurrent: false)
            capsule.updatePasteFeedback(.unsupported, isCurrent: false)
            check(warningSurface.content.mode == .listening, "\(skin)：上一轮的发键和恢复失败都不覆盖下一轮录音")
            capsule.updatePasteFeedback(.targetChanged, isCurrent: true)
            check(warningSurface.content.mode == Capsule.Mode.pasteNotice(.targetChanged),
                  "\(skin)：当前轮焦点取消时仍显示恢复入口")
            capsule.hide()
        }
        view.mode = .listening
        view.setPreview("一段实际预览文字，切换皮肤后仍然保留。")
        view.freeze()
        for skin in CapsuleSkin.allCases + [.glass, .minimal, .intelligence] {
            surface.skin = skin
            check(view.expanded, "\(skin)：切换不丢实时文字")
            check(view.superview != nil && view.window == surface.window, "\(skin)：内容仍挂在表面里")
            check(view.desiredSize().width == skin.expandedWidth, "\(skin)：立即按新皮肤重排")
            if skin == .glass {
                check(view.superview === surface && view.alphaValue == 1, "通透皮肤减薄材质时不让文字一起变淡")
            }
        }
        for skin in CapsuleSkin.allCases {
            surface.skin = skin
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 230, height: 44),
                                  styleMask: [.borderless], backing: .buffered, defer: false)
            window.contentView = surface
            for size in [NSSize(width: skin.rowHeight, height: skin.rowHeight),
                         NSSize(width: skin.expandedWidth, height: skin.rowHeight + skin.topInset + 3 * skin.lineHeight + skin.previewBottomGap)] {
                window.setContentSize(size)
                window.layoutIfNeeded()
                check(view.frame.size == size, "\(skin)：浮窗从圆点展开时内容同步扩展（实际 \(view.frame.size)，期望 \(size)）")
            }
            window.contentView = nil
            view.skin = skin
            view.mode = .listening
            view.clearPreview()
            let collapsed = view.desiredSize()
            check(collapsed.height == skin.rowHeight, "\(skin)：收起高度")
            view.setPreview(String(repeating: "很长的识别文字🙂，", count: 40))
            let expanded = view.desiredSize()
            check(expanded.height <= skin.rowHeight + skin.topInset + 3 * skin.lineHeight + skin.previewBottomGap, "\(skin)：长文本最多三行")
            view.freeze()
            view.mode = .thinking
            check(view.desiredSize() == expanded, "\(skin)：识别中保留原尺寸和文字")
            view.clearPreview()
            for mode: Capsule.Mode in [.listening, .thinking, .done(128), .miss, .offline, .note("mic.slash", "没听到声音")] {
                view.mode = mode
                let size = view.desiredSize()
                check(size.height == skin.rowHeight && size.width > skin.contentX, "\(skin) / \(mode)：所有状态使用当前皮肤")
            }
            for dark in [false, true] {
                check(skin.background(dark: dark, reduceTransparency: true).alphaComponent == 1, "\(skin)：减少透明度有实色底")
                check(skin.background(dark: dark, reduceTransparency: false).alphaComponent == 1 || skin != .minimal, "平面皮肤始终不透明")
            }
        }
        for dark in [false, true] {
            let tint = CapsuleSkin.glass.background(dark: dark, reduceTransparency: false).usingColorSpace(.sRGB)!
            let ink = CapsuleSkin.glass.glassInk(dark: dark).usingColorSpace(.sRGB)!
            check(1 - tint.alphaComponent >= 0.4, "玻璃在两种外观下都保留下方底色")
            func luminance(_ c: CGFloat) -> CGFloat { c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
            for backdrop: CGFloat in [0, 1] {
                let surface = luminance(tint.redComponent * tint.alphaComponent + backdrop * (1 - tint.alphaComponent))
                let text = luminance(ink.redComponent)
                check((max(text, surface) + 0.05) / (min(text, surface) + 0.05) >= 4.5,
                      "浮窗与下方窗口外观相同或相反时，文字都有足够对比")
            }
        }
        check(CapsuleSkin(storedValue: "antigravity") == .antigravity, "Antigravity 皮肤可从配置恢复")
        check(CapsuleSkin.antigravity.hasPanelShadow, "Antigravity 皮肤带悬浮阴影")
        check(CapsuleSkin.antigravity.badgeX == (CapsuleSkin.antigravity.rowHeight - CapsuleSkin.antigravity.badgeSize) / 2,
              "Antigravity 严格满足上下左同心边距")
        check(CapsuleSkin.antigravity.waveWidth == 0, "Antigravity 移除波形图，由底部光束独担音量指示")
        view.skin = .antigravity; view.mode = .listening; view.clearPreview()
        let agCollapsedW = view.desiredSize().width
        view.skin = .glass; view.mode = .listening; view.clearPreview()
        let glassCollapsedW = view.desiredSize().width
        check(agCollapsedW < glassCollapsedW, "Antigravity 无波形收音胶囊更紧凑（\(agCollapsedW) < \(glassCollapsedW)）")
        surface.skin = .glass
        check(surface.subviews.contains(where: { $0 is NSVisualEffectView }), "通透玻璃使用原生 NSVisualEffectView 实时磨砂底")
        check(CapsuleSkin.glass.glassSecondaryInk(dark: true).alphaComponent < 1 && CapsuleSkin.glass.glassSecondaryInk(dark: false).alphaComponent < 1,
              "通透玻璃主次文案拉开层级")
        check(CapsuleSkin.minimal.badgeX == CapsuleSkin.minimal.trailingInset && !CapsuleSkin.minimal.hasPanelShadow,
              "极简平面保持左右对称边距且无浮窗阴影")
        for dark in [false, true] {
            let bg = CapsuleSkin.antigravity.background(dark: dark, reduceTransparency: true).usingColorSpace(.sRGB)!
            let palette = CapsuleSkin.googlePalette(dark: dark)
            let ink = palette.ink.usingColorSpace(.sRGB)!
            func lum(_ c: NSColor) -> CGFloat {
                func ch(_ v: CGFloat) -> CGFloat { v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
                return 0.2126 * ch(c.redComponent) + 0.7152 * ch(c.greenComponent) + 0.0722 * ch(c.blueComponent)
            }
            let ratio = (max(lum(ink), lum(bg)) + 0.05) / (min(lum(ink), lum(bg)) + 0.05)
            check(ratio >= 10.0, "Antigravity 皮肤在\(dark ? "深" : "浅")色模式下文字对比度充足（\(String(format: "%.1f", ratio))）")
            check(palette.spectrum.count == 4, "Antigravity 包含完整的谷歌四色光谱")
            check(CapsuleSkin.minimal.minimalBorder(dark: dark).alphaComponent > 0.08, "极简平面保留 1px 精密边界")
        }
        check(CapsuleSkin(storedValue: "ghost") == .ghost, "小幽灵皮肤可从配置恢复")
        check(CapsuleSkin.ghost.isPersistentCompanion && !CapsuleSkin.antigravity.isPersistentCompanion, "仅小幽灵启用常驻伴侣交互形态")
        view.skin = .ghost
        view.clearPreview()
        let pureSlot = NSSize(width: GhostCompanion.slotSize, height: GhostCompanion.slotSize)
        for mode: Capsule.Mode in [.idle, .listening, .thinking, .done(12), .miss, .offline] {
            view.mode = mode
            check(view.desiredSize() == pureSlot, "小幽灵 \(mode) 纯图形表达，不弹笨重语音条")
        }
        view.mode = .note("mic.slash", "没听到声音")
        check(view.desiredSize().width > pureSlot.width, "小幽灵系统提醒保留轻气泡")
        var gState = GhostState()
        for _ in 0..<250 { gState.tick(dt: 0.1, mode: .idle, quiet: false, ghostOnRight: true, reduceMotion: false) }
        check(gState.isNapping, "小幽灵长久待机自动进入轻打盹状态")
        check(gState.opacity < 0.55, "小幽灵非活跃待机保持柔和半透明（\(gState.opacity)）")
        gState.wake()
        check(!gState.isNapping, "交互或说话时立即从打盹唤醒")
        for _ in 0..<30 { gState.tick(dt: 0.05, mode: .listening, quiet: false, ghostOnRight: true, reduceMotion: false) }
        check(gState.opacity > 0.98, "小幽灵活跃收音时恢复完全不透明（\(gState.opacity)）")
        for _ in 0..<40 { gState.tick(dt: 0.05, mode: .idle, quiet: false, ghostOnRight: true, reduceMotion: false) }
        check(gState.opacity < 0.55, "小幽灵回到待机后平滑恢复半透明（\(gState.opacity)）")
        gState.isHovered = true
        for _ in 0..<30 { gState.tick(dt: 0.05, mode: .idle, quiet: false, ghostOnRight: true, reduceMotion: false) }
        check(gState.opacity > 0.98, "鼠标悬停交互时恢复完全不透明")
        check(CapsuleSkin.minimal.textFont.pointSize < CapsuleSkin.glass.textFont.pointSize, "平面字号比玻璃小")
        check(CapsuleSkin.minimal.rowHeight < CapsuleSkin.glass.rowHeight, "平面状态条比玻璃小")
        print("Capsule skins: \(passed) passed, \(failed) failed")
        if failed > 0 { exit(1) }
    }

}
