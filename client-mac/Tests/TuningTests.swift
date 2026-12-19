// 使用完整客户端源码（去掉 main.swift），在独立空白的临时 HOME=CFFIXED_USER_HOME 运行。
import Foundation

@main enum TuningTests {
    static var passed = 0
    static var failed = 0

    static func check(_ condition: Bool, _ name: String) {
        if condition { passed += 1 }
        else { failed += 1; print("FAIL:", name) }
    }

    static func main() throws {
        let env = ProcessInfo.processInfo.environment
        let fm = FileManager.default
        guard let home = env["CFFIXED_USER_HOME"], home == env["HOME"],
              home.hasPrefix("/tmp/") || home.hasPrefix("/private/tmp/"),
              Settings.dir.resolvingSymlinksInPath() == URL(fileURLWithPath: home)
                .appendingPathComponent("Library/Application Support/NBIME").resolvingSymlinksInPath(),
              !fm.fileExists(atPath: Settings.dir.path) else {
            print("SKIP: 需要独立、空白的临时 HOME")
            return
        }
        try fm.createDirectory(at: EditLog.dir, withIntermediateDirectories: true)
        func record(_ headings: String) throws {
            try headings.write(to: Tuning.recordURL, atomically: true, encoding: .utf8)
        }
        func row(_ time: String?, _ final: String = "打开 ClawChat 看看", changed: Bool = true) -> String {
            var data: [String: Any] = ["typed": "打开 Clochat 看看", "final": final, "changed": changed]
            if let time { data["time"] = time }
            return String(decoding: try! JSONSerialization.data(withJSONObject: data), as: UTF8.self)
        }
        let iso = ISO8601DateFormatter()
        let start = iso.date(from: "2020-12-11T15:59:59Z")!
        let end = iso.date(from: "2020-12-12T00:00:01Z")!
        let stamp = "2020-12-11T23:59:59+08:00"
        let title = "## " + stamp
        let legacy = "## 2020-12-11"
        let untimed = row(nil)
        try (untimed + "\n" + untimed).write(to: EditLog.url, atomically: true, encoding: .utf8)
        check(Tuning.lastTuned() == nil, "首次调优没有起点")
        let all = Tuning.status(now: end)
        check(all.inputs == 2 && all.edited == 2 && all.topSignals.first?.count == 2, "未调优时兼容无时间的历史")
        try record(legacy + " 旧记录\r\n正文")
        let midnight = Calendar(identifier: .gregorian).date(from: DateComponents(year: 2020, month: 12, day: 11))
        check(Tuning.lastTuned() == midnight, "旧标题按本机零点解释")
        try record(legacy + "（第一次）")
        check(Tuning.lastTuned() == midnight, "兼容紧跟日期的旧说明")
        try record(legacy + "\n" + title + "\n保留正文\n### 2021-03-01\n## 其他说明")
        check(Tuning.lastTuned() == start, "旧标题之后的精确时区标题")
        try record(title + "\n## 2020-12-12T00:00:00+08:00")
        check(Tuning.lastTuned() == start.addingTimeInterval(1), "跨日间隔一秒")
        try record("## 2020-12-11T01:00:00Z\n## 2020-12-11T15:59:59Z")
        check(Tuning.lastTuned() == start, "同日两次取最新的 UTC 标题")
        try record(title + "\n## 2020-12-11T10:00:00-06:00 第二轮")
        check(Tuning.lastTuned() == start.addingTimeInterval(1), "同日负时区换算")
        try record(title + "\n## 2020-12-12T08:09:10\n## 2020-12-12T坏时间\n## 2020-02-30")
        check(Tuning.lastTuned() == start, "缺时区、损坏时间戳或非法日期不能退化为零点")
        try record("## " + Tuning.timestamp(start))
        check(Tuning.lastTuned() == start, "提示词的本机时间能无损写回标题")

        let rows = [
            row("2020-12-11T15:59:58.999Z", "打开 Other 看看"),
            row("2020-12-11T15:59:59Z"),
            row("2020-12-12T00:00:00+08:00"),
            row("2020-12-12T00:00:00.999Z", "打开 Clochat 看看", changed: false),
            row("2020-12-11T18:00:00Z", " \n "),
            row("2020-12-12T08:00:01+08:00", "打开 Other 看看"),
            row("2020-12-12T00:00:02Z"),
            untimed, row("invalid"), "invalid JSON"
        ].joined(separator: "\n")
        try rows.write(to: EditLog.url, atomically: true, encoding: .utf8)
        try record(title)
        let current = Tuning.status(now: end)
        check(current.inputs == 4 && current.edited == 2, "起点计入、截止排除，空白不计改字")
        check(current.menuHint == "已改过 2 句", "菜单计数")
        check(current.topSignals == [.init(wrong: "Clochat", right: "ClawChat", count: 2)], "同一周期外的改法不干扰自动建议")
        check(current.detail.contains(Tuning.timestamp(start)), "设置提示给出秒级起点")
        let prompt = Tuning.prompt()
        check(prompt.contains(Tuning.timestamp(start)) && prompt.contains("时区"), "复制的调优提示词包含起点和写入约定")
        let next = Tuning.since(end, before: end.addingTimeInterval(2))
        check(next.inputs == 2 && next.edited == 2, "截止那一秒归下期，无遗漏或重复")
        check(Tuning.since(start, before: start).inputs == 0, "空区间不计入记录")
        let one = [untimed, row("invalid"), row("2020-12-11T15:59:58Z"), row(stamp)].joined(separator: "\n")
        check(EditLearner.suggestions(jsonl: one, existingLines: [], since: start).isEmpty, "跨周期或时间不明不凑足两次")
        print("Tuning: \(passed) passed, \(failed) failed")
        if failed > 0 { exit(1) }
    }
}
