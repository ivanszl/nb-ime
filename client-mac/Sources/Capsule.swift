// 录音提示 A：屏幕底部的胶囊。跟音量跳的波形（或光晕）、计时、没听到声音、识别中、已输入、没听清、连不上。
// 开了流式预览时，第一段文字回来后胶囊向上展开成一块，实时显示文字（design/mockup.html 2.1 节）。
// 皮肤：小幽灵、Antigravity（精简卡片 + 全幅拱形光晕）、AI 流光（Liquid Glass + 轨道光场）、
// 通透玻璃（真实底层磨砂 + 菲涅尔高光边）、极简平面（1px 精密轮廓 + 微雕比例）。
// 出现与展开采用临界阻尼平滑过渡（零过冲抖动），消失时保持形态轻盈微移淡出。

import Cocoa

final class Capsule {
    enum Mode: Equatable {
        case idle                   // 常驻小幽灵待机态（仅 isPersistentCompanion 使用）
        case listening
        case thinking
        case done(Int)              // 已输入 N 字
        case miss                   // 没听清
        case offline                // 连不上识别服务
        case note(String, String)   // 其它一句话的提示：SF Symbol 名、文字

        static func pasteNotice(_ status: PasteStatus) -> Mode? {
            switch status {
            case .waitingForFocus: return .note("text.cursor", "正在确认输入位置…")
            case .queued, .syncing, .posted, .observed: return nil
            case .targetChanged: return .note("exclamationmark.triangle", "未输入 · 菜单栏可找回")
            case .clipboardChanged: return .note("doc.on.clipboard", "剪贴板已更新 · 菜单栏可复制")
            case .unsupported: return .note("doc.on.clipboard", "未自动输入 · 从菜单栏复制本句")
            case .failed: return .note("exclamationmark.triangle", "无法自动粘贴 · 菜单栏可复制")
            case .clipboardRestoreFailed: return .note("doc.on.clipboard", "已输入 · 原剪贴板未能恢复")
            }
        }
    }

    var onContextMenu: (() -> NSMenu?)?

    private struct GhostFlight {
        enum Kind { case toCaret, dash, toHome }
        let kind: Kind
        let start: NSPoint
        let control: NSPoint
        let end: NSPoint
        let duration: TimeInterval
        var elapsed: TimeInterval = 0
        var onArrive: (() -> Void)?
    }

    private let panel: NSPanel
    private let surface = CapsuleSurface()
    private final class ShadowHost: NSView {
        static let margin: CGFloat = 32
        override func layout() {
            super.layout()
            let x = min(Self.margin, bounds.width / 2)
            let y = min(Self.margin, bounds.height / 2)
            subviews.first?.frame = bounds.insetBy(dx: x, dy: y)
        }
    }
    private let shadowHost = ShadowHost()
    private var shadowMargin: CGFloat { panel.contentView === shadowHost ? ShadowHost.margin : 0 }
    private var view: CapsuleView { surface.content }
    private var settingsObserver: NSObjectProtocol?
    private var timer: Timer?
    private var timerFPS: Double = 0
    private var hideWork: DispatchWorkItem?
    private var visible = false
    private var anchorTop: NSPoint?          // 跟着光标时：胶囊左上角；nil 表示屏幕底部正中
    private var screen: NSScreen?
    private var homeScreen: NSScreen?        // 小幽灵老家所在的显示器
    private var caretStart: NSRect?          // 开始说话时记录的光标（文字头）
    private var ghostDockCenter: NSPoint?    // 小幽灵临时停靠在输入焦点附近的中心点（nil = 在老家）
    private var ghostFlight: GhostFlight?
    private var targetSize = NSSize.zero
    private var dragStartMouse: NSPoint?
    private var dragStartOrigin: NSPoint?
    private var reduceMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    init() {
        panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 230, height: 44),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.level = .statusBar
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.ignoresMouseEvents = true
        panel.becomesKeyOnlyIfNeeded = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        panel.contentView = surface
        wireCompanionInteractions()
        applySkin()
        settingsObserver = NotificationCenter.default.addObserver(forName: .settingsChanged, object: nil, queue: .main) { [weak self] _ in
            self?.applySkin()
        }
    }

    deinit {
        if let settingsObserver { NotificationCenter.default.removeObserver(settingsObserver) }
        timer?.invalidate()
    }

    private func wireCompanionInteractions() {
        view.onDragStart = { [weak self] mouse in
            guard let self else { return }
            self.cancelGhostFlight(clearDock: true)
            self.caretStart = nil
            self.dragStartMouse = mouse
            self.dragStartOrigin = self.panel.frame.origin
            self.view.ghostState.isDragging = true
            self.view.ghostState.wake()
        }
        view.onDragMove = { [weak self] mouse in
            guard let self, let startM = self.dragStartMouse, let startO = self.dragStartOrigin else { return }
            var origin = NSPoint(x: startO.x + (mouse.x - startM.x), y: startO.y + (mouse.y - startM.y))
            let currentScreen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? self.screen ?? NSScreen.main
            if let f = currentScreen?.visibleFrame {
                let sz = self.panel.frame.size
                origin.x = min(max(origin.x, f.minX + 4), f.maxX - sz.width - 4)
                origin.y = min(max(origin.y, f.minY + 4), f.maxY - sz.height - 4)
            }
            self.panel.setFrameOrigin(origin)
        }
        view.onDragEnd = { [weak self] mouse, moved in
            guard let self else { return }
            self.dragStartMouse = nil
            self.dragStartOrigin = nil
            self.view.ghostState.isDragging = false
            guard moved else {
                self.view.ghostState.triggerNod()
                self.view.needsDisplay = true
                return
            }
            let currentScreen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? self.screen ?? NSScreen.main
            self.screen = currentScreen
            self.homeScreen = currentScreen
            guard let f = currentScreen?.visibleFrame else { return }
            let half = GhostCompanion.slotSize / 2
            let centerX = self.panel.frame.minX + (self.view.ghostOnRight ? self.panel.frame.width - half : half)
            let centerY = self.panel.frame.minY + half
            let pad: CGFloat = 32
            let nx = min(max(Double((centerX - (f.minX + pad)) / max(1, f.width - pad * 2)), 0.02), 0.98)
            let ny = min(max(Double((centerY - (f.minY + pad)) / max(1, f.height - pad * 2)), 0.02), 0.98)
            var s = Settings.current
            s.companionAnchorX = nx
            s.companionAnchorY = ny
            Settings.current = s
            self.view.ghostOnRight = nx >= 0.5
            self.resize(animated: false)
        }
        view.onContextMenu = { [weak self] in self?.onContextMenu?() }
    }

    // 系统非矩形窗口阴影会附加深色轮廓。给预览同款投影留出透明空间，
    // 只在鼠标穿透时使用，避免扩大切换麦克风提示的命中范围。
    private func syncShadow() {
        let custom = surface.skin == .antigravity && !view.hasSwitchButton && !hasEditChoices
        panel.hasShadow = surface.skin.hasPanelShadow && !custom
        guard custom != (panel.contentView === shadowHost) else { return }
        if custom {
            panel.contentView = shadowHost
            shadowHost.wantsLayer = true
            shadowHost.addSubview(surface)
            surface.autoresizingMask = []
            shadowHost.needsLayout = true
            surface.applyCardShadow()
        } else {
            surface.removeFromSuperview()
            surface.clearCardShadow()
            surface.autoresizingMask = [.width, .height]
            panel.contentView = surface
        }
    }

    private func syncPanelMouseEvents() {
        syncShadow()
        if view.hasSwitchButton || hasEditChoices {
            panel.ignoresMouseEvents = false
        } else if surface.skin.isPersistentCompanion {
            // 仅在安静停在老家待机时响应悬停/拖动/右键；说话、追焦、冲刺、返航期间全程鼠标穿透，避免干扰前景应用与远程桌面。
            panel.ignoresMouseEvents = (view.mode != .idle || ghostFlight != nil)
        } else {
            panel.ignoresMouseEvents = true
        }
    }

    private func applySkin() {
        let skin = Settings.current.capsuleSkin
        let changed = surface.skin != skin
        if changed {
            surface.skin = skin
        }
        if skin.isPersistentCompanion {
            view.ghostOnRight = Settings.current.companionAnchorX >= 0.5
            syncPanelMouseEvents()
            if visible {
                resize(animated: changed)
                ensureTimer(fps: (view.mode == .idle && ghostFlight == nil) ? 15 : 60)
            } else if changed {
                showIdleIfPersistent()
            }
        } else if changed {
            cancelGhostFlight(clearDock: true)
            caretStart = nil
            syncPanelMouseEvents()
            if visible && view.mode == .idle {
                visible = false
                panel.orderOut(nil)
                timer?.invalidate()
                timer = nil
                timerFPS = 0
            } else if visible {
                resize(animated: true)
            }
        }
    }

    /// 同步常驻小幽灵的离线、暂停、Agent 迭代星标状态。
    func syncCompanion(offline: Bool, paused: Bool, agentDue: Bool) {
        view.ghostState.isOffline = offline
        view.ghostState.isPaused = paused
        view.ghostState.agentDue = agentDue
        if surface.skin.isPersistentCompanion && visible {
            view.needsDisplay = true
        }
    }

    /// 启动或切到「小幽灵」皮肤时，在记忆角落常驻显现。
    func showIdleIfPersistent() {
        guard surface.skin.isPersistentCompanion else { return }
        hideWork?.cancel()
        cancelGhostFlight(clearDock: true)
        caretStart = nil
        view.clearPreview()
        view.mode = .idle
        view.ghostOnRight = Settings.current.companionAnchorX >= 0.5
        syncPanelMouseEvents()
        homeScreen = homeScreen ?? NSScreen.main ?? NSScreen.screens.first
        place()
        visible = true
        let target = frame(for: targetSize)
        panel.setFrame(target, display: true)
        panel.alphaValue = 1
        panel.orderFrontRegardless()
        ensureTimer(fps: 15)
    }

    // MARK: 对外

    func showListening(editing: Bool = false) {
        view.isEditingSelection = editing
        clearAction()
        hideWork?.cancel()
        cancelGhostFlight(clearDock: false)
        view.reset()
        view.ghostState.wake()
        view.mode = .listening
        syncPanelMouseEvents()
        if surface.skin.isPersistentCompanion {
            if !visible {
                homeScreen = homeScreen ?? NSScreen.main ?? NSScreen.screens.first
                screen = homeScreen
                view.ghostOnRight = Settings.current.companionAnchorX >= 0.5
                targetSize = view.desiredSize()
                let homeFrame = frame(for: targetSize)
                panel.setFrame(homeFrame, display: true)
                panel.alphaValue = 1
                panel.orderFrontRegardless()
                visible = true
            }
            if let hit = Caret.locate(),
               let caretScreen = NSScreen.screens.first(where: { $0.frame.contains(hit.rect.origin) }) ?? NSScreen.main ?? NSScreen.screens.first {
                caretStart = hit.rect
                screen = caretScreen
                let nowCenter = currentGhostCenter()
                let dock = ghostDockPoint(near: hit.rect, on: caretScreen)
                view.ghostOnRight = dock.x >= caretScreen.visibleFrame.midX
                ghostDockCenter = nowCenter
                resize(animated: false)
                present()
                startGhostFlight(.toCaret, to: dock)
                Log.w("小幽灵追焦（\(hit.source)）：(\(Int(hit.rect.midX)), \(Int(hit.rect.midY)))")
            } else {
                caretStart = nil
                ghostDockCenter = nil
                place()
                present()
                Log.w("小幽灵未读到焦点位置，留在原位（前端：\(NSWorkspace.shared.frontmostApplication?.localizedName ?? "未知")）")
            }
            return
        }
        place()
        present()
    }

    func setLevel(_ v: Float) { view.target = v }

    /// 预览文字：稳定部分保留，只让新增和修正的文字渐进出现。
    func setPreview(_ text: String) {
        guard view.mode == .listening else { return }
        view.setPreview(text)
        resize(animated: ghostFlight == nil)
    }

    func showThinking(editing: Bool = false) {
        view.isEditingSelection = editing
        clearAction()
        view.ghostState.wake()
        view.mode = .thinking
        view.freeze()
        syncPanelMouseEvents()
        resize(animated: ghostFlight == nil)
        present()
    }

    func updatePasteFeedback(_ status: PasteStatus, isCurrent: Bool, canShowNotice: Bool = true) {
        guard isCurrent else { return }
        // 发键不等于落字。仅在宿主确认后使用正在淡出的原窗口，不重开面板。
        if status == .observed, !visible, panel.isVisible, view.mode == .thinking {
            view.markDelivered()
        } else if status == .observed, view.skin == .ghost, view.mode == .idle {
            view.ghostState.triggerDone()
        } else if status == .posted || (!canShowNotice && status.needsRecovery) {
            if view.mode == .thinking || view.mode == Mode.pasteNotice(.waitingForFocus) { hide() }
        } else if canShowNotice, let notice = Mode.pasteNotice(status) {
            show(notice, for: status == .waitingForFocus ? AppController.focusWait + 0.5 : 3)
        }
    }

    func show(_ mode: Mode, for seconds: Double?, switchMicrophone: (() -> Void)? = nil,
              writingDash: Bool = false) {
        clearAction()
        if let switchMicrophone {
            view.offerMicrophoneSwitch(switchMicrophone)
        }
        view.mode = mode
        view.clearPreview()
        syncPanelMouseEvents()

        if surface.skin.isPersistentCompanion {
            if !visible { place() }
            if case .done(let count) = mode {
                cancelGhostFlight(clearDock: false)
                if ghostDockCenter != nil { ghostDockCenter = currentGhostCenter() }
                resize(animated: false)
                present()
                if writingDash, let startCaret = caretStart, !reduceMotion {
                    launchWritingDash(from: startCaret, charCount: count)
                } else {
                    view.ghostState.triggerDone()
                }
            } else {
                if case .miss = mode {
                    view.ghostState.triggerMiss()
                } else {
                    view.ghostState.wake()
                }
                resize(animated: visible && ghostFlight == nil)
                present()
            }
        } else {
            if !visible { place() }
            resize(animated: visible)
            present()
        }

        hideWork?.cancel()
        guard let seconds else { return }
        let work = DispatchWorkItem { [weak self] in self?.hide() }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    func hide() {
        clearAction()
        hideWork?.cancel()
        guard visible else { return }
        if surface.skin.isPersistentCompanion {
            view.mode = .idle
            view.clearPreview()
            let wasAway = ghostDockCenter != nil || ghostFlight != nil
            if wasAway {
                ghostDockCenter = currentGhostCenter()
                cancelGhostFlight(clearDock: false)
                resize(animated: false)
                let home = ghostHomeCenter()
                startGhostFlight(.toHome, to: home)
            } else {
                syncPanelMouseEvents()
                resize(animated: true)
                ensureTimer(fps: 15)
            }
            return
        }
        visible = false
        let exitFrame = reduceMotion ? panel.frame : panel.frame.offsetBy(dx: 0, dy: -4)
        NSAnimationContext.runAnimationGroup({ c in
            c.duration = reduceMotion ? 0.10 : 0.16
            c.timingFunction = Self.easeInQuick
            panel.animator().setFrame(exitFrame, display: true)
            panel.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            guard let self, !self.visible else { return }
            self.panel.orderOut(nil)
            self.timer?.invalidate()
            self.timer = nil
            self.timerFPS = 0
        })
    }

    var isExpanded: Bool { view.expanded }

    var hasEditChoices: Bool { view.editChoices != nil }

    enum EditState {
        case listening, processing, review
    }

    // 复用收音时的非激活面板，避免另开窗口改变宿主选区。
    func showEditChoices(prompt: String, labels: [String], document: NSAttributedString? = nil,
                         state: EditState = .listening, pick: ((Int?) -> Void)? = nil) {
        clearAction()
        cancelGhostFlight(clearDock: false)
        view.clearPreview()
        let choices = EditChoices(prompt: prompt, labels: labels, width: max(320, view.skin.expandedWidth),
                                  document: document, state: state)
        if let pick {
            choices.pick = { [weak self, weak choices] index in
                guard let self, let choices, self.view.editChoices === choices else { return }
                choices.pick = nil
                pick(index)
            }
        }
        view.editChoices = choices
        view.addSubview(choices)
        syncPanelMouseEvents()
        if !visible { place() }
        resize(animated: false)
        present()
    }

    func setEditTranscript(_ text: String) {
        view.editChoices?.detailField?.stringValue = String(text.suffix(80))
    }

    func hitsEditChoices(at point: NSPoint) -> Bool {
        visible && hasEditChoices && !panel.ignoresMouseEvents && panel.frame.contains(point)
            && NSWindow.windowNumber(at: point, belowWindowWithWindowNumber: 0) == panel.windowNumber
    }

    func hitsMicrophoneButton(at screenPoint: NSPoint) -> Bool {
        guard visible, !panel.ignoresMouseEvents,
              NSWindow.windowNumber(at: screenPoint, belowWindowWithWindowNumber: 0) == panel.windowNumber else { return false }
        return view.hitsMicrophoneButton(at: view.convert(panel.convertPoint(fromScreen: screenPoint), from: nil))
    }

    private func clearAction() {
        view.editChoices?.pick = nil
        view.editChoices?.removeFromSuperview()
        view.editChoices = nil
        view.removeMicrophoneSwitch()
        syncPanelMouseEvents()
    }

    /// 静音后恢复收音，接着显示同一次按住的计时。
    func resumeListening() {
        clearAction()
        view.ghostState.wake()
        view.mode = .listening
        syncPanelMouseEvents()
        resize(animated: ghostFlight == nil)
        present()
    }

    // MARK: 小幽灵追焦飞行、写字冲刺与返航

    private func ghostHomeCenter() -> NSPoint {
        let targetScreen = homeScreen ?? NSScreen.main ?? NSScreen.screens.first
        guard let f = targetScreen?.visibleFrame else { return NSPoint(x: 120, y: 120) }
        let pad: CGFloat = 32
        let ax = f.minX + pad + CGFloat(Settings.current.companionAnchorX) * max(1, f.width - pad * 2)
        let ay = f.minY + pad + CGFloat(Settings.current.companionAnchorY) * max(1, f.height - pad * 2)
        return NSPoint(x: ax, y: ay)
    }

    private func currentGhostCenter() -> NSPoint {
        guard visible else { return ghostHomeCenter() }
        let half = GhostCompanion.slotSize / 2
        let cx = panel.frame.minX + (view.ghostOnRight ? panel.frame.width - half : half)
        let cy = panel.frame.minY + half
        return NSPoint(x: cx, y: cy)
    }

    private func panelOrigin(forGhostCenter center: NSPoint, size: NSSize) -> NSPoint {
        let half = GhostCompanion.slotSize / 2
        let rawX = view.ghostOnRight ? (center.x + half - size.width) : (center.x - half)
        let rawY = center.y - half
        let s = NSScreen.screens.first { $0.frame.contains(center) } ?? screen ?? homeScreen ?? NSScreen.main
        guard let f = s?.visibleFrame else { return NSPoint(x: rawX.rounded(), y: rawY.rounded()) }
        let x = min(max(rawX, f.minX + 6), f.maxX - size.width - 6).rounded()
        let y = min(max(rawY, f.minY + 6), f.maxY - size.height - 6).rounded()
        return NSPoint(x: x, y: y)
    }

    /// 说话与识别时悬停在光标正上方（紧贴文字头），绝不遮挡光标与文字，方便松开后顺畅从左到右掠过整段文字。
    private func ghostDockPoint(near caret: NSRect, on screen: NSScreen) -> NSPoint {
        let f = screen.visibleFrame
        let margin: CGFloat = 42
        let x = caret.minX + 4
        var y = caret.maxY + 22
        if y + margin > f.maxY { y = caret.minY - 30 }
        return NSPoint(
            x: min(max(x, f.minX + margin), f.maxX - margin),
            y: min(max(y, f.minY + margin), f.maxY - margin)
        )
    }

    /// 写字冲刺时掠过文字正上方的轻盈落点（抵达文字尾略偏右处绽放 ✓）。
    private func ghostDashPoint(above caret: NSRect, on screen: NSScreen) -> NSPoint {
        let f = screen.visibleFrame
        let margin: CGFloat = 42
        var y = caret.maxY + 22
        if y + margin > f.maxY { y = caret.minY - 30 }
        return NSPoint(
            x: min(max(caret.maxX + 6, f.minX + margin), f.maxX - margin),
            y: min(max(y, f.minY + margin), f.maxY - margin)
        )
    }

    private func launchWritingDash(from startCaret: NSRect, charCount: Int) {
        guard surface.skin.isPersistentCompanion, case .done = view.mode else { return }
        let dashScreen = NSScreen.screens.first { $0.frame.contains(startCaret.origin) } ?? screen ?? NSScreen.main
        guard let dashScreen else {
            view.ghostState.triggerDone()
            view.needsDisplay = true
            return
        }
        let endHit = Caret.locate()
        let tailPoint: NSPoint
        if let endHit, endHit.precision == .exact, dashScreen.frame.contains(endHit.rect.origin) {
            let dist = hypot(endHit.rect.midX - startCaret.midX, endHit.rect.midY - startCaret.midY)
            if dist >= 10 && dist <= 950 {
                tailPoint = ghostDashPoint(above: endHit.rect, on: dashScreen)
            } else {
                tailPoint = fallbackDashTail(from: startCaret, charCount: charCount, on: dashScreen)
            }
        } else {
            tailPoint = fallbackDashTail(from: startCaret, charCount: charCount, on: dashScreen)
        }

        // 若小幽灵仍在原位较远，直接从当前位置掠过文字冲向文字尾；抵达文字尾瞬间绽放绿色 ✓ 涟漪！
        startGhostFlight(.dash, to: tailPoint) { [weak self] in
            self?.view.ghostState.triggerDone()
            self?.view.needsDisplay = true
        }
    }

    private func fallbackDashTail(from startCaret: NSRect, charCount: Int, on screen: NSScreen) -> NSPoint {
        let f = screen.visibleFrame
        let span = min(220, max(52, CGFloat(charCount) * 11.5))
        let targetX = (startCaret.midX + span + 42 <= f.maxX) ? (startCaret.midX + span) : max(f.minX + 42, startCaret.midX - span * 0.6)
        let syntheticEnd = NSRect(x: targetX, y: startCaret.minY, width: 2, height: startCaret.height)
        return ghostDashPoint(above: syntheticEnd, on: screen)
    }

    private func startGhostFlight(_ kind: GhostFlight.Kind, to end: NSPoint, onArrive: (() -> Void)? = nil) {
        let start = currentGhostCenter()
        let dist = hypot(end.x - start.x, end.y - start.y)
        if reduceMotion || dist < 4 {
            cancelGhostFlight(clearDock: kind == .toHome)
            if kind != .toHome { ghostDockCenter = end }
            let origin = panelOrigin(forGhostCenter: end, size: panel.frame.size)
            panel.setFrameOrigin(origin)
            if kind == .toHome {
                caretStart = nil
                view.ghostOnRight = Settings.current.companionAnchorX >= 0.5
                ensureTimer(fps: 15)
            }
            syncPanelMouseEvents()
            onArrive?()
            return
        }
        let mid = NSPoint(x: (start.x + end.x) / 2, y: (start.y + end.y) / 2)
        let lift: CGFloat = kind == .dash
            ? min(28, max(12, dist * 0.14))
            : min(76, max(20, dist * 0.16))
        let control = NSPoint(x: mid.x, y: mid.y + lift)
        let duration: TimeInterval
        switch kind {
        case .toCaret: duration = min(0.36, max(0.20, Double(dist) / 2200.0))
        case .dash:    duration = min(0.34, max(0.20, Double(dist) / 1100.0))
        case .toHome:  duration = min(0.46, max(0.28, Double(dist) / 1800.0))
        }
        ghostFlight = GhostFlight(kind: kind, start: start, control: control, end: end,
                                  duration: duration, elapsed: 0, onArrive: onArrive)
        view.ghostState.isFlying = (kind != .dash)
        view.ghostState.isDashing = (kind == .dash)
        syncPanelMouseEvents()
        ensureTimer(fps: 60)
    }

    private func cancelGhostFlight(clearDock: Bool) {
        ghostFlight = nil
        view.ghostState.isFlying = false
        view.ghostState.isDashing = false
        view.ghostState.flightVelocityX = 0
        view.ghostState.flightVelocityY = 0
        if clearDock { ghostDockCenter = nil }
    }

    private func stepGhostFlight(dt: TimeInterval) {
        guard var flight = ghostFlight else { return }
        flight.elapsed += dt
        let rawT = min(1.0, flight.elapsed / max(0.001, flight.duration))
        let u: CGFloat
        let du: CGFloat
        switch flight.kind {
        case .toCaret:
            let inv = CGFloat(1 - rawT)
            u = 1 - inv * inv * inv
            du = 3 * inv * inv
        case .dash:
            let inv = CGFloat(1 - rawT)
            u = 1 - pow(inv, 3.2)
            du = 3.2 * pow(inv, 2.2)
        case .toHome:
            let t = CGFloat(rawT)
            if t < 0.5 {
                u = 4 * t * t * t
                du = 12 * t * t
            } else {
                let inv = 2 - 2 * t
                u = 1 - inv * inv * inv / 2
                du = 3 * inv * inv
            }
        }
        let omt = 1 - u
        let pos = NSPoint(
            x: omt * omt * flight.start.x + 2 * omt * u * flight.control.x + u * u * flight.end.x,
            y: omt * omt * flight.start.y + 2 * omt * u * flight.control.y + u * u * flight.end.y
        )
        let tx = (2 * omt * (flight.control.x - flight.start.x) + 2 * u * (flight.end.x - flight.control.x)) * du
        let ty = (2 * omt * (flight.control.y - flight.start.y) + 2 * u * (flight.end.y - flight.control.y)) * du
        let scale: CGFloat = max(1, CGFloat(flight.duration) * 900)
        view.ghostState.flightVelocityX = max(-1, min(1, tx / scale))
        view.ghostState.flightVelocityY = max(-1, min(1, ty / scale))

        let origin = panelOrigin(forGhostCenter: pos, size: panel.frame.size)
        panel.setFrameOrigin(origin)

        if rawT >= 1.0 {
            ghostFlight = nil
            view.ghostState.isFlying = false
            view.ghostState.isDashing = false
            view.ghostState.flightVelocityX = 0
            view.ghostState.flightVelocityY = 0
            if flight.kind == .toHome {
                ghostDockCenter = nil
                caretStart = nil
                view.ghostOnRight = Settings.current.companionAnchorX >= 0.5
                syncPanelMouseEvents()
                ensureTimer(fps: 15)
            } else {
                ghostDockCenter = flight.end
            }
            flight.onArrive?()
        } else {
            ghostFlight = flight
        }
    }

    // MARK: 位置与大小

    /// 定下这一次出现在哪：小幽灵默认在老家锚点（说话时飞向光标）；其它皮肤在屏幕底部正中或光标下方
    private func place() {
        anchorTop = nil
        if surface.skin.isPersistentCompanion {
            if homeScreen == nil {
                homeScreen = NSScreen.main ?? NSScreen.screens.first
            }
            if screen == nil {
                screen = homeScreen
            }
            if ghostDockCenter == nil {
                view.ghostOnRight = Settings.current.companionAnchorX >= 0.5
            }
            resize(animated: false)
            return
        }
        screen = NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) } ?? NSScreen.main
        if Settings.current.hudPosition == "caret", let r = Caret.rect() {
            screen = NSScreen.screens.first { $0.frame.contains(r.origin) } ?? screen
            anchorTop = NSPoint(x: r.minX - 14, y: r.minY - 10)
        }
        resize(animated: false)
    }

    private func frame(for size: NSSize) -> NSRect {
        cardFrame(for: size).insetBy(dx: -shadowMargin, dy: -shadowMargin)
    }

    private func cardFrame(for size: NSSize) -> NSRect {
        if surface.skin.isPersistentCompanion {
            let center = ghostFlight != nil ? currentGhostCenter() : (ghostDockCenter ?? ghostHomeCenter())
            return NSRect(origin: panelOrigin(forGhostCenter: center, size: size), size: size)
        }
        guard let f = (screen ?? NSScreen.main ?? NSScreen.screens.first)?.visibleFrame else {
            return NSRect(origin: .zero, size: size)
        }
        if let a = anchorTop {
            let x = min(max(a.x, f.minX + 8), f.maxX - size.width - 8)
            let y = max(a.y - size.height, f.minY + 8)
            return NSRect(x: x, y: y, width: size.width, height: size.height)
        }
        return NSRect(x: (f.midX - size.width / 2).rounded(), y: f.minY + 64, width: size.width, height: size.height)
    }

    private func resize(animated: Bool) {
        let size = view.desiredSize()
        targetSize = size
        let target = frame(for: size)
        // 旧的收起动画还在飞时，目标可能碰巧等于窗口当前大小，候选仍须替换旧动画。
        guard target != panel.frame || hasEditChoices else { return }
        if animated && visible && !reduceMotion {
            NSAnimationContext.runAnimationGroup { c in
                c.duration = 0.24
                c.timingFunction = Self.easeOutExpo
                panel.animator().setFrame(target, display: true)
            } completionHandler: { [weak self] in self?.panel.invalidateShadow() }
        } else if visible && (shadowMargin > 0 || hasEditChoices) && !reduceMotion {
            // 收音或打开候选时可能打断上一轮的尺寸动画，替换旧动画，防止其回写旧尺寸。
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0
                panel.animator().setFrame(target, display: true)
            }
        } else {
            panel.setFrame(target, display: true)
            panel.invalidateShadow()
        }
    }

    private func present() {
        hideWork?.cancel()
        if !visible {
            visible = true
            let target = frame(for: targetSize)
            let entryFrame = reduceMotion ? target : target.offsetBy(dx: 0, dy: -6)
            panel.alphaValue = 0
            panel.setFrame(entryFrame, display: true)
            panel.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { c in
                c.duration = reduceMotion ? 0.10 : 0.16
                c.timingFunction = Self.easeOutExpo
                panel.animator().setFrame(target, display: true)
                panel.animator().alphaValue = 1
            } completionHandler: { [weak self] in self?.panel.invalidateShadow() }
        }
        ensureTimer(fps: 60)
    }

    private func ensureTimer(fps: Double) {
        if timer != nil && timerFPS == fps { return }
        timer?.invalidate()
        timerFPS = fps
        let t = Timer(timeInterval: 1.0 / fps, repeats: true) { [weak self] _ in
            guard let self else { return }
            if let choices = self.view.editChoices {
                // 等旧的入场和尺寸动画结束并校准，随后停止逐帧更新，候选由按钮响应交互。
                let target = self.frame(for: self.targetSize)
                if self.panel.frame != target { self.panel.setFrame(target, display: true) }
                if ProcessInfo.processInfo.systemUptime - choices.opened > 0.4 {
                    self.timer?.invalidate()
                    self.timer = nil
                    self.timerFPS = 0
                }
                return
            }
            self.stepGhostFlight(dt: 1.0 / fps)
            self.view.tick(dt: 1.0 / fps)
            // 预览换行和静音提示出现时，窗口大小一起平滑变化（飞行中不插队改 frame）。
            if self.ghostFlight == nil, self.view.desiredSize() != self.targetSize { self.resize(animated: true) }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    /// 临界阻尼平滑减速：展开、换行稳健跟手，不做多余回弹。
    private static let easeOutExpo = CAMediaTimingFunction(controlPoints: 0.22, 1, 0.36, 1)
    /// 干脆利落的退场曲线。
    private static let easeInQuick = CAMediaTimingFunction(controlPoints: 0.4, 0, 1, 1)
}

// MARK: - 胶囊里面画的东西

private class CapsuleButton: NSButton {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

// 选项可能是很长的整段替换文字。保留全文和换行，滚动列表时始终可取消。
fileprivate final class EditChoices: NSView {
    let opened = ProcessInfo.processInfo.systemUptime
    var pick: ((Int?) -> Void)?
    override var isFlipped: Bool { true }
    private final class List: NSView { override var isFlipped: Bool { true } }
    private final class Row: CapsuleButton {
        override var isFlipped: Bool { true }
        var number = 0
        private var hover = false { didSet { needsDisplay = true } }
        private var text: NSAttributedString {
            // 不改按钮的原始标题，保留完整的辅助功能描述。
            let prefix = "第\(number)处  "
            let located = title.hasPrefix(prefix)
            let label = located ? String(title.dropFirst(prefix.count)) : title
            let value = NSMutableAttributedString(string: label, attributes: [
                .font: NSFont.systemFont(ofSize: 14), .foregroundColor: UI.titleInk
            ])
            if located, let start = label.firstIndex(of: "【"), let end = label[start...].firstIndex(of: "】") {
                let span = NSRange(start...end, in: label)
                let word = String(label[label.index(after: start)..<end])
                value.replaceCharacters(in: span, with: NSAttributedString(string: word, attributes: [
                    .font: NSFont.systemFont(ofSize: 14, weight: .semibold), .foregroundColor: SelectionPreview.accent
                ]))
            }
            return value
        }
        func height(width: CGFloat) -> CGFloat {
            let size = NSSize(width: width - 44, height: .greatestFiniteMagnitude)
            return ceil(text.boundingRect(with: size, options: [.usesLineFragmentOrigin]).height) + 16
        }
        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            trackingAreas.forEach(removeTrackingArea)
            addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
        }
        override func mouseEntered(with event: NSEvent) { hover = true }
        override func mouseExited(with event: NSEvent) { hover = false }
        override func draw(_ dirty: NSRect) {
            if hover || isHighlighted {
                SelectionPreview.accent.withAlphaComponent(0.1).setFill()
                NSBezierPath(roundedRect: bounds, xRadius: 8, yRadius: 8).fill()
            }
            let numberBox = NSRect(x: 8, y: 8, width: 18, height: 18)
            UI.groupBG.setFill()
            NSBezierPath(roundedRect: numberBox, xRadius: 5, yRadius: 5).fill()
            let digit = NSAttributedString(string: String(number), attributes: [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium), .foregroundColor: UI.mutedInk
            ])
            digit.draw(at: NSPoint(x: floor(numberBox.midX - digit.size().width / 2), y: 10))
            text.draw(with: NSRect(x: 35, y: 8, width: bounds.width - 44, height: bounds.height - 16),
                      options: [.usesLineFragmentOrigin])
        }
    }

    private(set) var detailField: NSTextField?

    init(prompt: String, labels: [String], width: CGFloat, document: NSAttributedString?, state: Capsule.EditState) {
        super.init(frame: .zero)
        let inset: CGFloat = 18
        if let document {
            let body = UI.wrapping("", size: 16, color: UI.titleInk, width: width - inset * 2)
            body.attributedStringValue = document
            let height = ceil(body.intrinsicContentSize.height) + 3
            body.frame = NSRect(x: 0, y: 0, width: body.preferredMaxLayoutWidth, height: height)
            let scroll = NSScrollView(frame: NSRect(x: inset, y: 16, width: body.frame.width, height: min(230, height)))
            scroll.drawsBackground = false
            scroll.hasVerticalScroller = true
            scroll.autohidesScrollers = true
            scroll.scrollerStyle = .overlay
            scroll.documentView = body
            scroll.contentView.scroll(to: NSPoint(x: 0, y: body.isFlipped ? 0 : max(0, height - 230)))
            addSubview(scroll)
            var footerY = scroll.frame.maxY + 6

            if state == .review, !prompt.isEmpty {
                let note = UI.wrapping(prompt, width: body.frame.width)
                note.frame = NSRect(x: inset, y: footerY, width: body.frame.width, height: ceil(note.intrinsicContentSize.height))
                addSubview(note)
                footerY = note.frame.maxY + 5
            }

            // 底栏是键盘操作提示，不提供鼠标写回入口。
            let symbol = state == .review ? "checkmark.circle.fill" : state == .listening ? "waveform" : "ellipsis"
            let mark = NSImageView(frame: NSRect(x: inset, y: footerY + 4, width: 18, height: 18))
            mark.image = NSImage(systemSymbolName: symbol, accessibilityDescription: state == .listening ? "正在听" : nil)
            mark.contentTintColor = SelectionPreview.accent
            addSubview(mark)
            let detail = UI.label(prompt, size: 13, weight: .medium, color: state == .processing ? UI.mutedInk : SelectionPreview.accent)
            detail.lineBreakMode = .byTruncatingHead
            if state == .review {
                let hint = NSMutableAttributedString(string: "短按或回车确认", attributes: [
                    .font: NSFont.systemFont(ofSize: 12, weight: .medium), .foregroundColor: SelectionPreview.accent
                ])
                hint.append(NSAttributedString(string: "   ·   长按继续改", attributes: [
                    .font: NSFont.systemFont(ofSize: 12), .foregroundColor: UI.mutedInk
                ]))
                detail.attributedStringValue = hint
                detail.setAccessibilityHelp("短按听写键或按回车确认，长按继续修改，D 切换对照，Esc 取消")
            }
            detail.sizeToFit()
            detail.frame = NSRect(x: inset + 23, y: footerY + floor((26 - detail.frame.height) / 2),
                                  width: body.frame.width - 23, height: detail.frame.height)
            if state == .listening { detailField = detail }
            addSubview(detail)
            setFrameSize(NSSize(width: width, height: footerY + 36))
        } else {
            let closeX = width - 38
            let cancel = CapsuleButton(title: "取消", target: nil, action: nil)
            cancel.refusesFirstResponder = true
            cancel.isBordered = false
            cancel.imagePosition = .imageOnly
            cancel.image = NSImage(systemSymbolName: "xmark", accessibilityDescription: "取消")?
                .withSymbolConfiguration(.init(pointSize: 12, weight: .medium))
            cancel.contentTintColor = UI.mutedInk
            cancel.frame = NSRect(x: closeX, y: 9, width: 26, height: 26)
            cancel.toolTip = "取消（Esc）"
            cancel.onAction { [weak self] _ in self?.pick?(nil) }
            addSubview(cancel)
            let title = UI.wrapping(prompt, size: 13, color: UI.mutedInk, width: closeX - inset - 6)
            title.font = .systemFont(ofSize: 13, weight: .medium)
            title.frame = NSRect(x: inset, y: 14, width: title.preferredMaxLayoutWidth, height: ceil(title.intrinsicContentSize.height))
            addSubview(title)
            let list = List()
            let rowWidth = width - 24
            var y: CGFloat = 0
            for (index, label) in labels.enumerated() {
                let row = Row(title: label, target: nil, action: nil)
                row.number = index + 1
                row.refusesFirstResponder = true
                row.frame = NSRect(x: 0, y: y, width: rowWidth, height: row.height(width: rowWidth))
                row.onAction { [weak self] _ in self?.pick?(index) }
                list.addSubview(row)
                y = row.frame.maxY + 2
            }
            list.frame = NSRect(x: 0, y: 0, width: rowWidth, height: y - 2)
            let scroll = NSScrollView(frame: NSRect(x: 12, y: title.frame.maxY + 7, width: rowWidth, height: min(320, list.frame.height)))
            scroll.drawsBackground = false
            scroll.hasVerticalScroller = true
            scroll.autohidesScrollers = true
            scroll.scrollerStyle = .overlay
            scroll.documentView = list
            addSubview(scroll)
            let hint = UI.label("按数字键或长按说序号", size: 12, color: UI.mutedInk)
            hint.sizeToFit()
            hint.setFrameOrigin(NSPoint(x: inset, y: scroll.frame.maxY + 6))
            addSubview(hint)
            setFrameSize(NSSize(width: width, height: hint.frame.maxY + 13))
        }
    }
    required init?(coder: NSCoder) { fatalError() }
}

final class CapsuleView: NSView {
    var mode = Capsule.Mode.listening {
        didSet {
            if oldValue != mode {
                delivered = false
                fromListening = oldValue == .listening && mode == .thinking
                if mode == .thinking {
                    if oldValue != .listening { halo = .resting }
                } else {
                    halo = AntigravityHalo()
                }
                modeChangedAt = ProcessInfo.processInfo.systemUptime
            }
            needsDisplay = true
        }
    }
    // 「没听到声音」只在按下以后一直没出过人声时提示；说过话以后句间停顿不算
    var target: Float = 0 { didSet { if target > 0 { heard = true } } }
    private var halo = AntigravityHalo()
    private var level: Float = 0
    private var hist = [Float](repeating: 0, count: 80)
    private var frame_ = 0
    private var start = Date()
    private var frozen: TimeInterval?
    private var heard = false
    private var preview = ""
    private var livePreview = LivePreview()
    private var previewHeight: CGFloat = 0
    private var modeChangedAt: TimeInterval = 0
    private var reduceMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    var skin = CapsuleSkin.intelligence {
        didSet {
            if oldValue != skin { halo = mode == .thinking ? .resting : AntigravityHalo() }
            previewHeight = 0
            needsDisplay = true
        }
    }
    var isEditingSelection = false {
        didSet { listeningLabel = isEditingSelection ? "说指令" : "正在听" }
    }
    var thinkingLabel: String { isEditingSelection ? "编辑中" : "识别中" }
    private var fromListening = false
    private(set) var delivered = false

    func markDelivered() {
        guard mode == .thinking else { return }
        delivered = true
        needsDisplay = true
    }

    var listeningLabel = "正在听" { didSet { needsDisplay = true } }
    var ghostState = GhostState()
    var ghostOnRight = false { didSet { needsLayout = true; needsDisplay = true } }
    var onDragStart: ((NSPoint) -> Void)?
    var onDragMove: ((NSPoint) -> Void)?
    var onDragEnd: ((NSPoint, Bool) -> Void)?
    var onContextMenu: (() -> NSMenu?)?
    private var mouseDownScreen: NSPoint?
    private var draggedDuringPress = false

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    private var darkAppearance: Bool { effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua }
    private var google: CapsuleSkin.GooglePalette { CapsuleSkin.googlePalette(dark: darkAppearance) }
    private var textInk: NSColor {
        if skin == .glass { return skin.glassInk(dark: darkAppearance) }
        if skin == .antigravity || skin == .ghost { return google.ink }
        return .labelColor
    }
    private var secondaryInk: NSColor {
        if skin == .glass { return skin.glassSecondaryInk(dark: darkAppearance) }
        if skin == .antigravity || skin == .ghost { return google.secondaryInk }
        return .secondaryLabelColor
    }

    static let maxLines = 3
    static let red = NSColor(hex: 0xff453a)

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { skin.isPersistentCompanion }

    private var switchButton: NSButton?
    fileprivate var editChoices: EditChoices? { didSet { needsDisplay = true } }
    var hasSwitchButton: Bool { switchButton != nil }

    func offerMicrophoneSwitch(_ action: @escaping () -> Void) {
        removeMicrophoneSwitch()
        let button = CapsuleButton(title: "切到内建麦克风", target: nil, action: nil)
        button.bezelStyle = .rounded
        button.controlSize = .small
        button.refusesFirstResponder = true
        button.sizeToFit()
        button.onAction { _ in action() }
        switchButton = button
        addSubview(button)
        needsLayout = true
    }

    func removeMicrophoneSwitch() {
        switchButton?.isEnabled = false
        switchButton?.removeFromSuperview()
        switchButton = nil
    }

    func hitsMicrophoneButton(at point: NSPoint) -> Bool { switchButton?.frame.contains(point) == true }

    private var ghostShowsBubble: Bool {
        guard skin == .ghost else { return false }
        if expanded || (isEditingSelection && (mode == .listening || mode == .thinking)) { return true }
        if case .note = mode { return true }
        return false
    }

    private func ghostCenter(in b: NSRect) -> CGPoint {
        let half = GhostCompanion.slotSize / 2
        return CGPoint(x: ghostOnRight ? b.width - half : half, y: b.height - half)
    }

    private func ghostBubbleRect(in b: NSRect) -> NSRect {
        guard ghostShowsBubble else { return .zero }
        let slot = GhostCompanion.slotSize
        let gap = GhostCompanion.bubbleGap
        let pad: CGFloat = 4
        let bw = max(0, b.width - slot - gap - pad)
        let bx: CGFloat = ghostOnRight ? pad : (slot + gap)
        if expanded {
            let textH = min(textHeight(previewLayoutWidth()), skin.lineHeight * CGFloat(Self.maxLines))
            let bh = min(max(44, b.height - pad * 2), max(44, textH + 22))
            let by = min(b.height - pad - bh, max(pad, (b.height - bh) / 2))
            return NSRect(x: bx, y: by, width: bw, height: bh)
        }
        let bh: CGFloat = 42
        return NSRect(x: bx, y: (b.height - bh) / 2, width: bw, height: bh)
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        if editChoices != nil { return super.hitTest(point) }
        let local = superview.map { convert(point, from: $0) } ?? point
        if let button = switchButton, button.frame.contains(local) {
            return button
        }
        if skin.isPersistentCompanion {
            let c = ghostCenter(in: bounds)
            if hypot(local.x - c.x, local.y - c.y) <= 32 {
                return self
            }
            return nil
        }
        return super.hitTest(point)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        guard skin.isPersistentCompanion else { return }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }

    override func mouseEntered(with event: NSEvent) {
        guard skin.isPersistentCompanion else { return }
        ghostState.isHovered = true
        ghostState.wake()
        needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
        guard skin.isPersistentCompanion else { return }
        ghostState.isHovered = false
        needsDisplay = true
    }

    override func mouseDown(with event: NSEvent) {
        guard skin.isPersistentCompanion else { super.mouseDown(with: event); return }
        if event.modifierFlags.contains(.control) {
            popCompanionMenu()
            return
        }
        mouseDownScreen = NSEvent.mouseLocation
        draggedDuringPress = false
        onDragStart?(NSEvent.mouseLocation)
    }

    override func mouseDragged(with event: NSEvent) {
        guard skin.isPersistentCompanion, let start = mouseDownScreen else { super.mouseDragged(with: event); return }
        let now = NSEvent.mouseLocation
        if hypot(now.x - start.x, now.y - start.y) > 3 { draggedDuringPress = true }
        onDragMove?(now)
    }

    override func mouseUp(with event: NSEvent) {
        guard skin.isPersistentCompanion, mouseDownScreen != nil else { super.mouseUp(with: event); return }
        mouseDownScreen = nil
        onDragEnd?(NSEvent.mouseLocation, draggedDuringPress)
        draggedDuringPress = false
    }

    override func rightMouseDown(with event: NSEvent) {
        guard skin.isPersistentCompanion else { super.rightMouseDown(with: event); return }
        popCompanionMenu()
    }

    private func popCompanionMenu() {
        ghostState.isMenuOpen = true
        ghostState.wake()
        ghostState.opacity = 1.0
        needsDisplay = true
        displayIfNeeded()
        guard let menu = onContextMenu?() else {
            ghostState.isMenuOpen = false
            return
        }
        let c = ghostCenter(in: bounds)
        menu.popUp(positioning: nil, at: NSPoint(x: c.x, y: c.y - 16), in: self)
        ghostState.isMenuOpen = false
        needsDisplay = true
    }

    override func layout() {
        super.layout()
        if let button = switchButton {
            if skin == .ghost {
                let bubble = ghostBubbleRect(in: bounds)
                button.setFrameOrigin(NSPoint(x: bubble.maxX - skin.trailingInset - button.frame.width,
                                              y: bubble.midY - button.frame.height / 2))
            } else {
                button.setFrameOrigin(NSPoint(x: bounds.maxX - skin.trailingInset - button.frame.width,
                                              y: (bounds.height - button.frame.height) / 2))
            }
        }
    }

    func reset(to mode: Capsule.Mode? = nil) {
        if let mode { self.mode = mode }
        start = Date()
        frame_ = 0
        heard = false
        frozen = nil
        halo = self.mode == .thinking ? .resting : AntigravityHalo()
        level = 0
        target = 0
        hist = hist.map { _ in 0 }
        delivered = false
        fromListening = false
        modeChangedAt = 0
        clearPreview()
    }

    func freeze() {
        frozen = Date().timeIntervalSince(start)
        livePreview.finish(at: ProcessInfo.processInfo.systemUptime)
    }

    func clearPreview() {
        preview = ""
        livePreview = LivePreview()
        previewHeight = 0
    }

    func setPreview(_ text: String) {
        livePreview.update(text, at: ProcessInfo.processInfo.systemUptime, animated: !reduceMotion)
        preview = text
        if !text.isEmpty { heard = true }
        let layoutW = previewLayoutWidth()
        if previewHeight == 0 { previewHeight = textHeight(layoutW) }
        needsDisplay = true
    }

    private func previewLayoutWidth() -> CGFloat {
        if skin == .ghost {
            let bubbleW = skin.expandedWidth - GhostCompanion.slotSize - GhostCompanion.bubbleGap - 4
            return max(60, bubbleW - skin.inset * 2)
        }
        return skin.expandedWidth - skin.inset * 2
    }

    var expanded: Bool { !preview.isEmpty && (mode == .listening || mode == .thinking) }
    private var elapsed: TimeInterval { frozen ?? Date().timeIntervalSince(start) }
    private var quiet: Bool { mode == .listening && !heard && elapsed > 2 }

    func tick(dt: TimeInterval = 1.0 / 60) {
        // 快攻慢放非对称平滑：开口瞬间跟手抬起，音节回落柔和带阻尼。
        let coeff: Float = target > level ? 0.56 : 0.18
        level += (target - level) * coeff
        if skin == .antigravity && mode == .listening {
            halo.tick(target: target, dt: dt)
        } else if skin == .antigravity && mode == .thinking {
            halo.settle(dt: dt, reduceMotion: reduceMotion)
        }
        if !preview.isEmpty {
            let height = textHeight(previewLayoutWidth())
            previewHeight = (reduceMotion || previewHeight == 0) ? height : previewHeight + (height - previewHeight) * 0.24
        }
        if skin.isPersistentCompanion {
            ghostState.tick(dt: dt, mode: mode, quiet: quiet, ghostOnRight: ghostOnRight, reduceMotion: reduceMotion)
        }
        frame_ += 1
        if frame_ % 2 == 0 { hist.removeFirst(); hist.append(level) }
        needsDisplay = true
    }

    // MARK: 尺寸

    private func textHeight(_ width: CGFloat) -> CGFloat {
        let h = attributed(preview).boundingRect(with: NSSize(width: width, height: 10_000),
                                                 options: [.usesLineFragmentOrigin]).height
        return max(skin.lineHeight, (h / skin.lineHeight).rounded() * skin.lineHeight)
    }

    func desiredSize() -> NSSize {
        if let editChoices { return editChoices.frame.size }
        if skin == .ghost {
            if !ghostShowsBubble {
                return NSSize(width: GhostCompanion.slotSize, height: GhostCompanion.slotSize)
            }
            if expanded {
                let h = min(textHeight(previewLayoutWidth()), skin.lineHeight * CGFloat(Self.maxLines))
                let bubbleH = max(44, h + 22)
                return NSSize(width: skin.expandedWidth, height: max(GhostCompanion.slotSize, bubbleH + 8))
            }
            let bubbleW = 14 + contentWidth() + skin.trailingInset
            return NSSize(width: (GhostCompanion.slotSize + GhostCompanion.bubbleGap + bubbleW + 4).rounded(),
                          height: GhostCompanion.slotSize)
        }
        if expanded {
            let h = min(textHeight(previewLayoutWidth()), skin.lineHeight * CGFloat(Self.maxLines))
            return NSSize(width: skin.expandedWidth, height: skin.rowHeight + skin.topInset + h + skin.previewBottomGap)
        }
        return NSSize(width: (skin.contentX + contentWidth() + skin.trailingInset).rounded(), height: skin.rowHeight)
    }

    private func formattedTime() -> String {
        let t = max(0, Int(elapsed))
        return "\(t / 60):" + String(format: "%02d", t % 60)
    }

    /// 按当前皮肤计时字体动态测量，消除小字号皮肤右侧死板空洞。
    private func timerWidth() -> CGFloat {
        max(width("0:00", skin.timeFont), width(formattedTime(), skin.timeFont))
    }

    private func contentWidth() -> CGFloat {
        let tW = timerWidth()
        switch mode {
        case .idle:
            return 0
        case .listening:
            if quiet { return width(Self.quietText, skin.messageFont) + 10 + tW }
            if skin == .antigravity || isEditingSelection { return width(listeningLabel, skin.messageFont) + 16 + tW }
            let gap: CGFloat = skin == .minimal ? 8 : 10
            return skin.waveWidth + gap + tW
        case .thinking:
            if skin == .antigravity {
                return width(thinkingLabel, skin.messageFont) + 16 + tW
            }
            let dotsW: CGFloat = skin == .minimal ? 18 : 22
            return width(thinkingLabel, skin.messageFont) + 9 + dotsW + 12 + tW
        case .done(let n):
            return ceil(pairedText("已输入", "\(n) 字").size().width) + (skin == .ghost ? 18 : 0)
        case .miss:
            return width("没听清，再说一次", skin.messageFont)
        case .offline:
            return ceil(pairedText("连不上识别服务", "正在重试").size().width)
        case .note(_, let t):
            return width(t, skin.messageFont) + (switchButton.map { 10 + $0.frame.width } ?? 0)
        }
    }

    private static let quietText = "没听到声音，靠近一点说"

    private func width(_ s: String, _ f: NSFont) -> CGFloat { ceil((s as NSString).size(withAttributes: [.font: f]).width) }

    /// 合并主次文案到同一个 NSAttributedString，由 CoreText 保证精确的字形基线对齐。
    private func pairedText(_ primary: String, _ secondary: String) -> NSAttributedString {
        let result = NSMutableAttributedString(
            string: primary,
            attributes: [.font: skin.messageFont, .foregroundColor: textInk]
        )
        let spacer = NSAttributedString(
            string: " ",
            attributes: [.font: skin.smallFont, .kern: 3.0]
        )
        let tail = NSAttributedString(
            string: secondary,
            attributes: [.font: skin.smallFont, .foregroundColor: secondaryInk]
        )
        result.append(spacer)
        result.append(tail)
        return result
    }

    private func stateFadeAlpha() -> CGFloat {
        // 收音与识别共用一张卡片，切换时计时和徽标保持可见。
        if skin == .antigravity && mode == .thinking { return 1 }
        guard !reduceMotion, modeChangedAt > 0 else { return 1 }
        let dt = ProcessInfo.processInfo.systemUptime - modeChangedAt
        if dt >= 0.14 { return 1 }
        let t = max(0, min(1, dt / 0.14))
        let eased = t * t * (3 - 2 * t)
        return CGFloat(0.35 + 0.65 * eased)
    }

    // MARK: 画

    override func draw(_ dirty: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let b = bounds
        let reduceTransparency = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
            || NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast

        if editChoices != nil {
            UI.cardBG.setFill()
            NSBezierPath(roundedRect: b, xRadius: skin.radius, yRadius: skin.radius).fill()
            return
        }

        if skin == .ghost {
            drawGhostMode(ctx, b, reduceTransparency: reduceTransparency)
            return
        }

        let shape = NSBezierPath(roundedRect: b, xRadius: skin.radius, yRadius: skin.radius)
        skin.background(dark: darkAppearance, reduceTransparency: reduceTransparency).setFill()
        shape.fill()

        switch skin {
        case .glass:
            drawGlassChrome(ctx, b, reduceTransparency: reduceTransparency)
        case .antigravity:
            drawAntigravityChrome(ctx, b)
        case .minimal:
            drawMinimalChrome(ctx, b)
        case .intelligence:
            if mode == .listening || mode == .thinking {
                drawListeningGlow(ctx, b)
            } else {
                drawIntelligenceIdleRim(b)
            }
        case .ghost:
            break
        }

        let ink = textInk
        let isExpanded = !preview.isEmpty && b.height > skin.rowHeight + 8

        if isExpanded {
            drawPreview(ctx, b)
            if skin == .antigravity {
                google.divider.setFill()
                let px = 1 / (window?.backingScaleFactor ?? 2)
                let y = b.height - skin.rowHeight - 2
                NSRect(x: skin.inset, y: y, width: max(0, b.width - skin.inset * 2), height: px).fill()
            }
        }

        let cy = b.height - skin.rowHeight / 2
        let badge = NSRect(x: skin.badgeX, y: cy - skin.badgeSize / 2, width: skin.badgeSize, height: skin.badgeSize)
        var x = skin.contentX
        let now = Date()

        ctx.saveGState()
        ctx.setAlpha(stateFadeAlpha())

        switch mode {
        case .idle:
            break
        case .listening:
            drawListeningBadge(ctx, badge)

            drawTime(cy, b)

            if quiet {
                drawText(Self.quietText, skin.messageFont, ink, x: x, cy: cy)
            } else if skin == .antigravity || isEditingSelection {
                // Antigravity 移除波形图，由全幅拱形光晕独担音量动态反馈；展开时状态字降为次要灰阶，视线聚焦文字。
                let labelFont = isExpanded ? skin.smallFont : skin.messageFont
                let labelColor = isExpanded ? secondaryInk : ink
                drawText(listeningLabel, labelFont, labelColor, x: x, cy: cy)
            } else {
                drawWaveform(ctx, b, startX: x, cy: cy, now: now.timeIntervalSinceReferenceDate, ink: ink)
            }

        case .thinking:
            if skin == .intelligence { drawShimmer(ctx, b, now) }
            if skin == .antigravity {
                drawProcessingBadge(ctx, badge, now)
                drawText(delivered ? (isEditingSelection ? "已编辑" : "已输入") : thinkingLabel, isExpanded ? skin.smallFont : skin.messageFont,
                         isExpanded ? secondaryInk : ink, x: x, cy: cy)
            } else {
                drawProcessingBadge(ctx, badge, now)
                x += drawText(delivered ? (isEditingSelection ? "已编辑" : "已输入") : thinkingLabel, skin.messageFont, ink, x: x, cy: cy) + 9
                let dotSize: CGFloat = skin == .minimal ? 3.2 : 3.8
                let dotStep: CGFloat = skin == .minimal ? 6.5 : 7.5
                for i in 0..<3 where !delivered {
                    let phase = (now.timeIntervalSinceReferenceDate - Double(i) * 0.14).truncatingRemainder(dividingBy: 1)
                    let normPhase = phase < 0 ? phase + 1 : phase
                    let lift = reduceMotion ? 0 : (normPhase < 0.42 ? sin(normPhase / 0.42 * .pi) : 0)
                    ink.withAlphaComponent(0.32 + 0.68 * lift).setFill()
                    NSBezierPath(ovalIn: NSRect(x: x + CGFloat(i) * dotStep,
                                                y: cy - dotSize / 2 - 2.2 * lift,
                                                width: dotSize, height: dotSize)).fill()
                }
            }
            drawTime(cy, b)

        case .done(let n):
            drawSymbol("checkmark", in: badge, tint: darkAppearance ? NSColor(hex: 0x78D79D) : NSColor(hex: 0x147643))
            drawAttributed(pairedText("已输入", "\(n) 字"), x: x, cy: cy)

        case .miss:
            drawSymbol("questionmark", in: badge, tint: ink)
            drawText("没听清，再说一次", skin.messageFont, ink, x: x, cy: cy)

        case .offline:
            drawSymbol("wifi.slash", in: badge, tint: darkAppearance ? NSColor(hex: 0xFFD477) : NSColor(hex: 0x955000))
            drawAttributed(pairedText("连不上识别服务", "正在重试"), x: x, cy: cy)

        case .note(let sym, let t):
            drawSymbol(sym, in: badge, tint: ink)
            drawText(t, skin.messageFont, ink, x: x, cy: cy)
        }

        ctx.restoreGState()
    }

    // MARK: - 徽章与文字绘制

    private func drawSymbol(_ symbol: String, in r: NSRect, tint: NSColor) {
        let pointSize: CGFloat = skin == .minimal ? 11 : 14
        let cfg = NSImage.SymbolConfiguration(pointSize: pointSize, weight: .medium).applying(.init(paletteColors: [tint]))
        guard let img = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?.withSymbolConfiguration(cfg) else { return }
        let s = img.size
        let scale = window?.backingScaleFactor ?? 1
        let x = ((r.midX - s.width / 2) * scale).rounded() / scale
        let y = ((r.midY - s.height / 2) * scale).rounded() / scale
        img.draw(in: NSRect(x: x, y: y, width: s.width, height: s.height),
                 from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }

    /// 极简平面收音状态：一颗克制的呼吸信号红点，余光 0.1 秒可辨识在录音。
    private func drawMinimalSignalDot(_ ctx: CGContext, _ badge: NSRect) {
        let center = CGPoint(x: badge.midX, y: badge.midY)
        let pulse: CGFloat = reduceMotion ? 1.0 : (0.85 + CGFloat(level) * 0.35)
        let radius = 3.4 * pulse
        ctx.saveGState()
        ctx.setFillColor(Self.red.cgColor)
        ctx.fillEllipse(in: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2))
        ctx.restoreGState()
    }

    @discardableResult
    private func drawText(_ s: String, _ f: NSFont, _ c: NSColor, x: CGFloat, cy: CGFloat) -> CGFloat {
        let a: [NSAttributedString.Key: Any] = [.font: f, .foregroundColor: c]
        let size = (s as NSString).size(withAttributes: a)
        (s as NSString).draw(at: NSPoint(x: x, y: cy - size.height / 2), withAttributes: a)
        return ceil(size.width)
    }

    private func drawAttributed(_ s: NSAttributedString, x: CGFloat, cy: CGFloat) {
        let size = s.size()
        s.draw(at: NSPoint(x: x, y: cy - size.height / 2))
    }

    private func drawTime(_ cy: CGFloat, _ b: NSRect) {
        let s = formattedTime()
        let color: NSColor
        if skin == .antigravity && (mode == .listening || mode == .thinking) {
            color = darkAppearance ? NSColor(hex: 0xD4DEEC) : NSColor(hex: 0x394555)
        } else {
            color = (skin == .glass || skin == .antigravity) ? secondaryInk : NSColor.labelColor.withAlphaComponent(0.65)
        }
        let a: [NSAttributedString.Key: Any] = [.font: skin.timeFont, .foregroundColor: color]
        let size = (s as NSString).size(withAttributes: a)
        (s as NSString).draw(at: NSPoint(x: b.width - skin.trailingInset - size.width, y: cy - size.height / 2), withAttributes: a)
    }

    /// 带两端余弦羽化包络与微弱静默呼吸基线的声波柱。
    private func drawWaveform(_ ctx: CGContext, _ b: NSRect, startX: CGFloat, cy: CGFloat, now: TimeInterval, ink: NSColor) {
        let step: CGFloat
        let barW: CGFloat
        let minH: CGFloat
        let maxH: CGFloat
        switch skin {
        case .minimal:
            step = 4.0; barW = 1.8; minH = 2.0; maxH = 11.5
        case .glass:
            step = 4.6; barW = 2.4; minH = 2.4; maxH = 18.5
        default:
            step = 4.8; barW = 2.6; minH = 2.6; maxH = 20.0
        }
        let gap: CGFloat = skin == .minimal ? 8 : 10
        let avail = b.width - startX - gap - timerWidth() - skin.trailingInset
        let count = max(0, Int(avail / step))
        guard count > 0 else { return }
        let vals = Array(hist.suffix(count))
        for (i, v) in vals.enumerated() {
            let edgeDist = min(i, count - 1 - i)
            let env: CGFloat = edgeDist < 4 ? (0.32 + 0.68 * sin(CGFloat(edgeDist + 1) / 5.0 * (.pi / 2))) : 1
            let idle: CGFloat = reduceMotion ? 0 : 0.025 * (sin(CGFloat(now) * 3.2 + CGFloat(i) * 0.45) + 1)
            let h = max(minH, (minH + (CGFloat(v) + idle) * maxH) * env)
            let bar = NSRect(x: startX + CGFloat(i) * step, y: cy - h / 2, width: barW, height: h)
            ink.withAlphaComponent((0.34 + CGFloat(v) * 0.62) * env).setFill()
            NSBezierPath(roundedRect: bar, xRadius: barW / 2, yRadius: barW / 2).fill()
        }
    }

    // MARK: - 各皮肤表面与光效

    /// 极简平面：1 物理像素（Retina 0.5pt）精密轮廓线，确保在纯白或纯黑窗口上边界依然利落。
    private func drawMinimalChrome(_ ctx: CGContext, _ b: NSRect) {
        let px = 1 / (window?.backingScaleFactor ?? 2)
        let inset = px / 2
        let rim = NSBezierPath(roundedRect: b.insetBy(dx: inset, dy: inset),
                               xRadius: max(0, skin.radius - inset),
                               yRadius: max(0, skin.radius - inset))
        skin.minimalBorder(dark: darkAppearance).setStroke()
        rim.lineWidth = px
        rim.stroke()
    }

    /// 通透玻璃：顶部柔和内反光 + 上亮下淡方向性菲涅尔光学描边。
    private func drawGlassChrome(_ ctx: CGContext, _ b: NSRect, reduceTransparency: Bool) {
        if !reduceTransparency {
            ctx.saveGState()
            ctx.addPath(CGPath(roundedRect: b, cornerWidth: skin.radius, cornerHeight: skin.radius, transform: nil))
            ctx.clip()
            let topSheen = darkAppearance ? NSColor(white: 1, alpha: 0.11).cgColor : NSColor(white: 1, alpha: 0.48).cgColor
            let clear = NSColor(white: 1, alpha: 0).cgColor
            if let sheen = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: [topSheen, clear] as CFArray, locations: [0, 1]) {
                ctx.drawLinearGradient(sheen, start: CGPoint(x: 0, y: 0), end: CGPoint(x: 0, y: b.height * 0.52), options: [])
            }
            ctx.restoreGState()
        }

        // 方向性菲涅尔光学描边（顶亮、中柔、底淡）
        ctx.saveGState()
        let rimRect = b.insetBy(dx: 0.5, dy: 0.5)
        let rimPath = CGPath(roundedRect: rimRect, cornerWidth: max(0, skin.radius - 0.5), cornerHeight: max(0, skin.radius - 0.5), transform: nil)
        ctx.addPath(rimPath.copy(strokingWithWidth: 1, lineCap: .round, lineJoin: .round, miterLimit: 1))
        ctx.clip()
        let rimColors: [CGColor] = darkAppearance
            ? [NSColor(white: 1, alpha: 0.21).cgColor, NSColor(white: 1, alpha: 0.08).cgColor, NSColor(white: 1, alpha: 0.04).cgColor]
            : [NSColor(white: 1, alpha: 0.58).cgColor, NSColor(hex: 0x0F172A, alpha: 0.05).cgColor, NSColor(hex: 0x0F172A, alpha: 0.08).cgColor]
        if let grad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: rimColors as CFArray, locations: [0, 0.48, 1]) {
            ctx.drawLinearGradient(grad, start: CGPoint(x: 0, y: 0), end: CGPoint(x: 0, y: b.height), options: [])
        }
        ctx.restoreGState()
    }

    /// 让系统窗口阴影界定卡片，收音和识别共用同一片光晕。
    private func drawAntigravityChrome(_ ctx: CGContext, _ b: NSRect) {
        ctx.saveGState()
        ctx.addPath(CGPath(roundedRect: b, cornerWidth: skin.radius, cornerHeight: skin.radius, transform: nil))
        ctx.clip()
        if mode == .listening || mode == .thinking {
            let highContrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
            halo.draw(ctx, in: b, dark: darkAppearance, expanded: expanded || highContrast, reduceMotion: reduceMotion)
        }
        // 顶部柔光向内消散，避免在文字下方或四周形成硬线。
        let light = NSColor(white: 1, alpha: darkAppearance ? 0.12 : 0.46)
        let colors = [light.cgColor, light.withAlphaComponent(0).cgColor] as CFArray
        if let sheen = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 1]) {
            ctx.drawLinearGradient(sheen, start: .zero, end: CGPoint(x: 0, y: 6), options: [])
        }
        ctx.restoreGState()
    }

    private func drawListeningBadge(_ ctx: CGContext, _ badge: NSRect) {
        if skin == .antigravity {
            drawSymbol("mic.fill", in: badge, tint: darkAppearance ? NSColor(hex: 0xB9DCFF) : NSColor(hex: 0x124EAB))
        } else if skin == .minimal {
            drawMinimalSignalDot(ctx, badge)
        } else {
            drawSymbol("mic.fill", in: badge, tint: darkAppearance ? NSColor(hex: 0xFF928C) : NSColor(hex: 0xC83232))
        }
    }

    /// 保持图标中心固定，仅在收音直接转入识别时交叠两帧内容。
    private func drawProcessingBadge(_ ctx: CGContext, _ badge: NSRect, _ now: Date) {
        if delivered {
            drawSymbol("checkmark", in: badge, tint: textInk)
            return
        }
        let elapsed = ProcessInfo.processInfo.systemUptime - modeChangedAt
        let t = fromListening && !reduceMotion ? CGFloat(min(1, max(0, elapsed / 0.15))) : 1
        let blend = t * t * (3 - 2 * t)
        func layer(_ opacity: CGFloat, _ draw: () -> Void) {
            guard opacity > 0 else { return }
            ctx.saveGState()
            ctx.setAlpha(opacity)
            ctx.translateBy(x: badge.midX, y: badge.midY)
            let scale = 0.72 + 0.28 * opacity
            ctx.scaleBy(x: scale, y: scale)
            ctx.translateBy(x: -badge.midX, y: -badge.midY)
            draw()
            ctx.restoreGState()
        }
        layer(1 - blend) { drawListeningBadge(ctx, badge) }
        layer(blend) {
            if skin == .antigravity { drawAntigravitySpinner(ctx, badge, now) }
            else { drawSpinner(ctx, badge, now) }
        }
    }

    /// Antigravity 识别中：四色轨道旋转弧。
    private func drawAntigravitySpinner(_ ctx: CGContext, _ r: NSRect, _ now: Date) {
        let c = CGPoint(x: r.midX, y: r.midY)
        let radius: CGFloat = 6.2
        let baseAngle = reduceMotion ? 0 : CGFloat(now.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1.1) / 1.1) * 2 * .pi
        ctx.saveGState()
        ctx.setLineWidth(1.65)
        ctx.setLineCap(.round)
        for (i, color) in google.spectrum.enumerated() {
            let start = baseAngle + CGFloat(i) * (.pi / 2) + 0.18
            let end = start + (.pi / 2) - 0.40
            // 四色弧直接叠在光晕上，向文字色偏移以保留明暗对比。
            let stroke = color.blended(withFraction: darkAppearance ? 0.24 : 0.34, of: google.ink) ?? color
            ctx.setStrokeColor(stroke.cgColor)
            ctx.addArc(center: c, radius: radius, startAngle: start, endAngle: end, clockwise: false)
            ctx.strokePath()
        }
        ctx.restoreGState()
    }

    private func drawSpinner(_ ctx: CGContext, _ r: NSRect, _ now: Date) {
        let c = CGPoint(x: r.midX, y: r.midY)
        let radius: CGFloat = skin == .minimal ? 5.2 : 6.8
        let lw: CGFloat = skin == .minimal ? 1.5 : 1.9
        ctx.saveGState()
        ctx.setLineWidth(lw)
        ctx.setStrokeColor(textInk.withAlphaComponent(darkAppearance ? 0.20 : 0.16).cgColor)
        ctx.strokeEllipse(in: CGRect(x: c.x - radius, y: c.y - radius, width: radius * 2, height: radius * 2))
        let a = reduceMotion ? 0 : CGFloat(now.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 0.85) / 0.85) * 2 * .pi
        ctx.setStrokeColor(textInk.cgColor)
        ctx.setLineCap(.round)
        ctx.addArc(center: c, radius: radius, startAngle: a, endAngle: a + .pi * 0.55, clockwise: false)
        ctx.strokePath()
        ctx.restoreGState()
    }

    /// AI 流光识别中：20° 倾角宽羽化柔光扫过曲面。
    private func drawShimmer(_ ctx: CGContext, _ b: NSRect, _ now: Date) {
        guard !reduceMotion else { return }
        let p = CGFloat(now.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1.45) / 1.45)
        let w = b.width
        let cx = w * 1.4 - p * w * 1.8
        let peakAlpha: CGFloat = darkAppearance ? 0.09 : 0.36
        let colors = [CGColor(gray: 1, alpha: 0), CGColor(gray: 1, alpha: peakAlpha), CGColor(gray: 1, alpha: 0)] as CFArray
        guard let g = CGGradient(colorsSpace: nil, colors: colors, locations: [0, 0.5, 1]) else { return }
        ctx.saveGState()
        ctx.addPath(CGPath(roundedRect: b, cornerWidth: skin.radius, cornerHeight: skin.radius, transform: nil))
        ctx.clip()
        ctx.drawLinearGradient(g,
                               start: CGPoint(x: cx - w * 0.24, y: 0),
                               end: CGPoint(x: cx + w * 0.24, y: b.height * 0.85),
                               options: [])
        ctx.restoreGState()
    }

    private func drawIntelligenceIdleRim(_ b: NSRect) {
        let rim = NSBezierPath(roundedRect: b.insetBy(dx: 0.5, dy: 0.5), xRadius: max(0, skin.radius - 0.5), yRadius: max(0, skin.radius - 0.5))
        (darkAppearance ? NSColor(white: 1, alpha: 0.09) : NSColor(hex: 0x0F172A, alpha: 0.05)).setStroke()
        rim.lineWidth = 1
        rim.stroke()
    }

    /// AI 流光：四颗顺时针连续公转的光学色散光斑沿边缘游走（永不折返），音量调制光晕呼吸亮度。
    private func drawListeningGlow(_ ctx: CGContext, _ b: NSRect) {
        let angle = reduceMotion ? 0.4 : CGFloat((Date().timeIntervalSinceReferenceDate * 1.35).truncatingRemainder(dividingBy: .pi * 2))
        let palette: [NSColor] = darkAppearance
            ? [NSColor(hex: 0x60A5FA), NSColor(hex: 0x67E8F9), NSColor(hex: 0xC084FC), NSColor(hex: 0xFB7185)]
            : [NSColor(hex: 0x3B82F6), NSColor(hex: 0x06B6D4), NSColor(hex: 0x9333EA), NSColor(hex: 0xEC4899)]
        let boost = CGFloat(0.76 + level * 0.24)
        let rx = b.width * 0.46
        let ry = b.height * 0.44
        let lobeRadius = max(b.width * 0.56, b.height * 1.15)
        let space = CGColorSpaceCreateDeviceRGB()

        for (width, alpha) in [(CGFloat(7.5), CGFloat(0.09)), (3.2, 0.16), (0.85, 0.55)] {
            ctx.saveGState()
            let rect = b.insetBy(dx: width / 2, dy: width / 2)
            let radius = max(0, skin.radius - width / 2)
            let path = CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
            ctx.addPath(path.copy(strokingWithWidth: width, lineCap: .round, lineJoin: .round, miterLimit: 1))
            ctx.clip()
            ctx.setAlpha(alpha * boost * (darkAppearance ? 1.0 : 0.88))

            // 柔和底光确保整圈连续不断层
            ctx.setFillColor(palette[0].withAlphaComponent(0.28).cgColor)
            ctx.fill(b)

            // 四颗公转光斑平滑混合
            for (i, color) in palette.enumerated() {
                let theta = angle + CGFloat(i) * (.pi / 2)
                let center = CGPoint(x: b.midX + cos(theta) * rx, y: b.midY + sin(theta) * ry)
                let colors = [color.withAlphaComponent(0.95).cgColor, color.withAlphaComponent(0).cgColor] as CFArray
                if let g = CGGradient(colorsSpace: space, colors: colors, locations: [0, 1]) {
                    ctx.drawRadialGradient(g, startCenter: center, startRadius: 0, endCenter: center, endRadius: lobeRadius, options: [])
                }
            }
            ctx.restoreGState()
        }
    }

    // MARK: - 实时预览排版

    private func attributed(_ text: String) -> NSAttributedString {
        let ps = NSMutableParagraphStyle()
        ps.minimumLineHeight = skin.lineHeight
        ps.maximumLineHeight = skin.lineHeight
        ps.lineBreakMode = .byWordWrapping
        let attributes: [NSAttributedString.Key: Any] = [.font: skin.textFont, .foregroundColor: textInk, .paragraphStyle: ps]
        let s = NSMutableAttributedString(string: text, attributes: attributes)
        // 完整文字始终参加排版，尚未显现的字透明，动画期间不会一字一字挤动前文。
        let time = ProcessInfo.processInfo.systemUptime
        if mode == .listening, !reduceMotion {
            for glyph in livePreview.glyphs {
                let opacity = livePreview.opacity(for: glyph, at: time)
                s.addAttribute(.foregroundColor, value: textInk.withAlphaComponent(opacity),
                               range: glyph.range)
            }
        }
        return s
    }

    /// 常驻小幽灵专属绘制：所有常规状态（待机/收音/思考/完成/没听清/离线）均用纯图形表达，零重型语音条；
    /// 仅在「实时文字预览展开」或「需要点击/阅读的系统提示」时才吐出一张轻盈极简气泡。
    private func drawGhostMode(_ ctx: CGContext, _ b: NSRect, reduceTransparency: Bool) {
        let gCenter = ghostCenter(in: b)
        let bubble = ghostBubbleRect(in: b)

        if ghostShowsBubble && bubble.width > 24 {
            GhostCompanion.drawBubble(ctx, rect: bubble, ghostOnRight: ghostOnRight,
                                      pointerY: gCenter.y, dark: darkAppearance,
                                      reduceTransparency: reduceTransparency)
            ctx.saveGState()
            ctx.setAlpha(stateFadeAlpha())
            if expanded {
                let area = NSRect(x: bubble.minX + skin.inset, y: bubble.minY + 11,
                                  width: max(0, bubble.width - skin.inset * 2),
                                  height: max(0, bubble.height - 22))
                if area.height > 2, area.width > 40 {
                    drawPreview(ctx, in: area, layoutWidth: previewLayoutWidth())
                }
            } else if isEditingSelection && (mode == .listening || mode == .thinking) {
                drawText(mode == .thinking ? thinkingLabel : listeningLabel, skin.messageFont, textInk,
                         x: bubble.minX + 14, cy: bubble.midY)
            } else if case .note(_, let t) = mode {
                drawText(t, skin.messageFont, textInk, x: bubble.minX + 14, cy: bubble.midY)
            }
            ctx.restoreGState()
        }

        GhostCompanion.draw(ctx, center: gCenter, mode: mode, quiet: quiet,
                            level: level, state: ghostState, dark: darkAppearance,
                            reduceMotion: reduceMotion)
    }

    /// 文字贴着底下那一行往上排，超过三行只露最后三行，上沿渐隐
    private func drawPreview(_ ctx: CGContext, _ b: NSRect) {
        let area = NSRect(x: skin.inset, y: skin.topInset,
                          width: b.width - skin.inset * 2,
                          height: b.height - skin.rowHeight - skin.topInset - skin.previewBottomGap)
        guard area.height > 2, area.width > 40 else { return }
        drawPreview(ctx, in: area, layoutWidth: skin.expandedWidth - skin.inset * 2)
    }

    private func drawPreview(_ ctx: CGContext, in area: NSRect, layoutWidth: CGFloat) {
        let str = attributed(preview)
        let full = str.boundingRect(with: NSSize(width: layoutWidth, height: 10_000), options: [.usesLineFragmentOrigin])
        let fullHeight = max(skin.lineHeight, (full.height / skin.lineHeight).rounded() * skin.lineHeight)
        let h = (reduceMotion || previewHeight == 0) ? fullHeight : max(skin.lineHeight, previewHeight)
        let overflow = h > area.height + 1
        ctx.saveGState()
        ctx.clip(to: area)
        if overflow { ctx.beginTransparencyLayer(auxiliaryInfo: nil) }
        let textRect = NSRect(x: area.minX, y: area.maxY - h, width: layoutWidth, height: max(h, fullHeight))
        str.draw(with: textRect, options: [.usesLineFragmentOrigin])
        if overflow {
            let colors = [CGColor(gray: 0, alpha: 0), CGColor(gray: 0, alpha: 1)] as CFArray
            if let g = CGGradient(colorsSpace: nil, colors: colors, locations: [0, 1]) {
                ctx.setBlendMode(.destinationIn)
                ctx.drawLinearGradient(g, start: CGPoint(x: 0, y: area.minY), end: CGPoint(x: 0, y: area.minY + skin.lineHeight),
                                       options: [.drawsAfterEndLocation])
            }
            ctx.endTransparencyLayer()
        }
        ctx.restoreGState()
    }
}

// MARK: - 光标位置（「跟着光标」与小幽灵追焦共用）

enum Caret {
    enum Precision {
        case exact     // 精确光标坐标（原生文本框 / Chromium & WebKit TextMarker）
        case element   // 聚焦输入框坐标兜底（精确光标不可读时停靠在输入框起始区）
    }

    struct Hit {
        let rect: NSRect         // 屏幕坐标，原点左下
        let precision: Precision
        let source: String
    }

    private static var exposedPIDs = Set<pid_t>()

    /// 远程桌面/虚拟机画布中 macOS 无法获知远端系统里的真实光标，直接跳过追焦、安静留在角落。
    private static let remoteCanvasBundleIDs: Set<String> = [
        "com.carriez.rustdesk",
        "com.microsoft.rdc.macos",
        "com.microsoft.rdc.osx",
        "com.teamviewer.TeamViewer",
        "tv.parsec.www",
        "com.realvnc.vncviewer",
        "com.apple.ScreenSharing",
        "com.philandro.anydesk",
        "com.todesk.mac",
        "com.oray.sunlogin.macclient",
        "com.moonlight-stream.Moonlight",
    ]

    /// 按下热键时提前唤醒 Electron / Chromium 应用的辅助功能树，避免首次查询读不到光标。
    static func warmUpFrontmostApp() {
        guard let app = NSWorkspace.shared.frontmostApplication,
              !(app.bundleIdentifier.map(remoteCanvasBundleIDs.contains) ?? false) else { return }
        exposeIfNeeded(app.processIdentifier)
    }

    private static func exposeIfNeeded(_ pid: pid_t) {
        guard exposedPIDs.insert(pid).inserted else { return }
        let appEl = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(appEl, 0.15)
        AXUIElementSetAttributeValue(appEl, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        AXUIElementSetAttributeValue(appEl, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
    }

    /// 兼容旧接口：返回最佳光标或输入焦点矩形（屏幕坐标，原点左下）。
    static func rect() -> NSRect? { locate()?.rect }

    /// 严格高置信度 3 层定位（宁缺毋滥，绝不瞎追鼠标）：
    /// 1) 原生 AXSelectedTextRange → AXBoundsForRange（含零长范围回退 + 控件/窗口边界交叉校验）；
    /// 2) Chromium / Electron / WebKit 的 AXSelectedTextMarkerRange → AXBoundsForTextMarkerRange（空段落折叠至精确左缘起点）；
    /// 3) 尺寸明确的紧凑型输入框控件（AXTextField / AXTextArea / AXComboBox / AXSearchField，排除整窗画布）。
    /// 拿不到可靠位置（如远程桌面或自绘大画布）时直接返回 nil，小幽灵安静留在角落不乱飞。
    static func locate() -> Hit? {
        if let app = NSWorkspace.shared.frontmostApplication {
            if let bid = app.bundleIdentifier, remoteCanvasBundleIDs.contains(bid) {
                return nil
            }
            exposeIfNeeded(app.processIdentifier)
        }
        guard let el = focusedElement() else { return nil }

        // 第 1 层：标准文本选区范围坐标（并与控件及窗口边界交叉校验，拦截 Flutter/空框返回窗口左缘的假坐标）
        let elFrame = elementFrame(el)
        let winFrame = focusedWindowFrame()
        let role = axRole(el)
        if let rawR = boundsFromSelectedRange(el) {
            let r = collapseToCaretStart(rawR)
            let insideElement: Bool = {
                guard let ef = elFrame, ef.width >= 30, ef.height >= 12, ef.height <= 320 else { return true }
                return ef.insetBy(dx: -24, dy: -24).contains(CGPoint(x: r.midX, y: r.midY))
            }()
            // Flutter 等自绘输入框在空框时常返回紧贴外层窗口最左缘（x ≈ winFrame.minX）的未偏移假坐标
            let gluedToWindowEdge: Bool = {
                guard let wf = winFrame, wf.width > 450, rawR.width <= 2 else { return false }
                return abs(r.minX - wf.minX) <= 2
            }()
            if insideElement && !gluedToWindowEdge {
                return Hit(rect: r, precision: .exact, source: "AXRange:\(role)")
            }
            Log.w("小幽灵忽略异常 AXRange(\(Int(r.minX)),\(Int(r.minY))) role=\(role) insideEl=\(insideElement) edgeGlued=\(gluedToWindowEdge)")
        }

        // 第 2 层：Chromium / Electron / WebKit 文本标记范围坐标（向上最多查 4 层祖先找 AXWebArea）
        // 空输入框会返回整行/整段宽矩形，取其 minX 折叠为精确的文字起点！
        if let rawR = boundsFromTextMarker(el) {
            let r = collapseToCaretStart(rawR)
            return Hit(rect: r, precision: .exact, source: "AXTextMarker:\(role)")
        }

        // 第 3 层：仅接受尺寸明确的紧凑型输入框控件（排除占满窗口的自绘画布，且绝不退化去追鼠标）
        if let frame = elFrame {
            let isCompactInput = ["AXTextField", "AXTextArea", "AXComboBox", "AXSearchField"].contains(role)
            let notWholeWindow = winFrame.map { frame.height < $0.height * 0.65 } ?? true
            if isCompactInput && notWholeWindow && frame.width >= 40 && frame.height >= 14 && frame.height <= 220 {
                let r = NSRect(x: frame.minX + min(24, frame.width * 0.15),
                               y: frame.maxY - min(24, frame.height * 0.45),
                               width: 1, height: 20)
                return Hit(rect: r, precision: .element, source: "AXElement:\(role)")
            }
        }

        return nil
    }

    /// Chromium / Electron / WebKit 在输入框为空或选中一段文字时，AXBounds 会返回整行宽矩形；
    /// 无论空框还是选区覆盖，文字真正落笔的起点都在左缘 minX（多行块则取顶行左缘）。
    private static func collapseToCaretStart(_ r: NSRect) -> NSRect {
        let lineH = min(r.height, 24)
        let y = r.height > 36 ? (r.maxY - lineH) : r.minY
        return NSRect(x: r.minX, y: y, width: 1, height: lineH)
    }

    private static func focusedWindowFrame() -> NSRect? {
        guard let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier else { return nil }
        let appEl = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(appEl, 0.12)
        var winRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(appEl, kAXFocusedWindowAttribute as CFString, &winRef) == .success,
              let winRef, CFGetTypeID(winRef) == AXUIElementGetTypeID() else { return nil }
        return elementFrame(winRef as! AXUIElement)
    }

    private static func focusedElement() -> AXUIElement? {
        let sys = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(sys, 0.15)
        var focused: CFTypeRef?
        if AXUIElementCopyAttributeValue(sys, kAXFocusedUIElementAttribute as CFString, &focused) == .success,
           let focused, CFGetTypeID(focused) == AXUIElementGetTypeID() {
            let el = focused as! AXUIElement
            AXUIElementSetMessagingTimeout(el, 0.15)
            return el
        }
        if let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier {
            let appEl = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(appEl, 0.15)
            var appFocused: CFTypeRef?
            if AXUIElementCopyAttributeValue(appEl, kAXFocusedUIElementAttribute as CFString, &appFocused) == .success,
               let appFocused, CFGetTypeID(appFocused) == AXUIElementGetTypeID() {
                let el = appFocused as! AXUIElement
                AXUIElementSetMessagingTimeout(el, 0.15)
                return el
            }
        }
        return nil
    }

    private static func boundsFromSelectedRange(_ el: AXUIElement) -> NSRect? {
        var rangeRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, kAXSelectedTextRangeAttribute as CFString, &rangeRef) == .success,
              let rangeRef else { return nil }
        if let r = queryRangeBounds(el, rangeValue: rangeRef) {
            return r
        }
        // 零长光标在部分控件里会返回 0×0，改查光标前 1 个字符（或首字符）的边界盒
        guard CFGetTypeID(rangeRef) == AXValueGetTypeID() else { return nil }
        var cfRange = CFRange(location: 0, length: 0)
        guard AXValueGetValue(rangeRef as! AXValue, .cfRange, &cfRange), cfRange.length == 0 else { return nil }
        if cfRange.location > 0 {
            var prev = CFRange(location: cfRange.location - 1, length: 1)
            if let prevVal = AXValueCreate(.cfRange, &prev),
               let prevRect = queryRangeBounds(el, rangeValue: prevVal) {
                return NSRect(x: prevRect.maxX, y: prevRect.minY, width: 1, height: prevRect.height)
            }
        } else {
            var first = CFRange(location: 0, length: 1)
            if let firstVal = AXValueCreate(.cfRange, &first),
               let firstRect = queryRangeBounds(el, rangeValue: firstVal) {
                return NSRect(x: firstRect.minX, y: firstRect.minY, width: 1, height: firstRect.height)
            }
        }
        return nil
    }

    private static func queryRangeBounds(_ el: AXUIElement, rangeValue: CFTypeRef) -> NSRect? {
        var bounds: CFTypeRef?
        guard AXUIElementCopyParameterizedAttributeValue(el, kAXBoundsForRangeParameterizedAttribute as CFString, rangeValue, &bounds) == .success,
              let bounds, CFGetTypeID(bounds) == AXValueGetTypeID() else { return nil }
        var r = CGRect.zero
        guard AXValueGetValue(bounds as! AXValue, .cgRect, &r) else { return nil }
        return convertAXRect(r)
    }

    private static func boundsFromTextMarker(_ start: AXUIElement) -> NSRect? {
        var current: AXUIElement? = start
        for _ in 0..<5 {
            guard let el = current else { break }
            var markerRange: CFTypeRef?
            if AXUIElementCopyAttributeValue(el, "AXSelectedTextMarkerRange" as CFString, &markerRange) == .success,
               let markerRange {
                var bounds: CFTypeRef?
                if AXUIElementCopyParameterizedAttributeValue(el, "AXBoundsForTextMarkerRange" as CFString, markerRange, &bounds) == .success,
                   let bounds, CFGetTypeID(bounds) == AXValueGetTypeID() {
                    var r = CGRect.zero
                    if AXValueGetValue(bounds as! AXValue, .cgRect, &r), let converted = convertAXRect(r) {
                        return converted
                    }
                }
            }
            var parent: CFTypeRef?
            if AXUIElementCopyAttributeValue(el, kAXParentAttribute as CFString, &parent) == .success,
               let parent, CFGetTypeID(parent) == AXUIElementGetTypeID() {
                let p = parent as! AXUIElement
                AXUIElementSetMessagingTimeout(p, 0.12)
                current = p
            } else {
                break
            }
        }
        return nil
    }

    private static func elementFrame(_ el: AXUIElement) -> NSRect? {
        guard let frame = axFrame(el) else { return nil }
        return convertAXRect(frame, maxHeight: 4000)
    }

    static func axFrame(_ el: AXUIElement) -> CGRect? {
        var posRef: CFTypeRef?
        var sizeRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, kAXPositionAttribute as CFString, &posRef) == .success,
              AXUIElementCopyAttributeValue(el, kAXSizeAttribute as CFString, &sizeRef) == .success,
              let posRef, let sizeRef,
              CFGetTypeID(posRef) == AXValueGetTypeID(),
              CFGetTypeID(sizeRef) == AXValueGetTypeID() else { return nil }
        var pt = CGPoint.zero
        var sz = CGSize.zero
        guard AXValueGetValue(posRef as! AXValue, .cgPoint, &pt),
              AXValueGetValue(sizeRef as! AXValue, .cgSize, &sz),
              sz.width > 1, sz.height > 1 else { return nil }
        return CGRect(origin: pt, size: sz)
    }

    private static func axRole(_ el: AXUIElement) -> String {
        var r: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, kAXRoleAttribute as CFString, &r) == .success,
              let s = r as? String else { return "" }
        return s
    }

    /// AX 坐标原点在主屏左上角 → 转为 AppKit 屏幕坐标（主屏左下原点），并过滤无意义的 0×0 假矩形。
    private static func convertAXRect(_ r: CGRect, maxHeight: CGFloat = 320) -> NSRect? {
        guard r.height > 0, r.height <= maxHeight else { return nil }
        if r.minX == 0 && r.minY == 0 && r.width <= 1 { return nil }
        let h = NSScreen.screens.first?.frame.height ?? 0
        guard h > 0 else { return nil }
        let converted = NSRect(x: r.minX, y: h - r.maxY, width: max(r.width, 1), height: r.height)
        let onAnyScreen = NSScreen.screens.contains { $0.frame.intersects(converted.insetBy(dx: -40, dy: -40)) }
        return onAnyScreen ? converted : nil
    }
}
