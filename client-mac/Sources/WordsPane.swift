// AI 调优与词库页：围绕「和 Agent 持续迭代」设计。
// 上半部分展示迭代周期状态、自上次迭代以来的改字统计与高频线索，一键复制提示词给 Agent；
// 下半部分以「标准词」归并展示当前词库（合并重复项、区分固定替换与读音别名），仅保留极轻的手动加词与打开原文件入口。

import Cocoa

final class WordsPane: Pane, NSTextFieldDelegate {
    override var scrollsContent: Bool { true }
    private let heroCard = GroupView([])
    private let heroDot = NSView()
    private let heroTitle = UI.label("与 Agent 调优", size: 13.5, weight: .semibold, color: UI.titleInk)
    private let heroDetail = UI.wrapping("根据近期改字记录整理词库", size: 12, color: UI.mutedInk, width: 340)
    private let suggestions = UI.vstack([], spacing: 8)
    private var undoLearning: EditLearner.Learning?
    private var copyButton: NSButton!
    private var recordButton: NSButton!
    private var copyResetWork: DispatchWorkItem?

    private let lexiconMeta = UI.label("", size: 12, color: UI.mutedInk)
    private var cleanupButton: NSButton!
    private let listScroll = NSScrollView()
    private let listDoc = LexiconCanvas()
    private let quickInput = NSTextField()

    private let toast = NSView()
    private let toastText = UI.label("", size: 12, color: .white)
    private var toastWork: DispatchWorkItem?
    private var undoLines: [String]?

    private static let accentBlue = UI.dynamic(light: NSColor(hex: 0x1A73E8), dark: NSColor(hex: 0x669DF6))
    private static let dueBG = UI.dynamic(light: NSColor(hex: 0xF7FAFF), dark: NSColor(hex: 0x1E2534))

    override func build() {
        buildHero()
        add(heroCard, after: 18)

        cleanupButton = UI.button("整理去重") { [weak self] in self?.normalizeLexicon() }
        cleanupButton.controlSize = .small
        cleanupButton.isHidden = true
        let openFile = UI.button("打开原文件") { NSWorkspace.shared.open(Settings.hotwordsURL) }
        openFile.controlSize = .small
        let headerGap = NSView()
        headerGap.setContentHuggingPriority(.init(1), for: .horizontal)
        let header = UI.hstack([
            UI.label("词库与纠错", size: 13.5, weight: .semibold, color: UI.titleInk),
            lexiconMeta,
            headerGap,
            cleanupButton,
            openFile,
        ], spacing: 8)
        header.edgeInsets = NSEdgeInsets(top: 0, left: 2, bottom: 0, right: 0)


        listScroll.drawsBackground = false
        listScroll.hasVerticalScroller = true
        listScroll.autohidesScrollers = true
        listScroll.scrollerStyle = .overlay
        listScroll.heightAnchor.constraint(equalToConstant: 254).isActive = true
        listDoc.frame = NSRect(x: 0, y: 0, width: SettingsWindow.inner - 2, height: 254)
        listDoc.onDeleteTerm = { [weak self] term in self?.deleteTerm(term) }
        listScroll.documentView = listDoc


        quickInput.placeholderString = "输入新词，按回车添加"
        quickInput.font = .systemFont(ofSize: 12.5)
        quickInput.bezelStyle = .roundedBezel
        quickInput.controlSize = .regular
        quickInput.delegate = self
        let addBtn = UI.button("添加") { [weak self] in self?.commitQuickAdd() }
        addBtn.controlSize = .regular
        let input = UI.hstack([quickInput, addBtn], spacing: 8)
        add(input, after: 22)
        let list = GroupView([listScroll])
        let library = UI.vstack([header, list], spacing: 12)
        header.widthAnchor.constraint(equalTo: library.widthAnchor).isActive = true
        list.widthAnchor.constraint(equalTo: library.widthAnchor).isActive = true
        add(UI.disclosure("管理词库", content: library), full: false, after: 14)
        add(library, after: 0)

        buildToast()
        reloadAll()
        NotificationCenter.default.addObserver(forName: .hotwordsChanged, object: nil, queue: .main) { [weak self] _ in
            self?.reloadAll()
        }
        NotificationCenter.default.addObserver(forName: .historyChanged, object: nil, queue: .main) { [weak self] _ in
            self?.refreshHero()
        }
    }

    override func viewWillAppear() {
        super.viewWillAppear()
        Settings.reloadHotwords()
        reloadAll()
    }

    // MARK: - Agent 迭代卡

    private func buildHero() {
        heroDot.wantsLayer = true
        heroDot.layer?.cornerRadius = 4
        heroDot.layer?.backgroundColor = UI.mutedInk.cgColor
        heroDot.widthAnchor.constraint(equalToConstant: 8).isActive = true
        heroDot.heightAnchor.constraint(equalToConstant: 8).isActive = true

        copyButton = UI.button("复制调优提示词", primary: true) { [weak self] in self?.copyTuningPrompt() }
        recordButton = UI.button("调优记录") {
            let url = FileManager.default.fileExists(atPath: Tuning.recordURL.path)
                ? Tuning.recordURL
                : Tuning.sourceDir.map { URL(fileURLWithPath: $0 + "/docs/tune-with-agent.md") } ?? Settings.dir
            NSWorkspace.shared.open(url)
        }
        recordButton.controlSize = .small

        let titleRow = UI.hstack([heroDot, heroTitle], spacing: 8)
        let left = UI.vstack([titleRow, heroDetail], spacing: 4)
        let gap = NSView()
        gap.setContentHuggingPriority(.init(1), for: .horizontal)
        let top = UI.hstack([left, gap, copyButton], spacing: 12)
        top.alignment = .centerY

        suggestions.isHidden = true
        let details = UI.vstack([suggestions, recordButton], spacing: 10)
        let content = UI.vstack([top, UI.disclosure("调优详情", content: details), details], spacing: 14)
        content.edgeInsets = NSEdgeInsets(top: 20, left: 16, bottom: 20, right: 16)
        heroCard.add(content)
        top.widthAnchor.constraint(equalTo: content.widthAnchor, constant: -32).isActive = true
    }

    private var heroRefreshScheduled = false
    private var heroLoaded = false
    private var refreshAgain = false

    private func refreshHero() {
        guard view.window?.isVisible == true || !heroLoaded else { return }
        guard !heroRefreshScheduled else { refreshAgain = true; return }
        heroRefreshScheduled = true
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let st = Tuning.status()
            DispatchQueue.main.async {
                guard let self else { return }
                self.heroRefreshScheduled = false
                self.applyHero(st)
                if self.refreshAgain {
                    self.refreshAgain = false
                    self.refreshHero()
                }
            }
        }
    }

    private func applyHero(_ st: Tuning.Status) {
        heroLoaded = true
        heroTitle.stringValue = st.isDue ? "建议与 Agent 调优" : "与 Agent 调优"
        heroTitle.toolTip = st.headline
        heroDetail.stringValue = "听写 \(st.inputs) 句 · 手动修改 \(st.edited) 句"
        heroDetail.toolTip = st.detail
        heroCard.fillColor = st.isDue ? Self.dueBG : UI.cardBG
        heroDot.layer?.backgroundColor = (st.isDue ? Self.accentBlue : UI.green).cgColor

        for row in suggestions.arrangedSubviews {
            suggestions.removeArrangedSubview(row)
            row.removeFromSuperview()
        }
        suggestions.isHidden = st.topSignals.isEmpty
        if !st.topSignals.isEmpty {
            heroDetail.stringValue += " · \(st.topSignals.count) 条纠错建议"
        }
        for item in st.topSignals {
            let text = "\(item.wrong) → \(item.right)　\(item.count) 次"
            let summary = UI.wrapping(text, size: 12, color: UI.titleInk, width: 310)
            summary.widthAnchor.constraint(equalToConstant: 310).isActive = true
            let accept = UI.button(item.pronunciation ? "添加读音别名" : "始终替换") { [weak self] in self?.resolve(item, learn: true) }
            let dismiss = UI.button("忽略") { [weak self] in self?.resolve(item, learn: false) }
            accept.controlSize = .small
            dismiss.controlSize = .small
            accept.toolTip = item.pronunciation ? "仅在专名语境或独立说出时匹配，点击后写入 " + item.ruleLine : "所有应用中，将「\(item.wrong)」替换为「\(item.right)」"
            accept.setAccessibilityLabel(accept.toolTip)
            dismiss.setAccessibilityLabel("忽略建议 \(text)")
            suggestions.addArrangedSubview(UI.hstack([summary, accept, dismiss], spacing: 8))
        }
    }

    private func resolve(_ item: EditLearner.Suggestion, learn: Bool) {
        do {
            if learn {
                guard let change = try EditLearner.learn(item, at: Settings.hotwordsURL) else {
                    showToast("词库有冲突，未添加替换", canUndo: false)
                    refreshLexicon()
                    return
                }
                undoLearning = change
                undoLines = nil
                refreshLexicon()
                showToast("已学习「\(item.right)」")
            } else {
                try EditLearner.ignore(item)
                refreshHero()
                showToast("已忽略这条建议", canUndo: false)
            }
        } catch {
            showToast("无法保存，请检查文件权限", canUndo: false)
        }
    }

    private func refreshLexicon() {
        Settings.reloadHotwords()
        NotificationCenter.default.post(name: .hotwordsChanged, object: nil)
    }

    private func copyTuningPrompt() {
        Paster.copy(Tuning.prompt())
        Log.w("从设置页复制了 Agent 调优提示词")
        copyButton.title = "已复制 · 粘给 Agent"
        copyResetWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.copyButton.title = "复制调优提示词" }
        copyResetWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.2, execute: work)
    }

    // MARK: - 统一词库

    private func reloadAll() {
        refreshHero()
        let lines = Settings.hotwordLines()
        let snap = HotwordLexicon.parse(lines)
        var parts = ["\(snap.totalTerms) 个词条"]
        if snap.replacementRuleCount > 0 { parts.append("\(snap.replacementRuleCount) 条替换") }
        if snap.aliasRuleCount > 0 { parts.append("\(snap.aliasRuleCount) 组读音") }
        lexiconMeta.stringValue = parts[0]
        lexiconMeta.toolTip = parts.joined(separator: " · ")

        if snap.needsCleanup {
            let issueCount = snap.redundantCount + snap.invalidLines.count
            cleanupButton.title = "整理去重 (\(issueCount))"
            cleanupButton.isHidden = false
        } else {
            cleanupButton.isHidden = true
        }
        listDoc.render(snapshot: snap, width: SettingsWindow.inner - 2)
    }

    private func normalizeLexicon() {
        let before = Settings.hotwordLines()
        let after = HotwordLexicon.normalize(before, dropInvalid: false)
        guard after != before else { return }
        undoLearning = nil
        undoLines = before
        Settings.saveHotwords(after)
        showToast("已合并重复项（\(before.count) 行 → \(after.count) 行）")
    }

    private func deleteTerm(_ term: String) {
        let before = Settings.hotwordLines()
        let after = HotwordLexicon.removing(term: term, from: before)
        guard after != before else { return }
        undoLearning = nil
        undoLines = before
        Settings.saveHotwords(after)
        showToast("已移除「\(term)」")
    }

    private func commitQuickAdd() {
        let raw = quickInput.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return }
        let before = Settings.hotwordLines()
        let res = HotwordLexicon.adding(raw, to: before)
        quickInput.stringValue = ""
        guard res.lines != before else {
            showToast("「\(res.addedTerm ?? raw)」已在词库中", canUndo: false)
            return
        }
        undoLearning = nil
        undoLines = before
        Settings.saveHotwords(res.lines)
        showToast("已加入「\(res.addedTerm ?? raw)」")
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy sel: Selector) -> Bool {
        if sel == #selector(NSResponder.insertNewline(_:)) {
            commitQuickAdd()
            return true
        }
        return false
    }

    // MARK: - 轻提示与撤销

    private func buildToast() {
        toast.wantsLayer = true
        toast.layer?.backgroundColor = NSColor(white: 0.12, alpha: 0.92).cgColor
        toast.layer?.cornerRadius = 8
        let undo = NSButton(title: "撤销", target: nil, action: nil)
        undo.identifier = NSUserInterfaceItemIdentifier("undo")
        undo.isBordered = false
        undo.attributedTitle = NSAttributedString(string: "撤销", attributes: [.font: NSFont.systemFont(ofSize: 12, weight: .semibold), .foregroundColor: NSColor(hex: 0x6cb4ff)])
        undo.onAction { [weak self] _ in self?.performUndo() }
        let h = UI.hstack([toastText, undo], spacing: 12)
        h.edgeInsets = NSEdgeInsets(top: 6, left: 14, bottom: 6, right: 12)
        h.translatesAutoresizingMaskIntoConstraints = false
        toast.addSubview(h)
        toast.translatesAutoresizingMaskIntoConstraints = false
        toast.isHidden = true
        view.addSubview(toast)
        NSLayoutConstraint.activate([
            h.leadingAnchor.constraint(equalTo: toast.leadingAnchor), h.trailingAnchor.constraint(equalTo: toast.trailingAnchor),
            h.topAnchor.constraint(equalTo: toast.topAnchor), h.bottomAnchor.constraint(equalTo: toast.bottomAnchor),
            toast.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            toast.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -58),
        ])
    }

    private func showToast(_ message: String, canUndo: Bool = true) {
        toastText.stringValue = message
        toast.subviews.first?.subviews.first(where: { $0.identifier?.rawValue == "undo" })?.isHidden = !canUndo
        toast.isHidden = false
        toastWork?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.toast.isHidden = true }
        toastWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 4, execute: w)
    }

    private func performUndo() {
        toast.isHidden = true
        if let change = undoLearning {
            undoLearning = nil
            do { try change.undo() }
            catch { showToast("词库已变化或不可写，未撤销", canUndo: false) }
            refreshLexicon()
            return
        }
        guard let prev = undoLines else { return }
        undoLines = nil
        Settings.saveHotwords(prev)
    }
}

// MARK: - 词库绘制组件

private enum LexiconStyle {
    static let wrong = UI.dynamic(light: NSColor(hex: 0xC2410C), dark: NSColor(hex: 0xFF9A62))
    static let right = UI.dynamic(light: NSColor(hex: 0x15803D), dark: NSColor(hex: 0x5AD17F))
    static let alias = UI.dynamic(light: NSColor(hex: 0x1D4ED8), dark: NSColor(hex: 0x7EB6FF))
    static let warn = UI.dynamic(light: NSColor(hex: 0xB45309), dark: NSColor(hex: 0xF5B54A))
    static let replaceTagBG = UI.dynamic(light: NSColor(hex: 0xFFF1E6), dark: NSColor(hex: 0xFF9A62, alpha: 0.16))
    static let aliasTagBG = UI.dynamic(light: NSColor(hex: 0xEBF3FF), dark: NSColor(hex: 0x669DF6, alpha: 0.16))
    static let chipBG = UI.dynamic(light: NSColor(hex: 0xF6F7F9), dark: NSColor(white: 1, alpha: 0.07))
    static let chipHover = UI.dynamic(light: NSColor(hex: 0xECEEF2), dark: NSColor(white: 1, alpha: 0.13))
    static let chipBorder = UI.dynamic(light: NSColor(hex: 0xE5E7EB), dark: NSColor(white: 1, alpha: 0.09))
}

/// 在同一个圆角滚动区域里展示「带纠错规则的词条」和「常用热词」：每个标准词只出现一次。
private final class LexiconCanvas: NSView {
    var onDeleteTerm: ((String) -> Void)?

    override var isFlipped: Bool { true }

    func render(snapshot: HotwordLexicon.Snapshot, width: CGFloat) {
        subviews.forEach { $0.removeFromSuperview() }
        let padX: CGFloat = 14
        let innerW = width - padX * 2
        var y: CGFloat = 12

        let ruled = snapshot.entries.filter(\.hasRules)
        let plain = snapshot.entries.filter { !$0.hasRules }

        if snapshot.entries.isEmpty && snapshot.invalidLines.isEmpty {
            let empty = UI.label("词库还是空的，用一段时间后让 Agent 帮你整理第一批专属词", size: 12.5, color: .tertiaryLabelColor)
            empty.sizeToFit()
            empty.setFrameOrigin(NSPoint(x: (width - empty.frame.width) / 2, y: 96))
            addSubview(empty)
            setFrameSize(NSSize(width: width, height: 218))
            return
        }

        if !ruled.isEmpty {
            y = addSubheader("纠错与读音规则", count: ruled.count, x: padX, y: y)
            for (idx, entry) in ruled.enumerated() {
                let row = RuledEntryRow(entry: entry, isLast: idx == ruled.count - 1)
                row.onDelete = { [weak self] in self?.onDeleteTerm?(entry.term) }
                let h = row.neededHeight(width: innerW)
                row.frame = NSRect(x: padX, y: y, width: innerW, height: h)
                addSubview(row)
                y += h
            }
            y += 12
        }

        if !plain.isEmpty {
            y = addSubheader("常用热词", count: plain.count, x: padX, y: y)
            let gapX: CGFloat = 7
            let gapY: CGFloat = 7
            var cx = padX
            let chipH: CGFloat = 27
            for entry in plain {
                let chip = TermChip(term: entry.term)
                chip.onDelete = { [weak self] in self?.onDeleteTerm?(entry.term) }
                let w = min(innerW, chip.idealWidth)
                if cx > padX && cx + w > padX + innerW {
                    cx = padX
                    y += chipH + gapY
                }
                chip.frame = NSRect(x: cx, y: y, width: w, height: chipH)
                addSubview(chip)
                cx += w + gapX
            }
            y += chipH + 12
        }

        if !snapshot.invalidLines.isEmpty {
            let warn = UI.wrapping("未生效规则（左边至少 2 字且右边非空）：" + snapshot.invalidLines.joined(separator: "；"),
                                   size: 11.5, color: LexiconStyle.warn, width: innerW)
            let h = warn.fittingSize.height
            warn.frame = NSRect(x: padX, y: y, width: innerW, height: h)
            addSubview(warn)
            y += h + 12
        }

        setFrameSize(NSSize(width: width, height: max(y, 218)))
    }

    private func addSubheader(_ title: String, count: Int, x: CGFloat, y: CGFloat) -> CGFloat {
        let label = UI.label("\(title)  \(count)", size: 11, weight: .semibold, color: .tertiaryLabelColor)
        label.sizeToFit()
        label.setFrameOrigin(NSPoint(x: x, y: y))
        addSubview(label)
        return y + label.frame.height + 6
    }
}

/// 单条「带规则的标准词」行：左边显示标准词，右边紧凑列「替换 / 读音」错法，悬停出现 ×。
private final class RuledEntryRow: NSView {
    let entry: HotwordLexicon.Entry
    let isLast: Bool
    var onDelete: (() -> Void)?
    private var hover = false { didSet { needsDisplay = true } }

    init(entry: HotwordLexicon.Entry, isLast: Bool) {
        self.entry = entry
        self.isLast = isLast
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }

    private var linesCount: Int {
        (entry.replacements.isEmpty ? 0 : 1) + (entry.aliases.isEmpty ? 0 : 1)
    }

    func neededHeight(width: CGFloat) -> CGFloat {
        max(34, CGFloat(linesCount) * 22 + 12)
    }

    private var xRect: NSRect {
        NSRect(x: bounds.width - 20, y: (bounds.height - 16) / 2, width: 16, height: 16)
    }

    override func draw(_ dirty: NSRect) {
        if hover {
            LexiconStyle.chipHover.withAlphaComponent(0.55).setFill()
            NSBezierPath(roundedRect: bounds.insetBy(dx: -4, dy: 1), xRadius: 6, yRadius: 6).fill()
        }

        let termAttr: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 13, weight: .semibold),
            .foregroundColor: NSColor.labelColor,
        ]
        let termStr = entry.term as NSString
        let termSize = termStr.size(withAttributes: termAttr)
        let termColW: CGFloat = 124
        termStr.draw(in: NSRect(x: 2, y: (bounds.height - termSize.height) / 2, width: termColW - 8, height: termSize.height),
                     withAttributes: termAttr)

        var y: CGFloat = linesCount == 1 ? (bounds.height - 18) / 2 : 7
        let detailW = max(60, bounds.width - termColW - 28)

        if !entry.replacements.isEmpty {
            drawTag(title: "替换", text: entry.replacements.joined(separator: " · "),
                    tagColor: LexiconStyle.wrong, tagBG: LexiconStyle.replaceTagBG,
                    x: termColW, y: y, maxWidth: detailW)
            y += 21
        }
        if !entry.aliases.isEmpty {
            drawTag(title: "读音", text: entry.aliases.joined(separator: " · "),
                    tagColor: LexiconStyle.alias, tagBG: LexiconStyle.aliasTagBG,
                    x: termColW, y: y, maxWidth: detailW)
        }

        if hover {
            NSColor.tertiaryLabelColor.setFill()
            NSBezierPath(ovalIn: xRect).fill()
            let x = NSAttributedString(string: "×", attributes: [.font: NSFont.systemFont(ofSize: 11.5, weight: .medium), .foregroundColor: NSColor.windowBackgroundColor])
            let s = x.size()
            x.draw(at: NSPoint(x: xRect.midX - s.width / 2, y: xRect.midY - s.height / 2 - 0.5))
        }

        if !isLast {
            NSColor.separatorColor.withAlphaComponent(0.55).setFill()
            NSRect(x: 0, y: bounds.height - 1, width: bounds.width, height: 1 / (window?.backingScaleFactor ?? 2)).fill()
        }
    }

    private func drawTag(title: String, text: String, tagColor: NSColor, tagBG: NSColor, x: CGFloat, y: CGFloat, maxWidth: CGFloat) {
        let tagRect = NSRect(x: x, y: y, width: 32, height: 17)
        tagBG.setFill()
        NSBezierPath(roundedRect: tagRect, xRadius: 4, yRadius: 4).fill()
        let tagAttr: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 10, weight: .semibold), .foregroundColor: tagColor]
        let ts = (title as NSString).size(withAttributes: tagAttr)
        (title as NSString).draw(at: NSPoint(x: tagRect.midX - ts.width / 2, y: tagRect.midY - ts.height / 2), withAttributes: tagAttr)

        let ps = NSMutableParagraphStyle()
        ps.lineBreakMode = .byTruncatingTail
        let textAttr: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedSystemFont(ofSize: 11.5, weight: .regular),
            .foregroundColor: NSColor.secondaryLabelColor,
            .paragraphStyle: ps,
        ]
        let textRect = NSRect(x: tagRect.maxX + 8, y: y + 1, width: max(20, maxWidth - 40), height: 16)
        (text as NSString).draw(in: textRect, withAttributes: textAttr)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    override func mouseEntered(with event: NSEvent) { hover = true }
    override func mouseExited(with event: NSEvent) { hover = false }
    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if xRect.insetBy(dx: -4, dy: -4).contains(p) { onDelete?() }
    }
}

/// 纯常用热词的胶囊标签，悬停右侧露出安静的 ×。
private final class TermChip: NSView {
    let term: String
    var onDelete: (() -> Void)?
    private var hover = false { didSet { needsDisplay = true } }
    private static let font = NSFont.systemFont(ofSize: 12.5, weight: .regular)

    init(term: String) {
        self.term = term
        super.init(frame: .zero)
        toolTip = term
    }

    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }

    var idealWidth: CGFloat {
        let w = (term as NSString).size(withAttributes: [.font: Self.font]).width
        return ceil(w) + 28
    }

    private var xRect: NSRect {
        NSRect(x: bounds.width - 19, y: (bounds.height - 14) / 2, width: 14, height: 14)
    }

    override func draw(_ dirty: NSRect) {
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 7, yRadius: 7)
        (hover ? LexiconStyle.chipHover : LexiconStyle.chipBG).setFill()
        path.fill()
        LexiconStyle.chipBorder.setStroke()
        path.lineWidth = 0.5
        path.stroke()

        let attr: [NSAttributedString.Key: Any] = [.font: Self.font, .foregroundColor: NSColor.labelColor]
        let size = (term as NSString).size(withAttributes: attr)
        let x: CGFloat = hover ? 9 : (bounds.width - size.width) / 2
        (term as NSString).draw(at: NSPoint(x: x, y: (bounds.height - size.height) / 2), withAttributes: attr)

        if hover {
            NSColor.tertiaryLabelColor.setFill()
            NSBezierPath(ovalIn: xRect).fill()
            let mark = NSAttributedString(string: "×", attributes: [.font: NSFont.systemFont(ofSize: 10.5, weight: .medium), .foregroundColor: NSColor.windowBackgroundColor])
            let s = mark.size()
            mark.draw(at: NSPoint(x: xRect.midX - s.width / 2, y: xRect.midY - s.height / 2 - 0.5))
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    override func mouseEntered(with event: NSEvent) { hover = true }
    override func mouseExited(with event: NSEvent) { hover = false }
    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if xRect.insetBy(dx: -4, dy: -4).contains(p) { onDelete?() }
    }
}
