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
        warningSurface.skin = .antigravity
        capsule.showListening()
        capsule.setLevel(0.72)
        let preview = CapsuleSurface()
        preview.skin = .antigravity
        preview.applyCardShadow()
        func checkPanel(_ state: String) {
            RunLoop.current.run(until: Date().addingTimeInterval(0.35))
            panel.layoutIfNeeded()
            let layer = warningSurface.layer
            check(!panel.hasShadow && panel.ignoresMouseEvents, "\(state)：不用窗口阴影且保持鼠标穿透")
            check(layer?.shadowOpacity == preview.layer?.shadowOpacity && (layer?.shadowOpacity ?? 0) > 0 &&
                  layer?.shadowRadius == preview.layer?.shadowRadius && layer?.shadowOffset == preview.layer?.shadowOffset,
                  "\(state)：独立浮窗与设置预览共用投影")
            let card = warningSurface.frame
            check(card.size == warningSurface.content.desiredSize() && card.midX == panel.frame.width / 2 &&
                  card.midY == panel.frame.height / 2 && card.minY > 0, "\(state)：留出投影空间且不压缩内容")
        }
        checkPanel("收音")
        capsule.setPreview("今天的天气真不错。")
        capsule.showThinking()
        checkPanel("展开识别")
        warningSurface.skin = .glass
        capsule.show(.note("mic.slash", "没听到声音"), for: 5)
        check(panel.ignoresMouseEvents, "没有内建麦时提示不会截取鼠标")
        check(panel.contentView === warningSurface && panel.hasShadow, "切回通透玻璃恢复系统投影")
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
            capsule.showListening(editing: true)
            check(warningSurface.content.listeningLabel == "说指令", "\(skin)：编辑模式明确提示指令")
            capsule.showThinking(editing: true)
            check(warningSurface.content.thinkingLabel == "编辑中", "\(skin)：编辑模式保留到处理阶段")
            capsule.showListening()
            check(warningSurface.content.listeningLabel == "正在听", "\(skin)：下一次普通听写恢复收音提示")
            capsule.showThinking()
            capsule.updatePasteFeedback(.posted, isCurrent: true)
            check(!warningSurface.content.delivered, "\(skin)：发键但未观测落字不显示完成徽标")
            RunLoop.current.run(until: Date().addingTimeInterval(0.25))
            let folded = { skin == .ghost ? warningSurface.content.mode == .idle : !panel.isVisible }
            check(folded(), "\(skin)：发键后收起，不显示成功面板")
            capsule.updatePasteFeedback(.observed, isCurrent: true)
            check(folded(), "\(skin)：落字观测到得晚也不会重新打开提示")
            capsule.showThinking()
            if skin != .ghost {
                capsule.updatePasteFeedback(.posted, isCurrent: true)
                capsule.updatePasteFeedback(.observed, isCurrent: true)
                check(warningSurface.content.delivered, "\(skin)：淡出期间收到确认，原位显示完成徽标")
                capsule.showListening()
                check(!warningSurface.content.delivered, "\(skin)：下一轮没有残留完成状态")
                capsule.showThinking()
            }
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
        check(CapsuleSkin.antigravity.waveWidth == 0, "Antigravity 收音光晕不占用波形宽度")
        view.skin = .antigravity; view.mode = .listening; view.clearPreview()
        for skin in [CapsuleSkin.antigravity, .glass, .minimal, .antigravity] {
            surface.skin = skin
            let frost = surface.subviews.compactMap { $0 as? NSVisualEffectView }.first
            if skin == .minimal {
                check(frost == nil, "切回平面移除磨砂层")
                continue
            }
            check(frost?.material == (skin == .antigravity ? .popover : .hudWindow),
                  "切换皮肤恢复各自的磨砂材质")
            check(surface.subviews.last === view && view.alphaValue == 1, "文字在磨砂层上方独立绘制")
            surface.blurWithinWindow = true
            check(frost?.blendingMode == .withinWindow, "预览模糊舞台背景")
            surface.blurWithinWindow = false
            check(frost?.blendingMode == .behindWindow, "实际浮窗模糊桌面背景")
        }
        check(CapsuleSkin.antigravity.radius * 2 == CapsuleSkin.antigravity.rowHeight, "收音条两端为半圆")
        var halo = AntigravityHalo()
        for _ in 0..<5 { halo.tick(target: 1, dt: 1.0 / 60) }
        check(halo.crown > halo.shoulders && halo.shoulders > halo.wings && halo.wings > 0,
              "开口时拱顶先亮，沿肩部传到两侧")
        halo.settle(dt: 0.1, reduceMotion: true)
        let resting = halo.crown
        halo.settle(dt: 0.5, reduceMotion: true)
        check(halo.crown == resting && resting > 0, "减少动态效果时识别光晕保持静止")
        for _ in 0..<90 { halo.tick(target: 0, dt: 1.0 / 60) }
        check(halo.crown < 0.002 && halo.wings < 0.002, "停顿后整片光晕回落")
        for dark in [false, true] {
            surface.skin = .antigravity
            surface.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            view.reset(to: .listening)
            func render(_ name: String) throws -> NSBitmapImageRep {
                surface.setFrameSize(view.desiredSize())
                surface.layoutSubtreeIfNeeded()
                let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
                view.cacheDisplay(in: view.bounds, to: bitmap)
                if CommandLine.arguments.contains("--render") {
                    let url = URL(fileURLWithPath: "\(dark ? "dark" : "light")-\(name).png")
                    try bitmap.representation(using: .png, properties: [:])!.write(to: url)
                }
                return bitmap
            }
            func color(_ image: NSBitmapImageRep, _ x: Double, _ y: Double) -> NSColor {
                image.colorAt(x: Int(Double(image.pixelsWide) * x),
                              y: Int(Double(image.pixelsHigh) * y))!.usingColorSpace(.sRGB)!
            }
            let quiet = try render("quiet")
            view.target = 1
            for _ in 0..<30 { view.tick() }
            let loud = try render("loud")
            func warmth(_ image: NSBitmapImageRep) -> CGFloat {
                let c = color(image, 0.62, 0.15)
                return c.redComponent - c.blueComponent
            }
            check(warmth(loud) > warmth(quiet) + 0.15, "收音拱顶暖色随音量增强")
            for x in [0.11, 0.89] {
                let c = color(loud, x, 0.80)
                check(c.blueComponent > c.redComponent + 0.1, "光晕延伸到两侧下方")
            }
            // 图标外侧与同一片光晕连续，旧圆底会在这里造成突变。
            func badgeSeam(_ image: NSBitmapImageRep) -> CGFloat {
                let center = CapsuleSkin.antigravity.badgeX + CapsuleSkin.antigravity.badgeSize / 2
                let width = Double(image.pixelsWide) / Double(image.pixelsHigh) * CapsuleSkin.antigravity.rowHeight
                let a = color(image, (center - 10) / width, 0.5)
                let b = color(image, (center - 13) / width, 0.5)
                return max(abs(a.redComponent - b.redComponent), abs(a.greenComponent - b.greenComponent),
                           abs(a.blueComponent - b.blueComponent))
            }
            check(badgeSeam(loud) < 0.10, "收音麦克风不叠加圆底")
            view.mode = .thinking
            view.freeze()
            let release = try render("release")
            check(badgeSeam(release) < 0.10, "识别转圈不叠加圆底")
            check(abs(warmth(release) - warmth(loud)) < 0.02, "松手时识别光晕承接收音末帧")
            for _ in 0..<60 { view.tick() }
            let processing = try render("processing")
            check(warmth(processing) > warmth(quiet) + 0.06 && warmth(processing) < warmth(loud),
                  "识别中不跟随残留音量，保留柔和光晕")
            view.mode = .listening
            for _ in 0..<30 { view.tick() }
            view.setPreview("今天的天气真不错。")
            view.freeze()
            _ = try render("expanded")
            view.mode = .thinking
            for _ in 0..<30 { view.tick() }
            _ = try render("expanded-thinking")
            view.reset(to: .listening)
            let reset = try render("reset")
            check(abs(warmth(reset) - warmth(quiet)) < 0.02, "重新收音不残留上次光晕")
        }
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
