import Foundation

// 从新的临时主目录运行，第二个进程核对历史落盘及旧记录兼容性。
@main enum DeliveryHistoryTests {
    static var passed = 0
    static func check(_ value: Bool, _ message: String) {
        precondition(value, message)
        passed += 1
    }

    static func main() throws {
        let fm = FileManager.default
        guard let path = ProcessInfo.processInfo.environment["CFFIXED_USER_HOME"],
              fm.homeDirectoryForCurrentUser.resolvingSymlinksInPath().path == URL(fileURLWithPath: path).resolvingSymlinksInPath().path,
              path.contains("/nbime-"), !fm.fileExists(atPath: Settings.legacyDir.path)
        else { fatalError("请设置独立的临时测试目录") }

        if CommandLine.arguments.contains("--read-back") {
            let entries = History.items
            check(entries.count == 5, "五条历史均可读回")
            check(entries[0].delivery == .unconfirmed && !History.canRetype(entries[0]), "结果不明跨重启仍禁止自动重贴")
            check(entries[0].text == "合成🙂\n两行" && entries[0].edited == "合成修改", "确认状态不改写正文与改字")
            check(entries[1].delivery == .pending && !History.canRetype(entries[1]), "写调用中断仍需人工核对")
            check(entries[2].delivery == .notSent, "等待中的听写重启后明确未发")
            check(entries[3].delivery == .notSent && entries[4].delivery == .legacy, "旧状态可与新条目并存")
        } else {
            guard !fm.fileExists(atPath: History.url.path) else { fatalError("测试目录须为空") }
            try fm.createDirectory(at: Settings.dir, withIntermediateDirectories: true)
            let old: [[String: Any]] = [
                ["text": "原未发送", "time": 200.0, "needsPasteRecovery": true],
                ["text": "旧记录", "time": 100.0]
            ]
            try JSONSerialization.data(withJSONObject: old).write(to: History.url)
            check(History.items.map(\.delivery) == [.notSent, .legacy], "不把旧记录误标为确认")
            let entry = HistoryEntry(text: "合成🙂\n两行", date: Date(), seconds: 1, app: "fixture",
                                     audio: "fixture.wav", delivery: .notSent)
            History.add(entry)
            check(History.canRetype(entry), "明确未发送可由用户重贴")
            History.markDelivery(entry.id, .confirmed)
            check(!History.canRetype(entry) && History.canRetype(History.items[0]), "菜单打开后条目变化，旧动作失效")
            History.markDelivery(entry.id, .unconfirmed)
            check(!History.canRetype(History.items[0]), "结果未确认保留复制入口")
            let earlier = HistoryEntry(text: "先按下、晚定稿", date: entry.date.addingTimeInterval(-1),
                                       seconds: 1, app: "fixture", delivery: .pending)
            History.add(earlier)
            check(History.items.prefix(2).map(\.id) == [entry.id, earlier.id], "连续听写按起录顺序显示")
            let waiting = HistoryEntry(text: "仍在等待", date: earlier.date.addingTimeInterval(-1),
                                       seconds: 1, app: "fixture", delivery: .waiting)
            History.add(waiting)
            check(!History.canRetype(waiting), "等待自动投递期间不能显式重贴")
            History.markEdited(audio: "fixture.wav", final: "合成修改")
            let child = Process()
            child.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
            child.arguments = ["--read-back"]
            try child.run()
            child.waitUntilExit()
            check(child.terminationStatus == 0, "新进程成功读回历史")
        }
        print("DeliveryHistory: \(passed) passed, 0 failed")
    }
}
