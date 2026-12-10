// 设置窗口：极简工具风格双栏布局（无边框透明标题栏 + 浅灰侧栏 + 1pt 细分割线 + 面包屑顶栏 + 纯白内容区）。
// 全程使用显式 Auto Layout 约束，彻底杜绝侧栏遮挡正文的问题。

import Cocoa
import ServiceManagement

extension Notification.Name {
    static let connectionChanged = Notification.Name("NBConnectionChanged")
}

/// 设置窗口要向主控要的东西
protocol SettingsHost: AnyObject {
    var isConnected: Bool { get }
    var needsLocalNetwork: Bool { get }
    var latency: Double? { get }
    func testConnection(_ done: @escaping (Double?) -> Void)
    /// 开始录新快捷键；没有辅助功能权限时返回 false
    func captureHotkey(_ done: @escaping (UInt16?) -> Void) -> Bool
    func cancelHotkeyCapture()
}

final class SettingsWindow: NSObject, NSWindowDelegate {
    static let sidebarWidth: CGFloat = 172
    static let headerHeight: CGFloat = 46
    static let width: CGFloat = 588
    static let height: CGFloat = 512
    static let inner: CGFloat = width - 56

    private var window: NSWindow?
    private var navItems: [SidebarNavItem] = []
    private var panes: [Pane] = []
    private var pageHost: NSView?
    private var activePane: Pane?
    private let breadcrumbTitle = UI.label("", size: 13, weight: .medium, color: UI.titleInk)
    private weak var host: SettingsHost?

    init(host: SettingsHost) { self.host = host }

    enum Tab: Int { case tuning, general, appearance, history, service }

    private static let tabTitles: [Tab: String] = [
        .tuning: "AI 调优",
        .general: "常用",
        .appearance: "外观",
        .history: "历史",
        .service: "服务",
    ]

    func show(_ tab: Tab? = nil) {
        if window == nil { build() }
        if let tab { select(tab.rawValue) }
        Settings.reloadHotwords()
        refreshTuningBadge(force: true)
        NotificationCenter.default.post(name: .hotwordsChanged, object: nil)
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    var nsWindow: NSWindow? { window }

    private func build() {
        guard let host else { return }
        let specs: [(Tab, String, String, Pane)] = [
            (.tuning, "AI 调优", "wand.and.stars", WordsPane()),
            (.general, "常用", "slider.horizontal.3", GeneralPane(host: host)),
            (.appearance, "外观", "paintpalette", AppearancePane()),
            (.history, "历史", "clock", HistoryPane()),
            (.service, "服务", "desktopcomputer", ServicePane(host: host)),
        ]
        panes = specs.map(\.3)

        let totalW = Self.sidebarWidth + 1 + Self.width
        let totalH = Self.headerHeight + Self.height

        let canvas = NSView(frame: NSRect(x: 0, y: 0, width: totalW, height: totalH))

        // 1. 左侧极简侧栏
        let sidebar = SolidView(color: UI.sidebarBG)
        sidebar.translatesAutoresizingMaskIntoConstraints = false
        canvas.addSubview(sidebar)

        let nav = UI.vstack([], spacing: 2)
        nav.translatesAutoresizingMaskIntoConstraints = false
        sidebar.addSubview(nav)

        navItems = specs.map { tab, title, symbol, _ in
            let item = SidebarNavItem(title: title, symbol: symbol)
            item.tagValue = tab.rawValue
            item.onClick = { [weak self] in self?.select(tab.rawValue) }
            nav.addArrangedSubview(item)
            item.widthAnchor.constraint(equalTo: nav.widthAnchor).isActive = true
            item.heightAnchor.constraint(equalToConstant: 32).isActive = true
            return item
        }

        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.2"
        let sidebarFoot = UI.label("NB 输入法 · v\(version)", size: 11, color: UI.subtleInk)
        sidebarFoot.translatesAutoresizingMaskIntoConstraints = false
        sidebar.addSubview(sidebarFoot)

        // 2. 1pt 竖向分割线
        let vDivider = SolidView(color: UI.hairline)
        vDivider.translatesAutoresizingMaskIntoConstraints = false
        canvas.addSubview(vDivider)

        // 3. 右侧主区域（顶栏面包屑 + 正文容器）
        let rightPane = BackgroundView()
        rightPane.translatesAutoresizingMaskIntoConstraints = false
        canvas.addSubview(rightPane)

        let topBar = NSView()
        topBar.translatesAutoresizingMaskIntoConstraints = false
        rightPane.addSubview(topBar)

        let rootCrumb = UI.label("设置", size: 13, weight: .regular, color: UI.mutedInk)
        let slash = UI.label("/", size: 12.5, weight: .regular, color: UI.subtleInk)
        let crumbs = UI.hstack([rootCrumb, slash, breadcrumbTitle], spacing: 7)
        crumbs.translatesAutoresizingMaskIntoConstraints = false
        topBar.addSubview(crumbs)

        let hDivider = SolidView(color: UI.hairline)
        hDivider.translatesAutoresizingMaskIntoConstraints = false
        topBar.addSubview(hDivider)

        let hostView = NSView()
        hostView.translatesAutoresizingMaskIntoConstraints = false
        rightPane.addSubview(hostView)
        pageHost = hostView

        NSLayoutConstraint.activate([
            sidebar.leadingAnchor.constraint(equalTo: canvas.leadingAnchor),
            sidebar.topAnchor.constraint(equalTo: canvas.topAnchor),
            sidebar.bottomAnchor.constraint(equalTo: canvas.bottomAnchor),
            sidebar.widthAnchor.constraint(equalToConstant: Self.sidebarWidth),

            nav.leadingAnchor.constraint(equalTo: sidebar.leadingAnchor, constant: 10),
            nav.trailingAnchor.constraint(equalTo: sidebar.trailingAnchor, constant: -10),
            nav.topAnchor.constraint(equalTo: sidebar.topAnchor, constant: 48),

            sidebarFoot.leadingAnchor.constraint(equalTo: sidebar.leadingAnchor, constant: 18),
            sidebarFoot.bottomAnchor.constraint(equalTo: sidebar.bottomAnchor, constant: -14),

            vDivider.leadingAnchor.constraint(equalTo: sidebar.trailingAnchor),
            vDivider.topAnchor.constraint(equalTo: canvas.topAnchor),
            vDivider.bottomAnchor.constraint(equalTo: canvas.bottomAnchor),
            vDivider.widthAnchor.constraint(equalToConstant: 1),

            rightPane.leadingAnchor.constraint(equalTo: vDivider.trailingAnchor),
            rightPane.trailingAnchor.constraint(equalTo: canvas.trailingAnchor),
            rightPane.topAnchor.constraint(equalTo: canvas.topAnchor),
            rightPane.bottomAnchor.constraint(equalTo: canvas.bottomAnchor),

            topBar.leadingAnchor.constraint(equalTo: rightPane.leadingAnchor),
            topBar.trailingAnchor.constraint(equalTo: rightPane.trailingAnchor),
            topBar.topAnchor.constraint(equalTo: rightPane.topAnchor),
            topBar.heightAnchor.constraint(equalToConstant: Self.headerHeight),

            crumbs.leadingAnchor.constraint(equalTo: topBar.leadingAnchor, constant: 28),
            crumbs.centerYAnchor.constraint(equalTo: topBar.centerYAnchor),

            hDivider.leadingAnchor.constraint(equalTo: topBar.leadingAnchor),
            hDivider.trailingAnchor.constraint(equalTo: topBar.trailingAnchor),
            hDivider.bottomAnchor.constraint(equalTo: topBar.bottomAnchor),
            hDivider.heightAnchor.constraint(equalToConstant: 1),

            hostView.leadingAnchor.constraint(equalTo: rightPane.leadingAnchor),
            hostView.trailingAnchor.constraint(equalTo: rightPane.trailingAnchor),
            hostView.topAnchor.constraint(equalTo: topBar.bottomAnchor),
            hostView.bottomAnchor.constraint(equalTo: rightPane.bottomAnchor),

            canvas.widthAnchor.constraint(equalToConstant: totalW),
            canvas.heightAnchor.constraint(equalToConstant: totalH),
        ])

        let root = NSViewController()
        root.view = canvas
        for p in panes { root.addChild(p) }

        let w = NSWindow(contentViewController: root)
        w.title = "NB 输入法"
        w.styleMask = [.titled, .closable, .fullSizeContentView]
        w.titlebarAppearsTransparent = true
        w.titleVisibility = .hidden
        w.isMovableByWindowBackground = true
        w.isReleasedWhenClosed = false
        w.delegate = self
        w.setContentSize(NSSize(width: totalW, height: totalH))
        w.center()
        window = w

        select(Tab.tuning.rawValue)
        refreshTuningBadge(force: true)
        NotificationCenter.default.addObserver(forName: .hotwordsChanged, object: nil, queue: .main) { [weak self] _ in
            self?.refreshTuningBadge()
        }
        NotificationCenter.default.addObserver(forName: .historyChanged, object: nil, queue: .main) { [weak self] _ in
            self?.refreshTuningBadge()
        }
    }

    private var badgeRefreshScheduled = false

    private func refreshTuningBadge(force: Bool = false) {
        guard force || window?.isVisible == true, !badgeRefreshScheduled else { return }
        badgeRefreshScheduled = true
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let due = Tuning.status().isDue
            DispatchQueue.main.async {
                guard let self else { return }
                self.badgeRefreshScheduled = false
                self.navItems.first?.showsBadge = due
            }
        }
    }

    private func select(_ index: Int) {
        guard panes.indices.contains(index), let hostView = pageHost else { return }
        let next = panes[index]
        if activePane !== next {
            activePane?.viewWillDisappear()
            activePane?.view.removeFromSuperview()
            let nextView = next.view
            nextView.translatesAutoresizingMaskIntoConstraints = false
            hostView.addSubview(nextView)
            NSLayoutConstraint.activate([
                nextView.leadingAnchor.constraint(equalTo: hostView.leadingAnchor),
                nextView.trailingAnchor.constraint(equalTo: hostView.trailingAnchor),
                nextView.topAnchor.constraint(equalTo: hostView.topAnchor),
                nextView.bottomAnchor.constraint(equalTo: hostView.bottomAnchor),
            ])
            next.viewWillAppear()
            next.viewDidAppear()
            activePane = next
        }
        if let tab = Tab(rawValue: index) {
            breadcrumbTitle.stringValue = Self.tabTitles[tab] ?? ""
        }
        for item in navItems { item.selected = (item.tagValue == index) }
    }

    func windowWillClose(_ n: Notification) { host?.cancelHotkeyCapture() }
}

// MARK: - 极简侧栏导航项（未选中透明，悬停微灰，选中纯白浮起白卡 + 细边框）

private final class SidebarNavItem: NSView {
    var tagValue = 0
    var onClick: (() -> Void)?
    var selected = false { didSet { needsDisplay = true } }
    var showsBadge = false { didSet { needsDisplay = true } }
    private var hover = false { didSet { needsDisplay = true } }
    private let title: String
    private let symbol: String

    private static let selectedBG = UI.dynamic(light: .white, dark: NSColor(hex: 0x262830))
    private static let selectedBorder = UI.dynamic(light: NSColor(hex: 0xE5E7EB), dark: NSColor(white: 1, alpha: 0.11))
    private static let hoverBG = UI.dynamic(light: NSColor(white: 0, alpha: 0.04), dark: NSColor(white: 1, alpha: 0.05))
    private static let idleText = UI.dynamic(light: NSColor(hex: 0x4B5563), dark: NSColor(hex: 0x9CA3AF))
    private static let idleIcon = UI.dynamic(light: NSColor(hex: 0x6B7280), dark: NSColor(hex: 0x8B92A0))
    private static let badgeBlue = UI.dynamic(light: NSColor(hex: 0x4285F4), dark: NSColor(hex: 0x669DF6))

    init(title: String, symbol: String) {
        self.title = title
        self.symbol = symbol
        super.init(frame: .zero)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
    }

    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func draw(_ dirty: NSRect) {
        let r = bounds.insetBy(dx: 0.5, dy: 0.5)
        let path = NSBezierPath(roundedRect: r, xRadius: 7, yRadius: 7)
        if selected {
            Self.selectedBG.setFill()
            path.fill()
            Self.selectedBorder.setStroke()
            path.lineWidth = 1
            path.stroke()
        } else if hover {
            Self.hoverBG.setFill()
            path.fill()
        }

        let iconColor = selected ? UI.titleInk : Self.idleIcon
        let cfg = NSImage.SymbolConfiguration(pointSize: 13, weight: selected ? .medium : .regular)
            .applying(.init(paletteColors: [iconColor]))
        if let img = NSImage(systemSymbolName: symbol, accessibilityDescription: title)?.withSymbolConfiguration(cfg) {
            let s = img.size
            let iconBoxCenterX: CGFloat = 20
            img.draw(in: NSRect(x: iconBoxCenterX - s.width / 2, y: (bounds.height - s.height) / 2, width: s.width, height: s.height),
                     from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }

        let attr: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 13, weight: selected ? .medium : .regular),
            .foregroundColor: selected ? UI.titleInk : Self.idleText,
        ]
        let sz = (title as NSString).size(withAttributes: attr)
        (title as NSString).draw(at: NSPoint(x: 36, y: (bounds.height - sz.height) / 2), withAttributes: attr)

        if showsBadge {
            Self.badgeBlue.setFill()
            NSBezierPath(ovalIn: NSRect(x: bounds.width - 16, y: (bounds.height - 6) / 2, width: 6, height: 6)).fill()
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }

    override func mouseEntered(with event: NSEvent) { hover = true }
    override func mouseExited(with event: NSEvent) { hover = false }
    override func mouseDown(with event: NSEvent) { onClick?() }
}

private final class SolidView: NSView {
    private let color: NSColor
    init(color: NSColor) {
        self.color = color
        super.init(frame: .zero)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func draw(_ dirty: NSRect) { color.setFill(); bounds.fill() }
}

// MARK: - 每个标签页的底子

class Pane: NSViewController {
    let stack = NSStackView()
    var scrollsContent: Bool { false }

    override func loadView() {
        let v = BackgroundView()
        v.frame = NSRect(x: 0, y: 0, width: SettingsWindow.width, height: SettingsWindow.height)
        let content = scrollsContent ? scrollContent(in: v) : v
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 0
        stack.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 28),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -28),
            stack.topAnchor.constraint(equalTo: content.topAnchor, constant: 20),
        ])
        if scrollsContent {
            stack.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -24).isActive = true
        }
        view = v
        build()
    }

    private func scrollContent(in view: NSView) -> NSView {
        let scroll = NSScrollView(frame: view.bounds)
        scroll.autoresizingMask = [.width, .height]
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        let content = PaneDocumentView()
        content.translatesAutoresizingMaskIntoConstraints = false
        scroll.documentView = content
        view.addSubview(scroll)
        content.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor).isActive = true
        return content
    }

    func build() {}

    override func viewDidAppear() {
        super.viewDidAppear()
        view.window?.makeFirstResponder(nil)
    }

    /// 加一块，after 是和下一块之间的距离
    func add(_ v: NSView, full: Bool = true, after: CGFloat = 16) {
        stack.addArrangedSubview(v)
        if full { v.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true }
        stack.setCustomSpacing(after, after: v)
    }
}

private final class PaneDocumentView: NSView {
    override var isFlipped: Bool { true }
}

final class BackgroundView: NSView {
    override func draw(_ dirty: NSRect) {
        UI.windowBG.setFill()
        bounds.fill()
    }
}

// MARK: - 常用

final class GeneralPane: Pane {
    override var scrollsContent: Bool { true }

    private weak var host: SettingsHost?
    private var loginSwitch: NSSwitch!
    private let mic = NSPopUpButton()
    private let caps = [KeyCap("", size: 12, pad: 9), KeyCap("", size: 12, pad: 9)]
    private var changeButtons: [NSButton] = []
    private var clearButton: NSButton!
    private var recordingSlot: Int?
    private let hotkeyHint = UI.label("", size: 11.5, color: UI.mutedInk)
    private var hotkeyHintBox: NSView!
    private let polishDot = NSView()
    private let polishStatus = UI.label("", size: 11.5, color: UI.mutedInk)

    init(host: SettingsHost) {
        self.host = host
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func build() {
        let s = Settings.current

        add(UI.sectionTitle("快捷键"), after: 8)
        changeButtons = (0..<2).map { i in
            let b = UI.button("更换") { [weak self] in self?.startCapture(i) }
            b.controlSize = .small
            return b
        }
        clearButton = UI.button("清除") { [weak self] in
            Settings.current.hotkeyCode2 = nil
            self?.hotkeyHint.stringValue = "已清除备用快捷键"
            self?.hotkeyHint.textColor = UI.mutedInk
            self?.hotkeyHintBox.isHidden = false
            self?.refreshHotkeys()
        }
        clearButton.controlSize = .small
        let hotkeyGroup = GroupView([
            UI.row("按住说话", "支持修饰键、F 键和鼠标侧键；三连短按重贴上一句",
                   UI.hstack([caps[0], changeButtons[0]], spacing: 8), detailWidth: 275),
            UI.row("备用快捷键", "可选，效果与主快捷键一致",
                   UI.hstack([caps[1], changeButtons[1], clearButton], spacing: 6), detailWidth: 245),
        ])
        hotkeyHintBox = UI.pad(hotkeyHint, NSEdgeInsets(top: 0, left: 4, bottom: 0, right: 4))
        hotkeyHintBox.isHidden = true
        let hotkeyBlock = UI.vstack([hotkeyGroup, hotkeyHintBox], spacing: 6)
        hotkeyGroup.widthAnchor.constraint(equalTo: hotkeyBlock.widthAnchor).isActive = true
        add(hotkeyBlock, after: 18)
        refreshHotkeys()

        add(UI.sectionTitle("声音"), after: 8)
        mic.controlSize = .regular
        mic.onAction { [weak self] _ in
            guard let self, let uid = self.mic.selectedItem?.representedObject as? String else { return }
            var cur = Settings.current
            cur.micUID = uid
            cur.micName = InputDevices.devices.first { $0.uid == uid }?.name ?? ""
            Settings.current = cur
        }
        reloadMics()
        NotificationCenter.default.addObserver(forName: InputDevices.catalogChanged, object: nil, queue: .main) { [weak self] _ in
            self?.reloadMics()
        }
        NotificationCenter.default.addObserver(forName: .settingsChanged, object: nil, queue: .main) { [weak self] _ in
            guard let self, self.mic.selectedItem?.representedObject as? String != Settings.current.micUID else { return }
            self.reloadMics()
        }
        add(GroupView([
            UI.row("麦克风", nil, mic),
            UI.row("说话时压低媒体声音", "平滑静音，松开后自动恢复",
                   UI.toggle(s.pauseMedia) { Settings.current.pauseMedia = $0 }),
            UI.row("开始和结束提示音", nil, UI.toggle(s.sounds) { Settings.current.sounds = $0 }),
        ]), after: 18)

        add(UI.sectionTitle("润色与系统"), after: 8)
        polishDot.wantsLayer = true
        polishDot.layer?.cornerRadius = 3.5
        polishDot.widthAnchor.constraint(equalToConstant: 7).isActive = true
        polishDot.heightAnchor.constraint(equalToConstant: 7).isActive = true
        let provider = UI.segmented(["本地 Q4", "Flash"], selected: s.polishProvider == .local ? 0 : 1) { [weak self] idx in
            Settings.current.polishProvider = idx == 0 ? .local : .flash
            self?.checkPolishProvider()
        }
        let levels = Polish.Level.allCases
        let clean = UI.segmented(levels.map(\.name), selected: levels.firstIndex(of: s.polishClean) ?? 1) { i in
            Settings.current.polishClean = levels[i]
        }
        loginSwitch = UI.toggle(SMAppService.mainApp.status == .enabled) { on in
            AppController.setLoginItem(on)
        }
        let providerAccessory = UI.hstack([polishDot, polishStatus, provider], spacing: 6)
        add(GroupView([
            UI.row("润色引擎", "本地 Q4 离线处理；Flash 经 ITX 调用 DeepSeek", providerAccessory, detailWidth: 265),
            UI.row("参考上一句", "仅本地 Q4，可核验的「文本编辑」已存文稿或 ChatGPT 网页会话。短句仍直出。",
                   UI.toggle(s.referencePreviousSentence) { Settings.current.referencePreviousSentence = $0 }, detailWidth: 280),
            UI.row("去口误力度", "清理重复、改口与语气词", clean, detailWidth: 280),
            UI.row("登录时自动启动", nil, loginSwitch),
        ]), after: 12)

        add(UI.footnote("其余细节参数（标点、语言、尾音时长、改字追踪等）默认启用并由 Agent 在迭代时统一调优，可在「服务 › 配置文件」查看。", width: SettingsWindow.inner - 4), after: 0)
    }

    override func viewWillAppear() {
        super.viewWillAppear()
        loginSwitch.state = SMAppService.mainApp.status == .enabled ? .on : .off
        reloadMics()
        refreshHotkeys()
        checkPolishProvider()
    }

    override func viewWillDisappear() {
        super.viewWillDisappear()
        if recordingSlot != nil {
            host?.cancelHotkeyCapture()
            captured(nil)
        }
    }

    private func checkPolishProvider() {
        let provider = Settings.current.polishProvider
        polishStatus.stringValue = ""
        polishDot.layer?.backgroundColor = NSColor.tertiaryLabelColor.cgColor
        Polish.ping { [weak self] ok in
            guard provider == Settings.current.polishProvider else { return }
            self?.polishStatus.stringValue = ok ? "就绪" : "未连接"
            self?.polishDot.layer?.backgroundColor = (ok ? UI.green : UI.orange).cgColor
        }
    }

    private func reloadMics() {
        let s = Settings.current
        let devices = InputDevices.devices
        mic.removeAllItems()
        func item(_ title: String, _ uid: String) {
            mic.addItem(withTitle: title)
            mic.lastItem?.representedObject = uid
        }
        item("跟随系统（\(InputDevices.defaultName ?? "无")）", "")
        mic.menu?.addItem(.separator())
        for d in devices { item(d.name, d.uid) }
        if !s.micUID.isEmpty, !devices.contains(where: { $0.uid == s.micUID }) {
            item("\(s.micName.isEmpty ? "选过的麦克风" : s.micName)（未连接）", s.micUID)
        }
        mic.selectItem(at: mic.indexOfItem(withRepresentedObject: s.micUID))
    }

    private func refreshHotkeys() {
        let second = Settings.current.hotkeyCode2
        for i in 0..<2 where recordingSlot != i {
            caps[i].recording = false
            caps[i].text = i == 0 ? Hotkey.keyLabel(Settings.current.hotkeyCode) : second.map(Hotkey.keyLabel) ?? "未设"
        }
        caps[1].alphaValue = second == nil && recordingSlot != 1 ? 0.5 : 1
        changeButtons[1].title = second == nil ? "设置" : "更换"
        changeButtons.forEach { $0.isEnabled = recordingSlot == nil }
        clearButton.isHidden = second == nil
        clearButton.isEnabled = recordingSlot == nil
    }

    private func startCapture(_ slot: Int) {
        guard let host else { return }
        guard host.captureHotkey({ [weak self] code in self?.captured(code) }) else {
            hotkeyHint.stringValue = "请先在「系统设置 › 隐私与安全性 › 辅助功能」打开 NB 输入法"
            hotkeyHint.textColor = .systemOrange
            hotkeyHintBox.isHidden = false
            return
        }
        recordingSlot = slot
        caps[slot].recording = true
        caps[slot].text = "按下新键…"
        caps[slot].alphaValue = 1
        hotkeyHint.stringValue = "按下键盘按键或鼠标侧键；按 Esc 取消"
        hotkeyHint.textColor = UI.mutedInk
        hotkeyHintBox.isHidden = false
        refreshHotkeys()
    }

    private func captured(_ code: UInt16?) {
        guard let slot = recordingSlot else { return }
        recordingSlot = nil
        if let code {
            let other = slot == 0 ? Settings.current.hotkeyCode2 : Settings.current.hotkeyCode
            if code == other {
                hotkeyHint.stringValue = "\(Hotkey.keyName(code)) 已经是另一个快捷键了，请换一个"
                hotkeyHint.textColor = .systemRed
                hotkeyHintBox.isHidden = false
                NSSound.beep()
                refreshHotkeys()
                return
            }
            if slot == 0 { Settings.current.hotkeyCode = code } else { Settings.current.hotkeyCode2 = code }
            hotkeyHint.stringValue = "已设为 \(Hotkey.keyName(code))"
            hotkeyHint.textColor = UI.mutedInk
            hotkeyHintBox.isHidden = false
        } else {
            hotkeyHintBox.isHidden = true
        }
        refreshHotkeys()
    }
}

// MARK: - 历史

final class HistoryPane: Pane, NSTableViewDataSource, NSTableViewDelegate {
    private let table = NSTableView()
    private let search = NSSearchField()
    private let empty = UI.label("还没有记录", color: UI.subtleInk)
    private var rows: [HistoryEntry] = []

    override func build() {
        search.placeholderString = "搜索历史记录"
        search.widthAnchor.constraint(equalToConstant: 240).isActive = true
        search.onAction { [weak self] _ in self?.reload() }
        let clear = UI.button("清空历史") { [weak self] in self?.confirmClear() }
        clear.controlSize = .small
        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        add(UI.hstack([search, spacer, clear], spacing: 8), after: 12)

        let col = NSTableColumn(identifier: .init("c"))
        table.addTableColumn(col)
        table.headerView = nil
        table.style = .plain
        table.backgroundColor = .clear
        table.usesAutomaticRowHeights = true
        table.intercellSpacing = .zero
        table.selectionHighlightStyle = .none
        table.dataSource = self
        table.delegate = self
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.heightAnchor.constraint(equalToConstant: 382).isActive = true
        let group = GroupView([scroll])
        empty.translatesAutoresizingMaskIntoConstraints = false
        group.addSubview(empty)
        empty.centerXAnchor.constraint(equalTo: group.centerXAnchor).isActive = true
        empty.centerYAnchor.constraint(equalTo: group.centerYAnchor).isActive = true
        add(group, after: 10)
        add(UI.footnote("保留最近 \(History.limit) 条记录与 \(Recordings.limit) 段录音，仅存本机。手动改过的句子会自动供 Agent 调优分析。", width: SettingsWindow.inner - 4), after: 0)
        reload()
        NotificationCenter.default.addObserver(forName: .historyChanged, object: nil, queue: .main) { [weak self] _ in
            guard let self, self.view.window?.isVisible == true else { return }
            self.reload()
        }
    }

    override func viewWillAppear() {
        super.viewWillAppear()
        reload()
    }

    private func reload() {
        let q = search.stringValue.trimmingCharacters(in: .whitespaces)
        rows = q.isEmpty ? History.items : History.items.filter { $0.text.localizedCaseInsensitiveContains(q) || $0.app.localizedCaseInsensitiveContains(q) }
        empty.stringValue = q.isEmpty ? "还没有记录" : "没找到匹配记录"
        empty.isHidden = !rows.isEmpty
        table.reloadData()
    }

    private func confirmClear() {
        guard !History.items.isEmpty, let w = view.window else { return }
        let a = NSAlert()
        a.messageText = "清空全部 \(History.items.count) 条识别历史？"
        a.informativeText = "清空后无法恢复。"
        a.addButton(withTitle: "清空")
        a.addButton(withTitle: "取消")
        a.buttons[0].hasDestructiveAction = true
        a.beginSheetModal(for: w) { r in if r == .alertFirstButtonReturn { History.clear() } }
    }

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        HistoryCell(rows[row], width: SettingsWindow.inner)
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        let r = HistoryRowView()
        r.last = row == rows.count - 1
        return r
    }
}

private final class HistoryCell: NSTableCellView {
    let buttons: [NSButton]
    private static var player: (name: String, sound: NSSound)?

    init(_ e: HistoryEntry, width: CGFloat) {
        var bs = [UI.button(e.needsPasteRecovery ? "复制未发送结果" : "复制") { Paster.copy(e.text) }]
        bs[0].isEnabled = e.delivery != .waiting
        if let name = e.audio, FileManager.default.fileExists(atPath: Recordings.url(name).path) {
            bs.insert(UI.button("回听") {
                let stopOnly = Self.player?.name == name && Self.player?.sound.isPlaying == true
                Self.player?.sound.stop()
                Self.player = nil
                guard !stopOnly, let s = NSSound(contentsOf: Recordings.url(name), byReference: true) else { return }
                Self.player = (name, s)
                s.play()
            }, at: 0)
        }
        buttons = bs
        super.init(frame: .zero)
        let text = UI.wrapping(e.text, size: 13, color: UI.titleInk, width: width - 160)
        text.isSelectable = true
        var meta = History.when(e.date) + " · " + String(format: "%.1f 秒", e.seconds)
        if let status = e.delivery.description { meta += " · " + status }
        if !e.app.isEmpty { meta += " · " + e.app }
        var lines: [NSView] = [text]
        if let edited = e.edited {
            let after = UI.wrapping("改成了：" + (edited.isEmpty ? "（已删除）" : edited), size: 12, color: UI.mutedInk, width: width - 160)
            after.isSelectable = true
            lines.append(after)
            meta += " · 已改字"
        }
        lines.append(UI.label(meta, size: 11, color: UI.subtleInk))
        let left = UI.vstack(lines, spacing: 2.5)
        for b in buttons {
            b.controlSize = .small
            b.alphaValue = 0
        }
        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        let h = NSStackView(views: [left, spacer] + buttons)
        h.alignment = .top
        h.edgeInsets = NSEdgeInsets(top: 10, left: 16, bottom: 10, right: 16)
        h.translatesAutoresizingMaskIntoConstraints = false
        addSubview(h)
        NSLayoutConstraint.activate([
            h.leadingAnchor.constraint(equalTo: leadingAnchor), h.trailingAnchor.constraint(equalTo: trailingAnchor),
            h.topAnchor.constraint(equalTo: topAnchor), h.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }
}

private final class HistoryRowView: NSTableRowView {
    var last = false

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    private var cell: HistoryCell? { subviews.compactMap { $0 as? HistoryCell }.first }
    override func mouseEntered(with event: NSEvent) { cell?.buttons.forEach { $0.animator().alphaValue = 1 } }
    override func mouseExited(with event: NSEvent) { cell?.buttons.forEach { $0.animator().alphaValue = 0 } }

    override func drawBackground(in dirtyRect: NSRect) {
        guard !last else { return }
        UI.rowDivider.setFill()
        NSRect(x: 16, y: bounds.maxY - 1, width: bounds.width - 32, height: 1 / (window?.backingScaleFactor ?? 2)).fill()
    }
}

// MARK: - 服务

final class ServicePane: Pane {
    override var scrollsContent: Bool { true }

    private weak var host: SettingsHost?
    private let badge = NSImageView()
    private let badgeBG = NSView()
    private let titleLabel = UI.label("", size: 13.5, weight: .semibold, color: UI.titleInk)
    private let sub = UI.label("", size: 12, color: UI.mutedInk)
    private var sshRows: [NSView] = []

    init(host: SettingsHost) {
        self.host = host
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func build() {
        badgeBG.wantsLayer = true
        badgeBG.layer?.cornerRadius = 9
        badgeBG.translatesAutoresizingMaskIntoConstraints = false
        badge.translatesAutoresizingMaskIntoConstraints = false
        badgeBG.addSubview(badge)
        NSLayoutConstraint.activate([
            badgeBG.widthAnchor.constraint(equalToConstant: 36), badgeBG.heightAnchor.constraint(equalToConstant: 36),
            badge.centerXAnchor.constraint(equalTo: badgeBG.centerXAnchor), badge.centerYAnchor.constraint(equalTo: badgeBG.centerYAnchor),
        ])
        let test = UI.button("测试连接") { [weak self] in
            self?.sub.stringValue = "正在检测…"
            self?.host?.testConnection { _ in self?.refresh() }
        }
        test.controlSize = .small
        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        let card = UI.hstack([badgeBG, UI.vstack([titleLabel, sub], spacing: 2), spacer, test], spacing: 12)
        card.edgeInsets = NSEdgeInsets(top: 12, left: 16, bottom: 12, right: 16)
        add(GroupView([card]), after: 18)

        let s = Settings.current
        add(UI.sectionTitle("识别服务"), after: 8)
        let viaSSH = !s.tunnelHost.isEmpty
        let sshHost = field(viaSSH ? s.tunnelHost : "winrig") { Settings.current.tunnelHost = $0 }
        let hostField = field(s.serverHost) { Settings.current.serverHost = $0 }
        let port = field(String(s.serverPort)) { if let p = Int($0) { Settings.current.serverPort = p } }
        let sshRow = UI.row("SSH 主机", "~/.ssh/config 中的主机名（需免密登录）", sshHost, detailWidth: 270)
        let hostRow = UI.row("服务器", nil, hostField)
        sshRows = [sshRow]
        let mode = UI.segmented(["SSH 隧道", "局域网直连"], selected: viaSSH ? 0 : 1) { [weak self] i in
            Settings.current.tunnelHost = i == 0 ? (sshHost.stringValue.isEmpty ? "winrig" : sshHost.stringValue) : ""
            self?.sshRows.forEach { $0.isHidden = i != 0 }
        }
        sshRow.isHidden = !viaSSH
        add(GroupView([
            UI.row("连接方式", "SSH 隧道无需开放防火墙，切换网络自动重连", mode, detailWidth: 265),
            sshRow, hostRow, UI.row("端口", nil, port),
        ]), after: 18)

        add(UI.sectionTitle("关于与数据"), after: 8)
        let icon = NSImageView(image: NSApp.applicationIconImage)
        icon.widthAnchor.constraint(equalToConstant: 34).isActive = true
        icon.heightAnchor.constraint(equalToConstant: 34).isActive = true
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "0.2"
        let build = (info?["CFBundleVersion"] as? String).map { "（build " + $0 + "）" } ?? ""
        let meta = UI.vstack([
            UI.label("NB 输入法 \(version)\(build)", size: 13, weight: .semibold, color: UI.titleInk),
            UI.label("Newbase Lab · CapsWriter 2.6 · 隐私本地流转", size: 11.5, color: UI.mutedInk),
        ], spacing: 2)
        let aboutGap = NSView()
        aboutGap.setContentHuggingPriority(.init(1), for: .horizontal)
        let actions = UI.hstack([
            UI.button("日志") { NSWorkspace.shared.open(Log.url) },
            UI.button("配置") { NSWorkspace.shared.open(Settings.configURL) },
            UI.button("目录") { NSWorkspace.shared.open(Settings.dir) },
        ], spacing: 6)
        actions.arrangedSubviews.compactMap { $0 as? NSButton }.forEach { $0.controlSize = .small }
        let aboutRow = UI.hstack([icon, meta, aboutGap, actions], spacing: 12)
        aboutRow.edgeInsets = NSEdgeInsets(top: 12, left: 16, bottom: 12, right: 16)
        add(GroupView([aboutRow]), after: 0)

        refresh()
        NotificationCenter.default.addObserver(forName: .connectionChanged, object: nil, queue: .main) { [weak self] _ in self?.refresh() }
    }

    override func viewWillAppear() {
        super.viewWillAppear()
        host?.testConnection { [weak self] _ in self?.refresh() }
    }

    private func field(_ v: String, _ f: @escaping (String) -> Void) -> NSTextField {
        let t = NSTextField(string: v)
        t.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        t.alignment = .right
        t.bezelStyle = .roundedBezel
        t.controlSize = .regular
        t.widthAnchor.constraint(equalToConstant: 162).isActive = true
        t.cell?.sendsActionOnEndEditing = true
        t.onAction { c in
            let v = (c as! NSTextField).stringValue.trimmingCharacters(in: .whitespaces)
            if !v.isEmpty { f(v) }
        }
        return t
    }

    private func refresh() {
        guard let host else { return }
        let ok = host.isConnected
        let sym = ok ? "checkmark" : "exclamationmark"
        badge.image = NSImage(systemSymbolName: sym, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 15, weight: .bold))
        badge.contentTintColor = ok ? NSColor(hex: 0x16a34a) : UI.orange
        badgeBG.layer?.backgroundColor = (ok ? UI.green : UI.orange).withAlphaComponent(0.14).cgColor
        titleLabel.stringValue = ok ? "已连接 ITX" : "连不上 ITX"
        if ok {
            let ms = host.latency.map { "延迟 \(Int($0.rounded())) 毫秒 · " } ?? ""
            sub.stringValue = ms + "Qwen3-ASR-1.7B · 显卡加速"
        } else {
            sub.stringValue = host.needsLocalNetwork
                ? "请在「系统设置 › 隐私与安全性 › 本地网络」打开 NB 输入法"
                : "正在重试；请检查 ITX 电源与网络"
        }
    }
}
