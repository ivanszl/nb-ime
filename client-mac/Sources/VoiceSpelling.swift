import Foundation

// 只在选区编辑中识别完整的释字口令。口令给出读音和写法，写回时只改匹配的字。
enum VoiceSpelling {
    private static let hint = #"(\p{Han}{2,4}?)的(\p{Han})"#
    private static let token = try! NSRegularExpression(pattern: #"[，,、。；;\s]*"# + hint)
    private static let explanations = try! NSRegularExpression(pattern:
        #"(?<!\p{Han})"# + hint + #"(?:[，,、 \t]*"# + hint + #")*(?!\p{Han})"#)

    // ASR 有时把「词语的语」末字听成别的同音字。只取词中唯一同音同调的字。
    private static func spelling(_ text: String) -> String? {
        let raw = text as NSString
        var end = 0, result = ""
        for match in token.matches(in: text, range: NSRange(location: 0, length: raw.length)) {
            guard match.range.location == end else { return nil }
            let word = raw.substring(with: match.range(at: 1))
            let stated = raw.substring(with: match.range(at: 2))
            let possible = Set(word.filter { Hotfix.sameHanReading(String($0), stated) })
            guard possible.count == 1, let character = possible.first else { return nil }
            result.append(character)
            end = NSMaxRange(match.range)
        }
        return end == raw.length && !result.isEmpty ? result : nil
    }

    // 选区里原有的释字是正文。既不能当作纠错位置，也不能被模型顺带删掉。
    static func ranges(in source: String) -> [Range<String.Index>] {
        explanations.matches(in: source, range: NSRange(source.startIndex..., in: source)).compactMap {
            guard let range = Range($0.range, in: source), spelling(String(source[range])) != nil else { return nil }
            return range
        }
    }

    private static func deletion(in text: String) -> Range<String.Index>? {
        let verb = #"(?:删掉?|删除|去掉|去除|移除)"#
        let object = #"(?:原来|原文|已有|后面|后边|后头|最后)?的?(?:那段|这段|那些|这些)?(?:释字|解释名字(?:怎么写)?|名字的解释|拆字说明)(?:的部分|那一段|那段|部分)?"#
        let marker = #"(?:^|[，,、。；;])(?:只|再|顺便)?(?:把|将)?"#
        return text.range(of: marker + "(?:" + verb + object + "|" + object + verb + ")$", options: .regularExpression)
    }

    static func preservesExplanations(_ result: String, source: String, instruction: String) -> Bool {
        if deletion(in: instruction.trimmingCharacters(in: .punctuationCharacters)) != nil { return true }
        var rest = result[...]
        for range in ranges(in: source) {
            guard let kept = rest.range(of: source[range]) else { return false }
            rest = rest[kept.upperBound...]
        }
        return true
    }

    static func action(_ spoken: String, source: String) -> VoiceEdit.Action? {
        guard spoken.contains("的") || spoken.contains("释字") || spoken.contains("解释") || spoken.contains("拆字") else { return nil }
        let punctuation = CharacterSet(charactersIn: "，,。！？!?、：:；;")
        var command = spoken.replacingOccurrences(of: #"\s+"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: punctuation)
        func strip(_ pattern: String) {
            command = command.replacingOccurrences(of: pattern, with: "", options: .regularExpression)
                .trimmingCharacters(in: punctuation)
        }
        strip(#"^(?:请|麻烦)?(?:帮我|给我)?"#)
        strip(#"(?:其它|其他|其余|别的)(?:地方|内容|文字|部分|字|的)?(?:都|一律)?(?:不要|别|不用|不)(?:动|改动?|变|变动|修改)(?:了)?$"#)
        let remove = deletion(in: command)
        if let remove { command = String(command[..<remove.lowerBound]).trimmingCharacters(in: punctuation) }
        let deleteOnly = command.isEmpty && remove != nil
        strip(#"^(?:这个|那个|这里的)?(?:人名|名字|姓名|这个字)(?:(?:写|打|听|识别|弄)?错了?|不对|改一下|应该是|应该写成|是)?"#)

        // 只接受完整释字短句，避免把引述或正文里的「不是」当成操作。
        let correction = #"^(?:(\p{Han}{1,6})的(\p{Han})[，, ]*)?不是(?:这个|那个)?(\p{Han})[，, ]*(?:应该是|是|改成|用)(\p{Han}{2,4}的\p{Han})$"#
        if let match = try? NSRegularExpression(pattern: correction).firstMatch(in: command, range: NSRange(command.startIndex..., in: command)) {
            let raw = command as NSString
            let old = raw.substring(with: match.range(at: 3))
            let hint = raw.substring(with: match.range(at: 4))
            guard let desired = spelling(hint), Hotfix.sameHanReading(old, desired) else { return .stop("请说明要改的字") }
            if match.range(at: 1).location != NSNotFound {
                let name = raw.substring(with: match.range(at: 1))
                guard Hotfix.sameHanReading(raw.substring(with: match.range(at: 2)), old) else { return .stop("请说明要改的字") }
                command = "把\(name)的\(old)改成\(hint)"
            } else { command = hint }
        }

        // 限定「把某人（的某字）改成…」中的目标。带引号、完整文案、复合要求仍由上层处理。
        var target: String?, stated: Character?
        if let operation = command.range(of: #"替换为|替换成|改成|改为|换成|写成|(?<=的\p{Han})是"#, options: .regularExpression) {
            var name = String(command[..<operation.lowerBound])
                .replacingOccurrences(of: #"^(?:把|将)"#, with: "", options: .regularExpression)
                .replacingOccurrences(of: #"(?:这个)?(?:名字|人名|姓名)$"#, with: "", options: .regularExpression)
            if name.dropLast().last == "的" {
                stated = name.last
                name = String(name.dropLast(2))
            }
            if !name.isEmpty {
                guard name.range(of: #"^\p{Han}{1,8}$"#, options: .regularExpression) != nil else { return nil }
                target = name
            }
            command = String(command[operation.upperBound...]).trimmingCharacters(in: punctuation)
        }
        strip(#"^(?:应该是|用的是|就是|要用|是用|是)"#)
        guard command.range(of: #"^(?:不要|不用|别|不是|不能|删除|删掉|去掉|保留|他说|她说|我说|比如|例如)"#,
                            options: .regularExpression) == nil else { return nil }
        let desired: String
        if deleteOnly {
            desired = ""
        } else if let value = spelling(command) {
            desired = value
        } else if let split = command.firstIndex(where: { "，,：:、".contains($0) }),
                  let value = spelling(String(command[command.index(after: split)...])),
                  Hotfix.sameHanReading(String(command[..<split].suffix(value.count)), value) {
            // 先说名字再释字。名字可辅助定位，释字只覆盖已指明的部分。
            let name = String(command[..<split])
            guard name.range(of: #"^\p{Han}{1,4}$"#, options: .regularExpression) != nil,
                  name.count == value.count || source.contains(name) else { return nil }
            if target == nil, source.contains(name) { target = name }
            desired = value
        } else {
            return nil
        }
        if let stated, !Hotfix.sameHanReading(String(stated), desired) {
            return .stop("指定的字与释字读音不同")
        }

        let spans = ranges(in: source)
        var text = source
        if remove != nil {
            guard spans.count == 1, var span = spans.first else { return .stop("请选择含一处释字的文字") }
            // 只带走释字自己的括号或前导逗号。句尾标点、后续正文一律保留。
            if let left = source[..<span.lowerBound].last, let right = source[span.upperBound...].first,
               (left == "（" && right == "）") || (left == "(" && right == ")") {
                span = source.index(before: span.lowerBound)..<source.index(after: span.upperBound)
            } else if let left = source[..<span.lowerBound].last, "，,、：:".contains(left) {
                span = source.index(before: span.lowerBound)..<span.upperBound
            }
            text.removeSubrange(span)
            if deleteOnly { return text.isEmpty ? .stop("删除后没有正文") : .replace(text) }
        }

        let characters = Array(text)
        let width = desired.count
        let protected = remove == nil ? spans.map {
            text.distance(from: text.startIndex, to: $0.lowerBound)..<text.distance(from: text.startIndex, to: $0.upperBound)
        } : []
        var matches: [Range<Int>] = []
        for index in characters.indices where index + width <= characters.count {
            let range = index..<(index + width)
            guard !protected.contains(where: { $0.overlaps(range) }),
                  Hotfix.sameHanReading(String(characters[range]), desired) else { continue }
            if let target {
                let length = target.count
                guard length >= width, (max(0, range.upperBound - length)...index).contains(where: {
                    $0 + length <= characters.count && String(characters[$0..<($0 + length)]) == target
                }) else { continue }
            }
            matches.append(range)
        }
        guard let first = matches.first else { return .stop("选区里没找到对应的字") }
        func updated(_ range: Range<Int>) -> String {
            var result = characters
            result.replaceSubrange(range, with: desired)
            return String(result)
        }
        if matches.count == 1 || matches.allSatisfy({ String(characters[$0]) == desired }) {
            let result = updated(first)
            return result == source ? .stop("已经是这个写法") : .replace(result)
        }
        guard matches.count <= 5 else { return .stop("同音字较多，请缩小选区") }
        let options = matches.enumerated().map { i, range -> VoiceEdit.Option in
            let left = String(characters[..<range.lowerBound].suffix(6))
            let right = String(characters[range.upperBound...].prefix(6))
            let label = "第\(i + 1)处  \(left)【\(String(characters[range]))】\(right)"
            return VoiceEdit.Option(label: label, text: updated(range))
        }
        return .choose(prompt: "哪一处改成「\(desired)」？", options: options)
    }
}
