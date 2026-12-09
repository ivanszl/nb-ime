// 和 Agent 一起迭代：菜单栏或设置「AI 调优」里点一下，复制一段提示词粘给你的 Agent。
// Agent 照 docs/tune-with-agent.md 读本机的日志、改字记录、词库和 config.json，
// 找出反复出现的错与可以精简的规则，先给用户看、同意后再改，每次调完在 tuning.md 末尾记一节（「## 2026-11-01」开头）。

import Foundation

enum Tuning {
    static var recordURL: URL { Settings.dir.appendingPathComponent("tuning.md") }
    static let repo = "https://github.com/libin1528/nb-ime"

    struct Status {
        let lastTuned: Date?
        let daysSinceLast: Int?
        let inputs: Int
        let edited: Int
        let topSignals: [EditLearner.Suggestion]
        let lexicon: HotwordLexicon.Snapshot

        /// 达到建议迭代的节奏：攒够改字数、过了一周且有改字、或词库出现明显重复/失效规则
        var isDue: Bool {
            if edited >= 15 { return true }
            if let days = daysSinceLast, days >= 7, edited >= 5 { return true }
            if lastTuned == nil, edited >= 8 { return true }
            if lexicon.redundantCount >= 3 || !lexicon.invalidLines.isEmpty { return true }
            return false
        }

        var headline: String {
            if isDue {
                if edited >= 15 { return "已手动改过 \(edited) 句，建议和 Agent 迭代一轮" }
                if let days = daysSinceLast, days >= 7, edited >= 5 { return "距上次迭代已 \(days) 天，适合让 Agent 复盘一轮" }
                if lexicon.needsCleanup { return "词库有重复或失效条目，可让 Agent 一并整理" }
                return "已积累足够样本，建议和 Agent 迭代一轮"
            }
            if inputs == 0 { return "等待新的使用样本" }
            return "输入与改字记录"
        }

        var detail: String {
            let start = lastTuned.map { "自" + DateFormatter.localizedString(from: $0, dateStyle: .medium, timeStyle: .none) + "起" } ?? "自首条记录起"
            return "\(start) · 可观察输入 \(inputs) 句，其中手动改过 \(edited) 句。"
        }

        /// 菜单栏右侧简洁提示
        var menuHint: String? {
            if isDue {
                if edited > 0 { return "建议迭代 · 改过 \(edited) 句" }
                if lexicon.needsCleanup { return "建议迭代 · 整理词库" }
                return "建议迭代"
            }
            if edited > 0 { return "已改过 \(edited) 句" }
            return nil
        }
    }

    /// 源码目录：build.sh 编译时写进 Info.plist；没有（别人下的包）就是 nil，让 agent 去 clone
    static var sourceDir: String? {
        guard let d = Bundle.main.object(forInfoDictionaryKey: "NBSourceDir") as? String,
              FileManager.default.fileExists(atPath: d + "/docs/tune-with-agent.md") else { return nil }
        return d
    }

    /// tuning.md 里最后一节的日期
    static func lastTuned() -> Date? {
        guard let text = try? String(contentsOf: recordURL, encoding: .utf8) else { return nil }
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        return text.split(separator: "\n").reversed().lazy
            .filter { $0.hasPrefix("## ") }
            .compactMap { f.date(from: String($0.dropFirst(3).prefix(10))) }
            .first
    }

    /// 上次调优以后：输入了几次、改过几次（没调过就从头数）
    static func since(_ date: Date?) -> (inputs: Int, edited: Int) {
        guard let text = try? String(contentsOf: EditLog.url, encoding: .utf8) else { return (0, 0) }
        let iso = ISO8601DateFormatter()
        var inputs = 0, edited = 0
        for line in text.split(separator: "\n") {
            guard let row = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any] else { continue }
            if let date, let t = (row["time"] as? String).flatMap(iso.date), t < date { continue }
            inputs += 1
            if row["changed"] as? Bool == true,
               EditLog.changed(typed: row["typed"] as? String ?? "", final: row["final"] as? String ?? "") { edited += 1 }
        }
        return (inputs, edited)
    }

    static func status(now: Date = Date()) -> Status {
        let last = lastTuned()
        let days = last.map { Calendar.current.dateComponents([.day], from: $0, to: now).day ?? 0 }
        let counts = since(last)
        let signals = EditLearner.loadSuggestions(since: last, minCount: 2, limit: 3)
        let lexicon = HotwordLexicon.parse(Settings.hotwordLines())
        return Status(lastTuned: last, daysSinceLast: days, inputs: counts.inputs, edited: counts.edited,
                      topSignals: signals, lexicon: lexicon)
    }

    static func prompt() -> String {
        let st = status()
        let data = Settings.dir.path
        let when: String = {
            guard let last = st.lastTuned else { return "还没调过，从头看（共记录可观察输入 \(st.inputs) 句，手动改过 \(st.edited) 句）。" }
            let f = DateFormatter()
            f.dateFormat = "yyyy-MM-dd"
            return "上次调优是 \(f.string(from: last))，之后记录了 \(st.inputs) 句可观察输入，其中 \(st.edited) 句我又手动改过。"
        }()
        var extras: [String] = []
        if !st.topSignals.isEmpty {
            let summary = st.topSignals.map { "\($0.wrong) → \($0.right)（\($0.count) 次）" }.joined(separator: "；")
            extras.append("- 自动检测到的高频改字线索：\(summary)")
        }
        if st.lexicon.needsCleanup {
            extras.append("- 词库现状：共 \(st.lexicon.totalTerms) 个标准词，另有 \(st.lexicon.redundantCount) 处可合并/去重的冗余条目"
                          + (st.lexicon.invalidLines.isEmpty ? "" : "、\(st.lexicon.invalidLines.count) 条未生效规则") + "，请一并审查清理。")
        }
        let extraBlock = extras.isEmpty ? "" : "\n" + extras.joined(separator: "\n")
        let src = sourceDir.map { "源码在本机 \($0)" } ?? "源码：\(repo)，clone 到本地"
        let guide = sourceDir.map { "\($0)/docs/tune-with-agent.md" } ?? "仓库里的 docs/tune-with-agent.md"
        return """
        帮我迭代优化 NB 输入法（我每天在用的、围绕 Agent 持续调优的语音输入法）：看看最近哪里老出错，从热词/替换规则、config.json 参数或代码上一起改好。照 \(guide) 做，改之前先给我看。
        \(src)。
        我的使用数据都在本机，只在本机读，别贴到网上：
        - 日志：\(NSHomeDirectory())/Library/Logs/NBIME.log
        - 改字记录（我输入后又改成了什么，最有用）：\(EditLog.url.path)
        - 词库与替换规则（热词、固定替换 =、读音别名 ~=）：\(Settings.hotwordsURL.path)
        - 设置（包含由 AI 维护的细节参数）：\(data)/config.json
        - 录音：最近 20 段在 \(data)/recordings，改过字的在 \(EditLog.dir.path)
        - 调优记录：\(recordURL.path)
        \(when)\(extraBlock)
        """
    }
}
