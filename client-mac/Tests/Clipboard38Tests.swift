import Cocoa

private final class MemoryBoard: DeliveryBoard {
    var changeCount = 0
    var accessBehavior = NSPasteboard.AccessBehavior.alwaysAllow
    var pasteboardItems: [NSPasteboardItem]? = []
    var types: [NSPasteboard.PasteboardType]? { pasteboardItems?.first?.types ?? [] }
    func string(forType type: NSPasteboard.PasteboardType) -> String? { pasteboardItems?.first?.string(forType: type) }
    func clearContents() -> Int { changeCount += 1; pasteboardItems = []; return changeCount }
    func writeObjects(_ objects: [NSPasteboardWriting]) -> Bool {
        pasteboardItems = objects as? [NSPasteboardItem]
        return pasteboardItems != nil
    }
}

@main enum Clipboard38Tests {
    static func main() {
        run(MemoryBoard())
        if CommandLine.arguments.contains("--real") {
            let board = NSPasteboard.withUniqueName()
            defer { board.releaseGlobally() }
            run(board)
        }
    }
    static func run(_ board: DeliveryBoard) {
        let clock = PasteClock()
        var remote = false, keys = 0
        var logs = [String]()
        func host() -> PasteTarget { PasteTarget(pid: 1, bundleID: remote ? "com.carriez.rustdesk" : "local") }
        var failNext = false
        let d = PasteDelivery(pasteboard: board, target: host, post: { _ in keys += 1 },
                              later: clock.later, now: { clock.now }, log: { logs.append($0) },
                              write: { b, items in
            if failNext { failNext = false; return false }
            return b.writeObjects(items)
        })
        func copy(_ text: String, _ marker: String? = nil) {
            _ = board.clearContents()
            let item = NSPasteboardItem()
            precondition(item.setString(text, forType: .string))
            if let marker { precondition(item.setData(Data([1]), forType: .init(marker))) }
            precondition(board.writeObjects([item]))
        }
        func read() -> String? { board.string(forType: .string) }
        func send(_ restore: Bool = true) { d.paste("dictated", restore: restore, destination: host()) }
        copy("original", "org.example.extra")
        send()
        clock.advance(0.1)
        precondition(keys == 2 && read() == "dictated" && d.recoveryID == nil)
        clock.advance(0.5)
        precondition(read() == "original" && board.pasteboardItems?.first?.data(forType: .init("org.example.extra")) == Data([1]))
        precondition(logs.contains { $0.contains("outcome=verified") })
        copy("delayed")
        clock.advance(3)
        precondition(read() == "delayed" && logs.contains { $0.contains("changed=true") })
        let id = d.recoveryID!
        failNext = true
        precondition(!d.recover(id) && read() == "delayed")
        precondition(d.recover(id) && read() == "original" && !d.recover(id))
        remote = true
        send()
        clock.advance(0.3)
        copy("dictated")
        clock.advance(0.6)
        precondition(keys == 6)
        d.restoreBeforeExit()
        clock.advance(2)
        precondition(read() == "dictated")
        let stale = d.recoveryID!
        copy("original")
        send()
        clock.advance(1)
        copy("dictated", "org.example.extra")
        clock.advance(2)
        precondition(read() == "dictated" && !d.recover(stale))
        copy("original")
        send()
        clock.advance(1)
        copy("new copy")
        clock.advance(2)
        precondition(read() == "new copy")
        let expired = d.recoveryID!
        clock.advance(121)
        precondition(!d.recover(expired))
        copy("private", "org.nspasteboard.ConcealedType")
        send()
        clock.advance(3)
        precondition(read() == "private" && d.recoveryID == nil)
        remote = false
        _ = board.clearContents()
        send()
        clock.advance(1)
        precondition(read() == nil && d.recoveryID == nil)
        copy("before")
        for _ in 0..<10 { send() }
        clock.advance(6)
        precondition(read() == "before" && keys == 40)
        send(false)
        clock.advance(1)
        precondition(read() == "dictated" && d.recoveryID == nil)
        precondition(!logs.contains { $0.contains("dictated") || $0.contains("original") })
        print("PASS", type(of: board))
    }
}
