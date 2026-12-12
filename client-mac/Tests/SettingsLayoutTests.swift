import Cocoa
private class Host: SettingsHost {
    var isConnected = true
    var needsLocalNetwork = false
    var latency: Double? = 23
    func testConnection(_ done: @escaping (Double?) -> Void) { done(latency) }
    func captureHotkey(_ done: @escaping (UInt16?) -> Void) -> Bool { false }
    func cancelHotkeyCapture() {}
}

@main enum SettingsLayoutTests {
    static func buttons(_ view: NSView) -> [NSButton] {
        view.subviews.flatMap { child in
            (child as? NSButton).map { [$0] } ?? buttons(child)
        }
    }

    static func main() {
        _ = NSApplication.shared
        let host = Host()
        let suite = "NBSettingsTests." + UUID().uuidString
        let preferences = UserDefaults(suiteName: suite)!
        defer { preferences.removePersistentDomain(forName: suite) }
        if CommandLine.arguments.contains("--preview") {
            let bar = MenuBar(recentEntries: { [] }, hotkeys: { [61, 62] },
                              editedCount: { 0 }, captureDestination: { nil })
            bar.update(.init(status: .ready))
            let menu = bar.contextMenu()
            let header = menu.items.first!.view!
            let surface = CapsuleSurface()
            for name in [NSAppearance.Name.aqua, .darkAqua] {
                func capture(_ view: NSView, _ id: String) {
                    view.appearance = NSAppearance(named: name)
                    view.layoutSubtreeIfNeeded()
                    let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
                    view.cacheDisplay(in: view.bounds, to: rep)
                    let file = "build/\(id)-\(name.rawValue).png"
                    try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: file))
                }
                capture(header, "menu")
                for skin in CapsuleSkin.allCases {
                    surface.skin = skin
                    let view = surface.content
                    view.reset(to: .listening)
                    for i in 0..<48 {
                        view.target = Float(0.5 + 0.4 * sin(Double(i) * 0.3))
                        view.tick()
                    }
                    if skin == .ghost { view.setPreview("今天的天气真不错。") }
                    view.freeze()
                    surface.setFrameSize(view.desiredSize())
                    capture(surface, skin.rawValue)
                }
            }
        }
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            let controller = SettingsWindow(host: host)
            let root = controller.makeContent(host: host)
            let canvas = root.view
            canvas.appearance = NSAppearance(named: appearance)
            for tab in [SettingsWindow.Tab.general, .appearance, .service, .tuning, .history] {
                controller.select(tab.rawValue)
                canvas.layoutSubtreeIfNeeded()
                let pane = root.children[tab.rawValue] as! Pane
                let stack = pane.stack
                precondition(stack.frame.width == SettingsWindow.inner)
                precondition(stack.frame.height > 0)
                if tab != .general { precondition(stack.frame.height <= SettingsWindow.height - 20) }
                if tab == .appearance {
                    let rows = (stack.arrangedSubviews.last as! GroupView).stack.arrangedSubviews
                    precondition(rows.count == 3 && rows.allSatisfy { $0.frame.height >= 54 })
                }
                if tab == .tuning, let card = stack.arrangedSubviews.first {
                    let image = card.bitmapImageRepForCachingDisplay(in: card.bounds)!
                    card.cacheDisplay(in: card.bounds, to: image)
                    let fill = image.colorAt(x: image.pixelsWide / 2, y: 6)!.usingColorSpace(.sRGB)!
                    precondition((fill.brightnessComponent < 0.5) == (appearance == .darkAqua),
                                 "调优卡片底色须跟随窗口外观")
                }
                if CommandLine.arguments.contains("--preview"), tab != .history,
                   let rep = canvas.bitmapImageRepForCachingDisplay(in: canvas.bounds) {
                    canvas.cacheDisplay(in: canvas.bounds, to: rep)
                    let file = "build/preview-\(tab)-\(appearance.rawValue).png"
                    try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: file))
                }
                for button in buttons(stack) where ["管理词库", "调优详情", "连接设置"].contains(button.title) {
                    let before = stack.frame.height
                    _ = button.sendAction(button.action, to: button.target)
                    canvas.layoutSubtreeIfNeeded()
                    precondition(stack.frame.height > before)
                    _ = button.sendAction(button.action, to: button.target)
                    canvas.layoutSubtreeIfNeeded()
                    precondition(stack.frame.height == before)
                }
                print("PASS", appearance.rawValue, tab, stack.frame.size)
            }
        }
        let pane = GeneralPane(host: host, preferences: preferences)
        pane.view.layoutSubtreeIfNeeded()
        let initial = pane.stack.frame.height
        func toggle(_ key: String) {
            let item = NSMenuItem()
            item.representedObject = key
            pane.changeVisibility(item)
            pane.view.layoutSubtreeIfNeeded()
        }
        toggle("all")
        precondition(pane.stack.frame.height > SettingsWindow.height)
        for key in ["second","microphone","duck","sound","engine","context","cleanup","editing","login"] { toggle(key) }
        precondition(pane.stack.frame.height == 54)
        let reopened = GeneralPane(host: host, preferences: preferences)
        reopened.view.layoutSubtreeIfNeeded()
        precondition(reopened.stack.frame.height == 54)
        toggle("default")
        precondition(pane.stack.frame.height == initial)
        print("PASS general customization")
    }
}
