import Cocoa

@main enum FeedbackTests {
    static func main() throws {
        var passed = 0
        func check(_ ok: Bool, _ message: String) {
            precondition(ok, message)
            passed += 1
        }
        let row = #"{"recognized":"登塔","typed":"登塔","final":"灯塔","changed":true}"#
        func learn(_ rows: [String]) -> [EditLearner.Suggestion] {
            EditLearner.suggestions(jsonl: rows.joined(separator: "\n"), existingLines: [])
        }
        check(learn([row]).isEmpty, "single occurrence")
        check(learn([row,row.replacingOccurrences(of: "recognized", with: "unknown")]).isEmpty, "raw evidence")
        check(learn([row,row,row.replacingOccurrences(of: "灯塔", with: "灯光")]).isEmpty, "conflict")
        let item = learn([row,row]).first!
        check(item.ruleLine == "登塔~=灯塔", "alias")
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        try "".write(to: file, atomically: true, encoding: .utf8)
        _ = try EditLearner.learn(item, at: file)
        let rule = ReplaceRule.parse(try String(contentsOf: file, encoding: .utf8).trimmingCharacters(in: .newlines))!
        func resolve(_ s: String) -> String {
            let named = LocalNameCandidates.resolve(s, hotwords: [rule.to], aliases: [rule], times: []).text
            return Hotfix.apply(named, [rule.to], aliases: [rule])
        }
        check(resolve("项目叫登塔") == "项目叫灯塔", "name")
        check(resolve("今天登塔看日出") == "今天登塔看日出", "ordinary phrase")
        for (a,b) in [("四方","市方"),("蓝天","南天"),("湖水","福水"),("新光","星光")] {
            check(EditLearner.similarReading(a,b), a)
        }
        check(!EditLearner.similarReading("苹果","香蕉"), "unrelated")
        print("FeedbackTests passed", passed)
    }
}
