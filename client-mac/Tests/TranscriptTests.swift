// swiftc -swift-version 5 $(rg --files Sources -g '*.swift' | rg -v '/main.swift$') Tests/TranscriptTests.swift -o /tmp/nbime-transcript-tests
// 可选参数：本机历史样本 JSON；只读，不连接服务、不修改用户数据。
import Foundation

@main enum TranscriptTests {
    static var passed = 0, failed = 0
    static let words = ["ClawChat", "ClawNest", "Liveware", "小圆", "NewBase", "金波", "Eros", "Wan3", "develop-ui", "session", "joe", "集卡", "Grokbot", "小柚", "Agent", "Claude Code", "hover"]
    static func check(_ value: @autoclosure () -> Bool, _ name: String) {
        if value() { passed += 1 } else { failed += 1; print("FAIL: \(name)") }
    }
    static func shortSentenceTests() {
        var latency = DictationTiming.LatencyWindow()
        check(!latency.record(milliseconds: -1), "未完成的样本不触发延迟提示")
        check(latency.record(milliseconds: 1600), "冷启动高延迟可见")
        for _ in 0..<9 { _ = latency.record(milliseconds: 400) }
        check(!latency.record(milliseconds: 900), "正常波动不标记")
        check(latency.record(milliseconds: 1200), "偶发延迟按历史中位数检出")
        for _ in 0..<32 { _ = latency.record(milliseconds: 1200) }
        check(!latency.record(milliseconds: 1200), "连续变化后基线自动更新")
        let body = "请帮忙确认今晚发布任务已经全部顺利完成并归档" // 22 个汉字
        for tail in ["。", "？", "！", "?", "!"] {
            check(Polish.canSkipModel(String(body.dropLast()) + tail), "纯中文单句含句末标点共 22 字可直出")
            check(!Polish.canSkipModel(body + tail), "纯中文单句含句末标点共 23 字继续润色")
        }
        check(Polish.canSkipModel("请帮忙确认一下，明天上午准时上线。"), "干净两小句（含 1 个逗号，≤25 字）可直出")
        check(!Polish.canSkipModel("请帮忙确认一下今晚的所有变更，明天上午我们再准时上线。"), "两小句超过 25 字继续润色")
        check(!Polish.canSkipModel("先检查配置，再跑测试，最后上线。"), "三个及以上分句继续润色")
        check(!Polish.canSkipModel("帮我查一下怎么处理。"), "带疑问线索却以句号结尾时交给模型补问号")
        check(Polish.canSkipModel("帮我查一下怎么处理？"), "已有问号的干净短问句可直出")
        for text in ["请确认明天上线", "请确认明天上线？！", "请确认明天上线。\n",
                     "请确认 P0 上线。", "请确认明天的3项。", "请确认 明天上线。", "准备工作做完了呢？",
                     "请看看明天的日程。", "需要研究研究方案。", "先检查配置检查配置。",
                     "周三不对周四上线。", "第一项明天完成。"] {
            check(!Polish.canSkipModel(text), "需模型处理：\(text)")
        }
        for opener in ["所以", "但是", "不过", "这样", "那么", "那", "的", "对了", "哇", "就是说"] {
            check(!Polish.canSkipModel(opener + "明天再讨论。"), "保留连接起句：\(opener)")
        }
        for filler in ["嗯", "呃", "啊", "额", "那个", "这个", "就是", "然后", "其实", "我想说", "怎么说"] {
            check(!Polish.canSkipModel("明天" + filler + "再讨论。"), "保留口语线索：\(filler)")
        }
        for text in ["打开 ClawChat。", "请帮我重启 Claude Code。", "切换到Liveware。"] {
            check(Polish.canSkipNamedCommand(text, hotwords: words), "完整术语短指令直出 \(text)")
        }
        for text in ["打开 clawchat。", "打开 Claude。", "打开 Claude Code？", "嗯，打开 ClawChat。",
                     "不要打开 ClawChat。", "打开 Clochat。", "打开 ClawChat。\n", "打开 ClawChat 不对。"] {
            check(!Polish.canSkipNamedCommand(text, hotwords: words), "不确定的短指令保留润色 \(text)")
        }
        var output = "", note = ""
        Polish.run("请打开 Claude Code。", clean: .mid, format: .mid, hotwords: words) { output = $0; note = $1 }
        check(output == "请打开 Claude Code。" && note == "短句直出", "用户热词指令同步直出")
        Polish.run("帮忙查帮忙查服务是否启动。", clean: .strong, format: .mid, hotwords: []) { output = $0; note = $1 }
        check(output == "帮忙查服务是否启动。" && note.hasSuffix("短句直出"), "生产入口先做本机修正，再同步直出")
        Polish.run("好的。", clean: .strong, format: .mid, hotwords: []) { output = $0; note = $1 }
        check(output == "好的。" && note == "太短，不整理", "保留原有极短句路径")
        Polish.run("帮忙查帮忙查服务是否启动。", clean: .off, format: .off, hotwords: []) { output = $0; note = $1 }
        check(output == "帮忙查帮忙查服务是否启动。" && note == "没开", "关闭润色时保留原文")
    }

    static func identifierTests() {
        for (raw, out) in [
            ("P0 缺陷安排今晚修复。", "缺陷安排今晚修复。"),
            ("先修P0再修P01。", "先修再修P01。"),
            ("P0和P0都完成了。", "P0都完成了。"),
            ("P0和P1都完成了。", "P1和P0都完成了。"),
            ("准备发布v1.2.3。", "准备发布v1.2。"),
            ("换成GPT-4o了吗？", "换成GPT-4了吗？"),
            ("确认P0已经完成。", "确认p0已经完成。"),
            ("确认BUG_123已经完成。", "确认BUG123已经完成。"),
        ] {
            for level in [Polish.Level.off, .mid, .strong] {
                check(Polish.problem(raw: raw, out: out, clean: level, hotwords: []) == "改动了技术标识", "拒绝改动技术标识：\(raw)")
            }
        }
        check(Polish.problem(raw: "嗯，P0和GPT-4o都完成了。", out: "P0 和 GPT-4o 都完成了！", clean: .strong, hotwords: []) == nil, "标识间可以整理空格、标点和语气词")
        check(Polish.problem(raw: "今天，嗯，确认一下。", out: "今天确认一下。", clean: .strong, hotwords: []) == nil, "普通中文仍可润色")
        check(Polish.problem(raw: "第二种是我们这2天重构的轻量化模块。", out: "第二种是我们这两天重构的轻量化模块。", clean: .strong, hotwords: []) == nil, "2 与 两 等价，不再误判加了或改了字")
        check(Polish.problem(raw: "比如这2天测试遇到的第一个卡点就是，同一个目录下只能有一个 Agent。", out: "比如这两天测试遇到的第一个卡点就是，同一个目录下只能有一个 Agent。", clean: .strong, hotwords: ["Agent"]) == nil, "这2天 改 这两天 允许通过")
        check(Polish.problem(raw: "我们10分重视用户的反馈。", out: "我们十分重视用户的反馈。", clean: .strong, hotwords: []) == nil, "10 与 十 等价，允许修正为十分")
        check(Polish.problem(raw: "我们这2天做了15个测试。", out: "我们这两天做了十五个测试。", clean: .strong, hotwords: []) == nil, "两位数字与中文读法等价")
        check(Polish.problem(raw: "我们这2天做了15个测试。", out: "我们这三天做了十六个测试。", clean: .strong, hotwords: []) != nil, "真正改动数值仍必须拦截")
        check(Polish.problem(raw: "请检查 P2 接口。", out: "请检查 P两 接口。", clean: .strong, hotwords: []) == "改动了技术标识", "技术标识内的数字仍严格保留")

        // 熔断器逻辑验证
        var cb = Polish.CircuitBreaker(failureThreshold: 3, cooldown: 45)
        let t0 = Date(timeIntervalSince1970: 1_000)
        check(!cb.shouldSkip(now: t0), "初始状态不跳过润色")
        check(!cb.recordFailure(now: t0) && !cb.shouldSkip(now: t0), "第 1 次失败不熔断")
        check(!cb.recordFailure(now: t0.addingTimeInterval(1)) && !cb.shouldSkip(now: t0.addingTimeInterval(1)), "第 2 次失败不熔断")
        check(cb.recordFailure(now: t0.addingTimeInterval(2)) && cb.shouldSkip(now: t0.addingTimeInterval(10)), "连续第 3 次失败开启熔断")
        check(!cb.shouldSkip(now: t0.addingTimeInterval(48)), "冷却期满放行探测请求")
        check(cb.recordFailure(now: t0.addingTimeInterval(48)) && cb.shouldSkip(now: t0.addingTimeInterval(60)), "探测仍失败时立即重新进入冷却")
        cb.recordSuccess()
        check(!cb.shouldSkip(now: t0.addingTimeInterval(60)) && cb.consecutiveFailures == 0, "请求成功后恢复正常并清零计数")
    }

    static func main() throws {
        shortSentenceTests()
        identifierTests()
        let echo = words.joined(separator: "，")
        check(HotwordEcho.resolve(echo, words: words, retry: false) == .reread, "带空格和连字符的完整热词表需要重认")
        check(HotwordEcho.runs(echo, words: words).first?.count == words.count, "Claude Code 和 develop-ui 不拆开")
        check(HotwordEcho.resolve("前面真说的话" + echo + "。后面还有话", words: words, retry: false) == .reread, "正文紧贴热词串也重认，不直接删掉可疑部分")
        check(HotwordEcho.resolve("Agent、Liveware、Agent", words: words, retry: false) == .reread, "重复热词串")
        for blank in ["", " \n\t", "。……！"] {
            check(HotwordEcho.resolve(blank, words: words, retry: true) == .reject, "重认空白或只有标点时不恢复原结果")
        }
        check(HotwordEcho.resolve(echo, words: words, retry: true) == .reject, "重认仍抄表时不输出、不循环重认")
        for normal in ["我接入了一个 Cloud Code Agent。", "ClawChat 和 ClawNest 的连接很好。", "ClawChat、ClawNest、Liveware 这三个", "ClawChats、ClawNest、Livewares、NewBases、Agentic", "Agent、Liveware、别的事情、Agent", "第一个是 ClawChat，第二个是 Claude Code。"] {
            check(HotwordEcho.resolve(normal, words: words, retry: false) == .accept(normal), "正常提词不触发重认：\(normal)")
            check(HotwordEcho.resolve(normal, words: words, retry: true) == .accept(normal), "无热词重认的正常正文保留：\(normal)")
        }
        check(HotwordEcho.resolve("ClawChat、Claude Code", words: words, retry: true) == .accept("ClawChat、Claude Code"), "重认确认的两个正常名字不吞掉")
        check(HotwordEcho.resolve("正常正文", words: [], retry: false) == .accept("正常正文"), "空热词表")
        check(HotwordEcho.resolve("Agent", words: ["Agent", "agent"], retry: false) == .accept("Agent"), "大小写重复不把一个名字当热词表")

        let positives = [
            ("这个种植园叫可可雨，岛屿的雨。", "这个种植园叫可可屿，岛屿的屿。"),
            ("这个名字叫可可雨，岛屿的屿。", "这个名字叫可可屿，岛屿的屿。"),
            ("名字是李宇，宇宙的雨。", "名字是李宇，宇宙的宇。"),
            ("他名叫李雨，宇宙的雨。", "他名叫李宇，宇宙的宇。"),
        ]
        for (raw, expected) in positives {
            check(Spelling.apply(raw).text == expected, "按句内释字纠正：\(raw)")
            check(Spelling.apply(expected).text == expected, "正确释字再次处理不变")
        }
        let negatives = [
            "我姓章，弓长的章。", "我姓章，文章的章。", "这家店叫可可雨。", "岛屿的雨。",
            "这家店叫可可雨，岛屿的雨很大。", "夏日的雨很好看。", "这个名字叫小雨，下雨的雨。",
            "名字叫小宇，雨语的宇。", "他叫小王，国王的汪。", "叫小林，岛屿的雨。",
            "不要叫可可雨，岛屿的雨。", "这不是叫可可雨，岛屿的雨。", "比如这个名字叫可可雨，岛屿的雨。",
            "保留原文：名字叫可可雨，岛屿的雨。", "他说名字叫可可雨，岛屿的雨。",
            "他说：“名字叫可可雨，岛屿的雨。”", "`名字叫可可雨，岛屿的雨。`", "'名字叫可可雨，岛屿的雨。'",
            "叫小雨，岛屿的雨天。", "账号叫abc，岛屿的雨。", "叫可可雨，岛屿的雨。雨量是20毫米。",
        ]
        // 最后一条只允许改紧邻名字和释字，后句「雨量」保留。
        for raw in negatives.dropLast() {
            check(Spelling.apply(raw).text == raw, "正常、歧义、引述、否定内容不改：\(raw)")
        }
        check(Spelling.apply(negatives.last!).text == "叫可可屿，岛屿的屿。雨量是20毫米。", "不全局替换同音字、数字不变")
        check(Spelling.apply(positives[0].0, hotwords: ["可可雨"]).text == positives[0].0, "既有热词优先，不改热词写法")
        check(Spelling.apply("这家叫可可雨，岛屿的雨。那家叫小雨，宇宙的雨。").text == "这家叫可可屿，岛屿的屿。那家叫小宇，宇宙的宇。", "各次释字只改各自紧邻名字")
        check(Spelling.apply("“这家叫可可雨，岛屿的雨。”另一家叫可可雨，岛屿的雨。").text == "“这家叫可可雨，岛屿的雨。”另一家叫可可屿，岛屿的屿。", "引述结束后恢复正常释字")
        let prepared = Polish.prepare(positives[0].0, clean: .mid, hotwords: words)
        check(prepared.text == positives[0].1, "润色生产入口使用本机释字纠错")
        check(Polish.prepare(positives[0].0, clean: .off, hotwords: words).text == positives[0].0, "去口误关闭时不纠字")
        check(Polish.prepare("我找的这这个种植园叫可可雨，岛屿的雨。", clean: .mid, hotwords: words).text == "我找的这个种植园叫可可屿，岛屿的屿。", "重说和释字同时修正，保留完整的这个")
        check(Polish.problem(raw: prepared.text, out: prepared.text, clean: .mid, hotwords: words, preserving: prepared.preserved) == nil, "修好的文字通过原有防改字检查")
        check(Polish.problem(raw: prepared.text, out: positives[0].0, clean: .mid, hotwords: words, preserving: prepared.preserved) != nil, "模型改回错字时退回修好的文字")
        check(Polish.problem(raw: prepared.text, out: "这个种植园叫可可屿。", clean: .mid, hotwords: words, preserving: prepared.preserved) != nil, "模型不能删掉释字依据")
        check(Polish.problem(raw: "请明天给小李转20元。", out: "请明天给小王转30元。", clean: .mid, hotwords: []) != nil, "不能借释字功能任意改人名数字")

        for (raw, expected) in [
            ("这这个种植园不错。", "这个种植园不错。"),
            ("我找的这这个种植园。", "我找的这个种植园。"),
            ("那那个方案更好。", "那个方案更好。"),
            ("这这这个方案和那那个方案。", "这个方案和那个方案。"),
        ] {
            check(DeterminerRestart.apply(raw).text == expected, "只收紧邻指示词结巴")
            for clean in [Polish.Level.mid, .strong] {
                let p = Polish.prepare(raw, clean: clean, hotwords: words)
                check(p.text == expected, "生产预处理保留量词")
                check(Polish.problem(raw: p.text, out: p.text.replacingOccurrences(of: "这个", with: "这").replacingOccurrences(of: "那个", with: "那"), clean: clean, hotwords: words, preserving: p.preserved) != nil, "模型再吞量词必须退回")
            }
            check(Polish.prepare(raw, clean: .off, hotwords: words).text == raw, "关闭去口误时不动结巴")
        }
        for normal in [
            "这个个人项目很好。", "每个个体都要照顾到。", "这个这个月才能完成。", "研究研究。", "那那不能直接安装吗？",
            "这，这是个项目。", "这，这个方案。", "这个那个都可以。", "这这种表达先保留。",
            "「这这个」被删成「这」是不对的。", "他说：“这这个方案。”", "'这这个'", "`那那个`",
            "这个字符串是这这个。", "比如这这个方案。", "不要把这这个删成这。", "这这个这个词。",
            "/tmp/这这个/file", "https://example.com/那那个", "id这这个value", "x_那那个",
        ] {
            check(DeterminerRestart.apply(normal).text == normal, "正常、引述和技术文本不动：\(normal)")
        }
        check(DeterminerRestart.apply("这这个方案。那那个方案。", hotwords: ["这这个"]).text == "这这个方案。那个方案。", "只保护重叠热词，不影响另一处结巴")
        let repeated = Polish.prepare("这个方案和这这个种植园都要保留。", clean: .mid, hotwords: words)
        check(Polish.problem(raw: repeated.text, out: "这个方案和这种植园都要保留。", clean: .mid, hotwords: words, preserving: repeated.preserved) != nil, "另一处这个不能掩盖此处量词被删")

        for (raw, bad) in [
            ("我们分为控制台和控制台外。控制台外的话，我们统一风格。", "我们分为控制台和控制台外的话，我们统一风格。"),
            ("讨论并解决问题二。问题二是多模态能力。", "讨论并解决问题。二是多模态能力。"),
            ("什么时候用到这个功能？这个功能需要用户操作吗？", "什么时候用到这个功能？需要用户操作吗？"),
            ("保留当前预估；当前预估决定运行速度。", "保留当前预估决定运行速度。"),
            ("打开设置页面。\n设置页面需要检查。", "打开设置页面需要检查。"),
            ("打开设置页面\r\n设置页面需要检查。", "打开设置页面需要检查。"),
            ("我们保留这个功能？！这个功能很重要。", "我们保留这个功能？！很重要。"),
        ] {
            check(Polish.dropRestarts(raw).0 == raw, "本机不跨完整句边界删重说")
            for clean in [Polish.Level.off, .mid, .strong] {
                let p = Polish.prepare(raw, clean: clean, hotwords: words)
                check(p.text == raw, "生产入口保留两句各自内容")
                check(Polish.problem(raw: p.text, out: bad, clean: clean, hotwords: words, preserving: p.preserved) != nil, "模型也不能合掉跨句重复")
                check(Polish.problem(raw: p.text, out: p.text, clean: clean, hotwords: words, preserving: p.preserved) == nil, "两句原样保留能过检查")
            }
        }
        for (raw, expected) in [
            ("新的设新的设计规范。", "新的设计规范。"),
            ("发到测试，发到测试服务器。", "发到测试服务器。"),
            ("发到测试 嗯 发到测试服务器。", "发到测试服务器。"),
        ] { check(Polish.dropRestarts(raw).0 == expected, "同一句内的半句重启继续允许") }
        let withClaude = words + ["Claude"]
        for normal in ["Claw", "Cloud", "Claw 项目与 Cloud 服务是两回事。", "ClawChat 和 Claude Code 正常。", "Use Cloud storage for the Claw project."] {
            check(Hotfix.apply(normal, withClaude) == normal, "Claude 热词不触发 Claw/Cloud 读音替换")
            check(Replace.apply(normal, []).text == normal, "不添加 Claw/Cloud 强制替换")
            check(Polish.prepare(normal, clean: .mid, hotwords: withClaude).text == normal, "本机预处理保留正常英文词")
            check(Polish.problem(raw: normal, out: normal, clean: .mid, hotwords: withClaude) == nil, "保留正常英文词通过检查")
        }
        let cloud = "我们把这个项目部署在 Cloud 服务上面，接下来要检查配置、日志、权限和网络连接，确认每一个入口都可以正常使用。"
        check(Polish.problem(raw: cloud, out: cloud.replacingOccurrences(of: "Cloud", with: "Claude"), clean: .mid, hotwords: withClaude) != nil, "长句允许补字也不能把 Cloud 换成 Claude")
        check(Polish.problem(raw: "Claw 项目和 Claw 工具都要保留。", out: "Claw 项目和工具都要保留。", clean: .strong, hotwords: withClaude) != nil, "另一处 Claw 不能掩盖这一次被删")

        let baseMsgs = Polish.messages("看看 AppController 的问题", clean: .mid, format: .mid, hotwords: words)
        let codeMsgs = Polish.messages("看看 AppController 的问题", clean: .mid, format: .mid, hotwords: words, sceneHint: InputContext.Scene.code.polishHint)
        check(Array(baseMsgs.dropLast()) == Array(codeMsgs.dropLast()), "场景提示不改动 system 和 few-shot 前缀，保持 cache_prompt 命中")
        check(codeMsgs.last?["content"]?.contains("<场景>") == true, "场景提示放在最后一条 user 消息中")
        check(Polish.tidy("<场景>代码</场景>\n<原文>看看 AppController</原文>", raw: "看看 AppController") == "看看 AppController", "tidy 清理模型可能回显的场景标签")
        let merged = Polish.mergedHotwords(["ClawChat"], dynamicTerms: ["AppController", "UnusedSymbol"], in: "帮我改一下 AppController。")
        check(merged == ["ClawChat", "AppController"], "只将实际出现在原文中的屏幕动态词纳入润色保护词表")

        if let path = CommandLine.arguments.dropFirst().first {
            let data = try Data(contentsOf: URL(fileURLWithPath: path))
            let rows = try JSONSerialization.jsonObject(with: data) as! [[String: Any]]
            var fixed = 0, reread = 0, rejected = 0
            for (i, row) in rows.enumerated() {
                let text = row["text"] as! String
                let kind = row["kind"] as! String
                if kind == "prepare" {
                    check(Polish.prepare(text, clean: .mid, hotwords: words).text == row["expected"] as! String, "历史完整预处理样本 \(i)")
                } else if kind == "restart" {
                    check(DeterminerRestart.apply(text, hotwords: words).text == row["expected"] as! String, "历史指示词结巴样本 \(i)")
                } else if kind == "restart_model" {
                    let p = Polish.prepare(text, clean: .mid, hotwords: words)
                    let out = row["out"] as! String
                    let problem = Polish.problem(raw: p.text, out: out, clean: .mid, hotwords: words, preserving: p.preserved)
                    check((problem == nil) == (row["expected"] as! String == "accept"), "历史模型输出检查 \(i)")
                } else if kind == "spelling" {
                    let result = Spelling.apply(text, hotwords: words)
                    let expected = row["expected"] as! String
                    check(result.text == expected, "历史释字样本 \(i)")
                    if result.text != text { fixed += 1 }
                } else {
                    let decision = HotwordEcho.resolve(text, words: words, retry: kind == "retry")
                    switch row["expected"] as! String {
                    case "reread": check(decision == .reread, "历史热词串 \(i)"); reread += 1
                    case "reject": check(decision == .reject, "历史重认空白 \(i)"); rejected += 1
                    default: check(decision == .accept(text.trimmingCharacters(in: .whitespacesAndNewlines)), "历史正常正文 \(i)")
                    }
                }
            }
            print("History: \(rows.count) rows; spelling fixed \(fixed), reread \(reread), rejected \(rejected)")
        }
        print("Transcript: \(passed) passed, \(failed) failed")
        if failed > 0 { exit(1) }
    }
}
