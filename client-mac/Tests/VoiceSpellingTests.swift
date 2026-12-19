import Foundation

@main enum VoiceSpellingTests {
    static func main() {
        var passed = 0, failed = 0
        func check(_ condition: Bool, _ label: String) {
            if condition { passed += 1 } else { failed += 1; print("FAIL \(label)") }
        }
        let greeting = "欢迎一下新同事，来自 Gemini 的星语"
        let corrected = "欢迎一下新同事，来自 Gemini 的星屿"
        let instruction = "名字写错了，星星的星，岛屿的屿，其他都别动"
        let explanation = "（星星的星，岛屿的屿）"
        let separated = "，星星的星，岛屿的语。"
        for (source, spoken, expected) in [
            (greeting, "岛屿的屿", corrected),
            ("星语", "岛屿的屿", "星屿"),
            (greeting, instruction, corrected),
            ("星语", instruction, "星屿"),
            ("星语", "名字写错了星星的星岛屿的语其他都别动", "星屿"),
            (greeting, "名字写错了，星星的星，岛屿的雨。", corrected),
            (greeting, "名字应该是星屿，星星的星，岛屿的屿", corrected),
            ("🌠来宾 李雨！", "宇宙的语", "🌠来宾 李宇！"),
            ("来宾李雨和王宇", "把李雨的雨改成宇宙的宇", "来宾李宇和王宇"),
            ("来宾李雨和王宇", "李雨的雨是宇宙的宇", "来宾李宇和王宇"),
            ("欢迎星语和小雨！", "星语，岛屿的屿", "欢迎星屿和小雨！"),
            ("小雨和" + greeting, instruction, "小雨和" + corrected),
            ("今天下雨。欢迎李雨。", "李子的李，宇宙的宇", "今天下雨。欢迎李宇。"),
            (greeting + explanation + "！", instruction, corrected + explanation + "！"),
            (greeting + separated, "岛屿的屿", corrected + separated),
            (greeting + separated, "岛屿的屿，把后面的释字删掉", corrected + "。"),
            (greeting + explanation + "！", "去掉后面的释字", greeting + "！"),
            ("他说「删掉整句」；李雨。", "宇宙的宇", "他说「删掉整句」；李宇。")
        ] {
            check(VoiceEdit.action(spoken, source: source) == .replace(expected), "\(source) / \(spoken)")
        }
        let ambiguous = "星语和小雨都来了。"
        if case .choose(let prompt, let options) = VoiceEdit.action("岛屿的屿", source: ambiguous) {
            check(prompt.contains("屿"), "clarifies only the target")
            check(options.map(\.text) == ["星屿和小雨都来了。", "星语和小屿都来了。"], "one change per option")
            check(Set(options.map(\.label)).count == 2, "distinct locations")
        } else { check(false, "clarification required") }
        for (source, spoken) in [
            ("星屿", "岛屿的屿"), ("小王", "岛屿的屿"), ("星鱼", "岛屿的屿"),
            ("小雨", "把星语的语改成岛屿的屿"), ("小雨", "把雨改成李子的李，宇宙的宇"),
            (greeting, "去掉后面的释字"), ("雨宇语羽与予雨", "岛屿的屿"),
            ("星屿和小屿", "岛屿的屿"), (greeting, "把星语的星改成岛屿的屿")
        ] {
            if case .stop = VoiceEdit.action(spoken, source: source) { check(true, spoken) }
            else { check(false, "must not apply \(source) / \(spoken)") }
        }
        for spoken in ["改成明天开会", "把小林换成陈雨", "翻译成英文", "岛屿的雨很大。", "「岛屿的屿」", "她说，岛屿的屿",
                       "他叫李雨，下雨的雨。", "今晚的风", "雨语的宇", "不是岛屿的屿", "别用岛屿的屿", "她说岛屿的屿"] {
            check(VoiceSpelling.action(spoken, source: greeting) == nil, "no spelling shortcut for \(spoken)")
        }
        func keeps(_ text: String, _ command: String) -> Bool {
            VoiceSpelling.preservesExplanations(text, source: greeting + explanation, instruction: command)
        }
        check(keeps(corrected + explanation, "语气自然一点"), "preserve original evidence")
        check(!keeps(corrected, "语气自然一点"), "prevent dropped evidence")
        check(!keeps(corrected, "不要删掉释字"), "negation")
        check(keeps(corrected, "去掉后面的释字"), "explicit deletion")
        print("VoiceSpellingTests \(passed) passed, \(failed) failed")
        if failed > 0 { exit(1) }
    }
}
