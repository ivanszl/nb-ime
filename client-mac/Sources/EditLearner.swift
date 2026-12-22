// 从本地 edits/edits.jsonl 自动发现反复手动修改的词对，在热词页顶部给出非打扰式建议。
import Foundation

enum EditLearner {
    struct Suggestion: Equatable {
        let wrong: String
        let right: String
        let count: Int
        var key: String { "\(wrong.lowercased())=>\(right)" }
        var pronunciation = false
        var ruleLine: String { wrong + (pronunciation ? "~=" : "=") + right }
    }

    // 只筛选读音相近的候选。实际匹配仍走专名上下文，绝不全局折叠发音。
    static func similarReading(_ a: String, _ b: String) -> Bool {
        func reading(_ c: Character) -> String? {
            guard c.unicodeScalars.count == 1, let u = c.unicodeScalars.first,
                  (0x4E00...0x9FFF).contains(u.value),
                  let latin = String(c).applyingTransform(.mandarinToLatin, reverse: false)
            else { return nil }
            var syllable = latin.folding(options: .diacriticInsensitive, locale: nil)
            for (from, to) in [("zh","z"), ("ch","c"), ("sh","s"), ("n","l"), ("f","h")] {
                if syllable.hasPrefix(from) {
                    syllable = to + syllable.dropFirst(from.count)
                    break
                }
            }
            if syllable.hasSuffix("ang") || syllable.hasSuffix("eng") || syllable.hasSuffix("ing") {
                syllable.removeLast()
            }
            return syllable
        }
        guard a != b, a.count == b.count, (2...6).contains(a.count) else { return false }
        return zip(a,b).allSatisfy { x, y in
            guard let lhs = reading(x), let rhs = reading(y) else { return false }
            return lhs == rhs
        }
    }

    private static let stopHan = Set("的了是在把和也都就这那呢吗吧啊哦嗯呃与及或并被让给对从到向为有没不很更最")
    private static let sentenceBreaks = CharacterSet(charactersIn: "。！？!?；;\r\n")
    private static let trimChars = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "，,、。！？!?；;：:\"'“”‘’()（）[]【】"))
    static var ignoredURL: URL { Settings.dir.appendingPathComponent("ignored-suggestions.json") }

    /// 从一次「输入 typed → 修改后 final」中提取局部词级纠错；整句重写或标点微调返回 nil。
    static func extractCorrection(typed: String, final: String) -> (wrong: String, right: String)? {
        let a = Array(typed.trimmingCharacters(in: .whitespacesAndNewlines))
        let b = Array(final.trimmingCharacters(in: .whitespacesAndNewlines))
        guard !a.isEmpty, !b.isEmpty, a != b else { return nil }

        var p = 0
        while p < a.count, p < b.count, a[p] == b[p] { p += 1 }
        var sa = a.count, sb = b.count
        while sa > p, sb > p, a[sa - 1] == b[sb - 1] { sa -= 1; sb -= 1 }

        // 若 diff 落在英文/数字词中间（如 Clochat → ClawChat 拆成 lo → lawC），扩到完整 ASCII 词边界。
        func isASCIIWord(_ c: Character) -> Bool {
            c.unicodeScalars.allSatisfy { $0.isASCII && (CharacterSet.alphanumerics.contains($0) || $0 == "_" || $0 == "-") }
        }
        while p > 0, (p < a.count && isASCIIWord(a[p]) || p < b.count && isASCIIWord(b[p]) || isASCIIWord(a[p - 1])) && isASCIIWord(a[p - 1]) {
            p -= 1
        }
        while sa < a.count, sb < b.count, isASCIIWord(a[sa]) && isASCIIWord(b[sb]) {
            sa += 1; sb += 1
        }

        // 单汉字替换（如 登塔 → 灯塔 只差「登/灯」）：向相邻非虚词汉字扩一字，满足替换规则「至少两字」。
        func isContentHan(_ c: Character) -> Bool {
            c.unicodeScalars.allSatisfy { (0x4E00...0x9FFF).contains($0.value) } && !stopHan.contains(c)
        }
        if sa - p == 1, sb - p == 1, isContentHan(a[p]), isContentHan(b[p]) {
            if sa < a.count, sb < b.count, a[sa] == b[sb], isContentHan(a[sa]) {
                sa += 1; sb += 1
            } else if p > 0, isContentHan(a[p - 1]) {
                p -= 1
            }
        }

        let wrong = String(a[p..<sa]).trimmingCharacters(in: trimChars)
        let right = String(b[p..<sb]).trimmingCharacters(in: trimChars)
        guard wrong.count >= 2, wrong.count <= 12,
              right.count >= 2, right.count <= 20,
              wrong != right else { return nil }
        if wrong.rangeOfCharacter(from: sentenceBreaks) != nil || right.rangeOfCharacter(from: sentenceBreaks) != nil { return nil }
        if wrong.filter({ $0 == " " }).count > 2 || right.filter({ $0 == " " }).count > 2 { return nil }
        // 整句超过大半都被改写（且不是短中文词换成较长英文术语）时，更可能是重新组织语言而不是局部错词。
        if a.count >= 8, b.count >= 8, min(wrong.count, right.count) >= 4,
           Double(wrong.count) / Double(a.count) > 0.65, Double(right.count) / Double(b.count) > 0.65 {
            return nil
        }
        return (wrong, right)
    }

    /// 统计 JSONL 文本中的高频局部纠错，过滤已有热词/替换规则与用户忽略项。
    static func suggestions(jsonl: String, existingLines: [String], ignored: Set<String> = [],
                            since: Date? = nil, minCount: Int = 2, limit: Int = 5) -> [Suggestion] {
        summary(jsonl: jsonl, existingLines: existingLines, ignored: ignored,
                since: since, minCount: minCount, limit: limit).suggestions
    }

    struct Summary {
        var inputs = 0
        var edited = 0
        var suggestions: [Suggestion] = []
    }

    /// 菜单和自动建议共用一次读取、同一段 [since, before) 样本。旧记录没有时间时仅在首次调优前使用。
    static func summary(jsonl: String, existingLines: [String], ignored: Set<String>,
                        since: Date?, before: Date? = nil, minCount: Int, limit: Int) -> Summary {
        let iso = ISO8601DateFormatter()
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        var result = Summary()
        var spoken: [String: Int] = [:]
        var counts: [String: (wrong: String, right: String, count: Int)] = [:]
        for line in jsonl.split(whereSeparator: \.isNewline) {
            guard let row = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any] else { continue }
            if let stamp = row["time"] as? String {
                guard let time = iso.date(from: stamp) ?? fractional.date(from: stamp) else { continue }
                if let since, time < since { continue }
                if let before, time >= before { continue }
            } else if since != nil { continue }
            result.inputs += 1
            guard row["changed"] as? Bool == true,
                  let typed = row["typed"] as? String,
                  let final = row["final"] as? String,
                  EditLog.changed(typed: typed, final: final) else { continue }
            result.edited += 1
            guard let pair = extractCorrection(typed: typed, final: final) else { continue }
            let key = "\(pair.wrong.lowercased())=>\(pair.right.lowercased())"
            if let raw = row["recognized"] as? String, raw.contains(pair.wrong) {
                spoken[key, default: 0] += 1
            }
            if var existing = counts[key] {
                existing.count += 1
                counts[key] = existing
            } else {
                counts[key] = (pair.wrong, pair.right, 1)
            }
        }

        // 同一个词被改成不同目标时，不能将某一次语境里的选择推广到所有应用。
        let destinations = Dictionary(grouping: counts.values, by: { $0.wrong.lowercased() })
        let ignoredLower = Set(ignored.map { $0.lowercased() })
        let frequent = counts.values
            .filter { $0.count >= minCount && destinations[$0.wrong.lowercased()]?.count == 1 }
            .map { Suggestion(wrong: $0.wrong, right: $0.right, count: $0.count) }
        result.suggestions = frequent.compactMap { item -> Suggestion? in
                guard similarReading(item.wrong, item.right) else { return item }
                guard let n = spoken[item.key.lowercased()], n >= max(2, minCount) else { return nil }
                return Suggestion(wrong: item.wrong, right: item.right, count: n, pronunciation: true)
            }
            .filter { !ignoredLower.contains($0.key.lowercased()) && canLearn($0, lines: existingLines) }
            .sorted { a, b in
                if a.count != b.count { return a.count > b.count }
                return a.right.count > b.right.count
            }
            .prefix(limit)
            .map { $0 }
        return result
    }

    /// 一键学习只生成一条可逆的词级替换，不覆盖已知专名、读音别名或其他替换。
    static func canLearn(_ item: Suggestion, lines: [String]) -> Bool {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: " .-_+"))
        guard [item.wrong, item.right].allSatisfy({ word in
            word.rangeOfCharacter(from: allowed.inverted) == nil && word.contains(where: { $0.isLetter })
        }), let parsed = ReplaceRule.parse(item.wrong + "=" + item.right), parsed.from == [item.wrong],
            parsed.to == item.right, !parsed.isPronunciationAlias else { return false }
        let rules = lines.compactMap(ReplaceRule.parse)
        let protected = lines.filter { !ReplaceRule.isRule($0) } + rules.map { $0.to }
        guard !protected.contains(where: { !Replace.apply($0, [parsed]).hits.isEmpty }) else { return false }
        let variants = rules.map { ReplaceRule(from: $0.from, to: $0.to) }
        return Replace.apply(item.wrong, variants).hits.isEmpty &&
            Replace.apply(item.right, variants).hits.isEmpty &&
            !rules.flatMap({ $0.from }).contains(where: { !Replace.apply($0, [parsed]).hits.isEmpty })
    }

    struct Learning {
        let before: String
        let after: String
        let url: URL

        func undo() throws {
            guard try String(contentsOf: url, encoding: .utf8).utf8.elementsEqual(after.utf8) else {
                throw CocoaError(.fileWriteFileExists)
            }
            try before.write(to: url, atomically: true, encoding: .utf8)
        }
    }

    /// 再次从磁盘校验，保留手写注释、空行和规则优先级。
    static func learn(_ item: Suggestion, at url: URL) throws -> Learning? {
        let before = try String(contentsOf: url, encoding: .utf8)
        let lines = before.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.hasPrefix("#") }
        guard item.count >= 2, canLearn(item, lines: lines) else { return nil }
        let separator = before.isEmpty || before.hasSuffix("\n") ? "" : "\n"
        let after = before + separator + item.ruleLine + "\n"
        try after.write(to: url, atomically: true, encoding: .utf8)
        return Learning(before: before, after: after, url: url)
    }

    /// 将「wrong=right」合并进现有热词行：若已有指向同一 `right` 的替换规则（不区分大小写），直接追加到左侧。
    static func mergeRule(wrong: String, right: String, into lines: [String]) -> (lines: [String], added: String) {
        var out = lines
        for (i, line) in out.enumerated() {
            guard let rule = ReplaceRule.parse(line), !rule.isPronunciationAlias,
                  rule.to.caseInsensitiveCompare(right) == .orderedSame else { continue }
            if rule.from.contains(where: { $0.caseInsensitiveCompare(wrong) == .orderedSame }) {
                return (out, line)
            }
            let merged = (rule.from + [wrong]).joined(separator: "、") + "=" + rule.to
            out[i] = merged
            return (out, merged)
        }
        let line = "\(wrong)=\(right)"
        out.append(line)
        return (out, line)
    }

    static func loadIgnored() -> Set<String> {
        guard let data = try? Data(contentsOf: ignoredURL),
              let arr = try? JSONSerialization.jsonObject(with: data) as? [String] else { return [] }
        return Set(arr)
    }

    static func ignore(_ suggestion: Suggestion) throws {
        var set = loadIgnored()
        set.insert(suggestion.key)
        let data = try JSONSerialization.data(withJSONObject: Array(set).sorted(), options: [.prettyPrinted])
        try data.write(to: ignoredURL, options: .atomic)
    }
}
