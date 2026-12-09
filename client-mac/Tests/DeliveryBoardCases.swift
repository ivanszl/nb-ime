// 所有读写都限定在新建的命名板。辅助进程执行普通的复制，父进程覆盖应用
// 对 generalPasteboard 的查询，使再次引入自动借板时测试会失败且不污染系统板。
import Cocoa
import ObjectiveC

enum DeliveryBoardCases {
    typealias Check = (Bool, String) -> Void
    typealias Submit = (_ remote: Bool, _ validate: @escaping () -> Bool) -> PasteStatus?

    private static let prefix = "com.newbaselab.nbime.clipboard-test."
    private static let marker = NSPasteboard.PasteboardType(prefix + "data")

    static func runHelperIfNeeded() {
        let args = CommandLine.arguments
        guard args.dropFirst().first == "--fixture-copy" else { return }
        guard args.count == 3, args[2].hasPrefix(prefix),
              UUID(uuidString: String(args[2].dropFirst(prefix.count))) != nil else { exit(4) }
        let board = NSPasteboard(name: .init(args[2]))
        board.clearContents()
        guard board.writeObjects(items("U")) else { exit(5) }
        // AppKit 可在第一次读取时才请求推导出的文本格式。像一个仍在运行的
        // 复制来源一样提供这些数据，父进程核对完成后结束本辅助进程。
        RunLoop.current.run(until: Date().addingTimeInterval(10))
        exit(0)
    }

    private static func items(_ text: String) -> [NSPasteboardItem] {
        let rich = NSPasteboardItem(), binary = NSPasteboardItem()
        precondition(rich.setString(text, forType: .string))
        precondition(rich.setData(Data("{\\rtf1 \(text)}".utf8), forType: .rtf))
        precondition(rich.setData(Data("<b>\(text)</b>".utf8), forType: .html))
        precondition(binary.setData(Data([0, 255]) + Data(text.utf8), forType: marker))
        return [rich, binary]
    }

    struct Item: Equatable {
        let types: [String]
        let data: [Data?]
        init(_ item: NSPasteboardItem) {
            let ordered = item.types.sorted { $0.rawValue < $1.rawValue }
            types = ordered.map(\.rawValue)
            data = ordered.map { item.data(forType: $0) }
        }
    }

    private static func copyFromSecondProcess(_ board: NSPasteboard) -> Process? {
        let revision = board.changeCount
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
        proc.arguments = ["--fixture-copy", board.name.rawValue]
        do { try proc.run() } catch { return nil }
        let deadline = ProcessInfo.processInfo.systemUptime + 6
        while proc.isRunning && ProcessInfo.processInfo.systemUptime < deadline {
            if board.changeCount != revision, board.string(forType: .string) == "U",
               board.pasteboardItems?.count == 2 { return proc }
            RunLoop.current.run(until: Date().addingTimeInterval(0.01))
        }
        if proc.isRunning { proc.terminate() }
        return nil
    }

    static func run(submit: Submit, check: Check) {
        let board = NSPasteboard(name: .init(prefix + UUID().uuidString))
        defer { board.releaseGlobally() }
        let selector = NSSelectorFromString("generalPasteboard")
        guard let method = class_getClassMethod(NSPasteboard.self, selector) else {
            check(false, "无法隔离测试板，终止并发回归")
            return
        }
        var accesses = 0
        let replacement: @convention(block) (AnyObject) -> NSPasteboard = { _ in
            accesses += 1
            return board
        }
        let imp = imp_implementationWithBlock(replacement)
        let original = method_setImplementation(method, imp)
        defer {
            method_setImplementation(method, original)
            imp_removeBlock(imp)
        }
        // 用一次显式查询证明替身有效，之后计数只覆盖自动投递。
        check(NSPasteboard.general.name == board.name && accesses == 1, "系统板访问被重定向到专用板")
        accesses = 0

        func prepare() {
            board.clearContents()
            precondition(board.writeObjects(items("A")))
        }
        func content() -> [Item] { (board.pasteboardItems ?? []).map(Item.init) }
        // AppKit 在发布到板时会附加类型别名。以独立板上实际公布的字节为预期。
        let reference = NSPasteboard.withUniqueName()
        defer { reference.releaseGlobally() }
        reference.clearContents()
        precondition(reference.writeObjects(items("U")))
        let u = (reference.pasteboardItems ?? []).map(Item.init)
        precondition(u.count == 2 && u.allSatisfy { !$0.types.isEmpty && !$0.data.contains(nil) })
        for remote in [false, true] {
            prepare()
            let a = content(), revision = board.changeCount
            var appended = false
            let status = submit(remote) {
                if !appended { appended = board.writeObjects(items("U")) }
                return true
            }
            // 不支持的目标可以在首次校验前终止；同一代数追加仍执行。
            if !appended { appended = board.writeObjects(items("U")) }
            check(appended && board.changeCount == revision, "原板在同一代追加后版本仍相同")
            check(content() == a + u && accesses == 0, remote ? "远端预检竞争保留每个条目和格式" : "本地预检竞争保留每个条目和格式")
            check(status == (remote ? .unsupported : .observed), "本地确认和远端明确未发分别可辨")
        }

        for deferred in [false, true] {
            prepare()
            let revision = board.changeCount
            if deferred { check(submit(false, { true }) == .observed, "延迟归还竞争的本地输入已完成") }
            var writer: Process?
            var published: [Item] = []
            defer { if let writer, writer.isRunning { writer.terminate(); writer.waitUntilExit() } }
            let concurrentCopy = {
                if writer == nil {
                    writer = copyFromSecondProcess(board)
                    published = content()
                }
                return true
            }
            if deferred {
                _ = concurrentCopy()
            } else {
                check(submit(false, concurrentCopy) == .observed, "借板竞争的本地输入已完成")
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.4))
            check(writer?.isRunning == true && board.changeCount != revision && published == u,
                  "第二进程的正常复制实际发布了所有格式和数据")
            check(content() == published && published.count == 2 && accesses == 0, deferred ? "延迟归还窗口保留用户刚复制的每项格式" : "借板窗口保留用户刚复制的每项格式")
        }
        prepare()
        let initial = content()
        check(submit(true, { true }) == .unsupported, "远端无安全通道时未调用输入")
        RunLoop.current.run(until: Date().addingTimeInterval(2.8))
        check(content() == initial && accesses == 0, "超过旧远端读取窗口后也只能读到用户原文")
        let chosen = HistoryEntry(text: "手动取回 👩🏽‍💻\n另一行", date: Date(), seconds: 1, app: "fixture", delivery: .notSent)
        let newer = HistoryEntry(text: "另一条新句", date: Date(), seconds: 1, app: "fixture", delivery: .confirmed)
        let menu = MenuBar(recentEntries: { [newer, chosen] }, hotkeys: { [] }, editedCount: { 0 },
                           retypeAction: RetypeAction(observe: { _ in nil }), captureDestination: { nil })
        menu.preferredRecovery = chosen.id
        menu.menuNeedsUpdate(menu.menu)
        let row = menu.menu.items.first { $0.toolTip == chosen.text }
        check(accesses == 0 && content() == initial, "打开恢复菜单本身不访问剪贴板")
        if let row { menu.menu.performActionForItem(at: menu.menu.index(of: row)) }
        check(row != nil && accesses > 0 && board.string(forType: .string) == chosen.text,
              "一步显式菜单动作通过生产复制写入所选原句")
    }
}
