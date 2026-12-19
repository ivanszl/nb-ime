import Foundation

/// 普通听写的保真检查。只决定是否接受模型结果，不自行写入改口或补字。
enum PolishFidelity {
    private static func matches(_ pattern: NSRegularExpression, in text: String) -> [String] {
        pattern.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap {
            Range($0.range, in: text).map { String(text[$0]) }
        }
    }

    private static let quotes = try! NSRegularExpression(pattern:
        #"“[^”]*(?:”|$)|「[^」]*(?:」|$)|『[^』]*(?:』|$)|《[^》]*(?:》|$)|‘[^’]*(?:’|$)|"[^"]*(?:"|$)|`[^`]*(?:`|$)|'[^'\n]+'"#)
    private static let verbatim = ["原话", "原样保留", "保留原文", "逐字", "一字不漏", "保留口误", "原文是",
                                   "比如我说", "举个例子", "这句话怎么", "他说的是", "她说的是"]
    private static let clauses = CharacterSet(charactersIn: "，。！？；,!?;\n\r")
    private static let breaks = clauses.union(CharacterSet(charactersIn: "、： \t"))

    static func preservesQuotes(_ raw: String, _ out: String) -> Bool {
        let quoted = matches(quotes, in: raw)
        // 比较原文中已有的完整引文。允许模型给未加引号的正文加引号。
        if !quoted.isEmpty && quoted != matches(quotes, in: out) { return false }
        if verbatim.contains(where: raw.contains) ||
            (quoted.isEmpty && ["他说", "她说", "例如我说", "比如说"].contains(where: raw.contains)) {
            // 没有可靠边界，或用户明确要求照录，连引号外的限定一起保护。
            return compact(raw) == compact(out)
        }
        return true
    }

    private static func compact(_ text: String) -> String {
        text.components(separatedBy: breaks).joined()
    }

    // 技术串保留大小写、路径分隔符、选项前缀和内部标点。金额、精度、符号、单位按整体比较。
    private static let unit = #"毫秒|分钟|小时|万元|亿元|秒|分|天|周|月|年|点|次|个|项|份|元|万|亿|米|度|%|％|℃|°C|GB|MB|ms"#
    private static let hanNumber = #"[零〇一二两三四五六七八九十百千万亿]+"#
    private static let number = #"[+±−-]?[0-9]+(?:[.:][0-9]+)*"#
    private static let path = #"(?:[A-Za-z]:|~|\.{1,2})?[/\\][A-Za-z0-9_./\\~-]+"#
    private static let identifier = #"[A-Za-z_][A-Za-z0-9_]*(?:[.-][A-Za-z0-9_]+)*"#
    private static let literals = try! NSRegularExpression(pattern:
        #"(?:[A-Za-z]:|~|\.{1,2})?[/\\][\p{Han}A-Za-z0-9_./\\~-]+|"# +
        "-+\(identifier)|\(identifier)(?:[/\\\\]\(identifier))*|" +
        "(?:\(number)|\(hanNumber))[ \\t]*(?:\(unit))|\(number)|\(hanNumber)|[/\\\\]|--")
    private static let limits = try! NSRegularExpression(pattern:
        #"不要|不能|不得|不许|不用|不允许|没有|无需|禁止|除非|至少|最多|必须|只有|仅限|不|没|别|勿|未|无|非|只|仅|才|方可|负(?=\s*[0-9零一二两三四五六七八九十])"#)

    private static func values(_ text: String) -> [String] {
        matches(literals, in: text).map { token in
            let t = token.filter { !$0.isWhitespace }
            // 沿用 2 天/两天、15 个/十五个的读法等价。前导零、符号和小数均不折算。
            let digits = t.prefix(while: \.isNumber)
            if !digits.isEmpty, !t.contains("."), !t.contains(":"),
               !(digits.count > 1 && digits.first == "0") {
                // 只能归一化读数，content 会把 % 和 ° 等单位符号去掉。
                return String(Polish.content(String(digits))) + t.dropFirst(digits.count)
            }
            return t
        }
    }

    // 只验证一个相邻值替换。前后动作、单位、额外条件都必须能够原样拼回。
    private static let cue = try! NSRegularExpression(pattern:
        #"[，,。；;]\s*(?:[呃嗯哦][，,]?\s*)?(?:不对|不是|我是说)[，,：:]\s*"#)
    private static let value = try! NSRegularExpression(pattern:
        "\(path)|\(identifier)|周[一二三四五六日天](?:上午|下午|晚上)?|(?:\(number)|\(hanNumber))(?:[ \\t]*(?:\(unit)))?")
    private static let contrast = try! NSRegularExpression(pattern:
        #"^不是(周[一二三四五六日天]|[0-9]+(?:秒|天|元)?)[，,]是(周[一二三四五六日天]|[0-9]+(?:秒|天|元)?)[。.]?$"#)

    static func correctedReference(_ raw: String, _ out: String) -> String? {
        guard raw.contains("不对") || raw.contains("不是") || raw.contains("我是说"),
              matches(quotes, in: raw).isEmpty else { return nil }
        if let m = contrast.firstMatch(in: raw, range: NSRange(raw.startIndex..., in: raw)),
           let a = Range(m.range(at: 1), in: raw), let b = Range(m.range(at: 2), in: raw),
           sameKind(String(raw[a]), String(raw[b])), compact(out) == raw[b] {
            return String(raw[b])
        }
        let found = cue.matches(in: raw, range: NSRange(raw.startIndex..., in: raw))
        let r: Range<String.Index>
        if found.count == 1, let match = found.first, let range = Range(match.range, in: raw) {
            r = range
        } else if found.isEmpty, let range = raw.range(of: "不对"), !raw[range.upperBound...].contains("不对") {
            // 无标点只尝试数值等结构化替换，不能把“密码不对”当成口误。
            r = range
        } else { return nil }
        let before = String(raw[..<r.lowerBound]), after = String(raw[r.upperBound...])
        guard let oldMatch = value.matches(in: before, range: NSRange(before.startIndex..., in: before)).last,
              let newMatch = value.firstMatch(in: after, range: NSRange(after.startIndex..., in: after)),
              let old = Range(oldMatch.range, in: before), let new = Range(newMatch.range, in: after) else { return nil }
        let lhs = String(before[old]).trimmingCharacters(in: .whitespaces)
        let rhs = String(after[new]).trimmingCharacters(in: .whitespaces)
        let verb = compact(String(before[old.upperBound...]))
        let lead = compact(String(after[..<new.lowerBound]))
        let suffix = String(after[new.upperBound...])
        guard lhs != rhs, sameKind(lhs, rhs) else { return nil }
        // 缺少停顿标点时只认紧邻的数值或带明确指示的替换，避免吞掉“A 不对 B 开放”中的主语。
        if found.isEmpty && lead.isEmpty && !lhs.contains(where: \.isNumber) { return nil }
        var expected = String(before[..<old.lowerBound]) + rhs
        if verb.isEmpty {
            guard ["", "是", "改成", "改为", "应该是"].contains(lead),
                  !raw[r].contains("不是") else { return nil }
        } else if (lhs.contains("/") || lhs.contains("\\")) && verb.count <= 4 && !lead.isEmpty {
            // “把 /a 删掉，不是，删 /b”：只允许同一动作前移。
            let deletion = ["删", "删除", "删掉"]
            guard verb == lead || (deletion.contains(verb) && deletion.contains(lead)) else { return nil }
            expected += String(before[old.upperBound...])
        } else {
            // “十点见，不对，十一点见”：动作必须在新值后完整复现。
            guard lead.isEmpty && suffix.hasPrefix(verb) else { return nil }
        }
        expected += suffix
        return compact(expected) == compact(out) ? expected : nil
    }

    private static func sameKind(_ a: String, _ b: String) -> Bool {
        func kind(_ value: String) -> String {
            if value.contains("/") || value.contains("\\") { return "path" }
            if value.hasPrefix("周") { return "weekday" }
            if value.first?.isLetter == true && value.first?.isASCII == true { return "identifier" }
            return "number:" + value.drop(while: { $0.isNumber || "-+±−.".contains($0) }).filter { !$0.isWhitespace }
        }
        return kind(a) == kind(b)
    }

    // 非结构化改口仍走旧的删减上限，并要求后文完整，前面的独立条件不得一并消失。
    private static func preservesRestatement(before: String, after: String, output: String) -> Bool {
        let result = compact(output)
        var tail = compact(after)
        if let lead = ["改为", "改成", "应该是", "是"].first(where: tail.hasPrefix) {
            tail.removeFirst(lead.count)
        }
        guard !tail.isEmpty, result.hasSuffix(tail) else { return false }
        let parts = before.components(separatedBy: clauses).map(compact).filter { !$0.isEmpty }
        let prefix = parts.dropLast().joined()
        if result.hasPrefix(prefix) { return true }
        // “先发邮件，再开会。不对，先开会，再发邮件。” 两个动作均还在。
        return parts.allSatisfy { part in
            let body = part.drop(while: { "先再".contains($0) })
            return body.count >= 2 && result.contains(body)
        }
    }

    static func problem(_ raw: String, _ out: String, clean: Polish.Level) -> String? {
        if raw == out { return nil }
        var source = raw
        if clean != .off, raw.contains("不对"), !out.contains("不对"),
           let marker = cue.firstMatch(in: raw, range: NSRange(raw.startIndex..., in: raw)),
           let r = Range(marker.range, in: raw), raw[r].contains("不对") {
            let before = String(raw[..<r.lowerBound]), after = String(raw[r.upperBound...])
            guard preservesRestatement(before: before, after: after, output: out) else { return "改口遗漏条件" }
            // 改口后整句重说时，允许“一份”等同一个量跟着重说一次。仍须通过原有删减检查。
            if compact(out) == compact(after), values(before) == values(after.components(separatedBy: clauses).first ?? ""),
               matches(limits, in: before).isEmpty {
                source = after
            } else {
                source.replaceSubrange(r, with: "，")
            }
        }
        if values(source) != values(out) { return "改动了数值、单位或技术内容" }
        let outputLimits = matches(limits, in: out)
        if matches(limits, in: source) == outputLimits { return nil }
        if clean != .off {
            for word in ["不要", "不能", "只", "别"] {
                source = source.replacingOccurrences(of: word + word, with: word)
            }
        }
        if matches(limits, in: source) != outputLimits { return "改动了否定或限定条件" }
        return nil
    }
}
