// swiftc -swift-version 5 $(rg --files Sources -g '*.swift' | rg -v '/main.swift$') Tests/InputContextTests.swift -o /tmp/nbime-context-tests
import Foundation

@main enum InputContextTests {
    static var passed = 0, failed = 0
    static func check(_ value: @autoclosure () -> Bool, _ name: String) {
        if value() { passed += 1 } else { failed += 1; print("FAIL: \(name)") }
    }

    static func main() {
        check(InputContext.classify(bundleID: "com.apple.dt.Xcode", appName: "Xcode") == .code, "Xcode 识别为代码场景")
        check(InputContext.classify(bundleID: "com.todesktop.230313mzl4w4u92", appName: "Cursor") == .code, "Cursor 识别为代码场景")
        check(InputContext.classify(bundleID: "com.tencent.xinWeChat", appName: "微信") == .chat, "微信识别为聊天场景")
        check(InputContext.classify(bundleID: "com.tinyspeck.slackmacgap", appName: "Slack") == .chat, "Slack 识别为聊天场景")
        check(InputContext.classify(bundleID: "com.apple.mail", appName: "邮件") == .doc, "邮件识别为文档场景")
        check(InputContext.classify(bundleID: "com.google.Chrome", appName: "Google Chrome") == .general, "浏览器归为通用场景")

        let terms = InputContext.extractTerms(
            windowTitle: "AppController.swift — voice-input",
            textBeforeCaret: "我们把 llama-server 升级到 ngram-mod，再检查 P0 和 https://example.com/a7f0b0d12 的 VAD",
            selectedText: "DictationPreview"
        )
        check(terms.first == "DictationPreview", "选中文本中的技术标识符优先级最高")
        check(terms.contains("VAD") && terms.contains("P0") && terms.contains("ngram-mod") && terms.contains("llama-server"),
              "光标前文中的缩写、版本号与连字符术语全部提取")
        check(terms.contains("AppController") && terms.contains("AppController.swift"),
              "窗口标题中的源码文件名与类名都被提取")
        check(!terms.contains(where: { $0.contains("example.com") || $0.contains("a7f0b0d12") }),
              "自动过滤 URL 与纯十六进制哈希")

        let ctx = InputContext(
            appName: "Cursor", bundleID: "com.todesktop.230313mzl4w4u92",
            windowTitle: "AdaptiveTail.swift", textBeforeCaret: "测试 DirectML 和 ClawChat",
            selectedText: ""
        )
        let merged = InputContext.selectASRHotwords(userHotwords: ["ClawChat", "Liveware"], context: ctx)
        check(merged.prefix(2) == ["ClawChat", "Liveware"], "用户热词未超上限时原顺序保留")
        check(merged.contains("DirectML") && merged.contains("AdaptiveTail"), "动态追加屏幕上下文术语")
        check(merged.filter { $0.lowercased() == "clawchat" }.count == 1, "已存在的用户热词不重复追加")

        let largeUser = (1...50).map { "Term\($0)" } + ["SpecialHit"]
        let hitCtx = InputContext(appName: "Cursor", bundleID: "com.microsoft.VSCode",
                                  windowTitle: "SpecialHit", textBeforeCaret: "", selectedText: "")
        let capped = InputContext.selectASRHotwords(userHotwords: largeUser, context: hitCtx, maxUserWords: 10)
        check(capped.first == "SpecialHit", "大词表超上限时，命中当前上下文的用户热词优先保留")
        check(capped.count == 10, "命中词已去重且用户热词不超过上限")

        let task = InputContext(appName: "Cursor", bundleID: "", windowTitle: "Term10",
                                textBeforeCaret: "启动 Claude Code", selectedText: "Codex", dynamicTerms: [])
        let ranked = InputContext.selectASRHotwords(
            userHotwords: ["Term1", "Term10", "Claude Code", "Codex"], context: task, maxUserWords: 3)
        check(ranked == ["Codex", "Claude Code", "Term10"], "词表超限按选区、光标前文、标题优先，英文同前缀不误召回")
        let pair = ["Claude Code", "ClawChat"]
        check(InputContext.selectASRHotwords(userHotwords: pair, context: ctx).prefix(2) == pair[...],
              "词表未超限时保持用户为易混词设定的相对顺序")
        let remote = InputContext(appName: "RustDesk", bundleID: "", windowTitle: "Term10")
        check(InputContext.selectASRHotwords(userHotwords: ["Term1", "Term10"], context: remote, maxUserWords: 1) == ["Term1"],
              "远程桌面标题不改变用户词库优先级")

        // 远程桌面（RustDesk）窗口标题不提取为动态热词，避免把主机名、域名塞进热词表诱发抄表
        let rustdesk = InputContext(
            appName: "RustDesk", bundleID: "com.carriez.rustdesk",
            windowTitle: "remote.example.com - desktop-ab12cd3 - Remote Desktop - RustDesk",
            textBeforeCaret: "", selectedText: ""
        )
        check(rustdesk.dynamicTerms.isEmpty, "RustDesk 远程桌面窗口标题不产生动态热词（实际 \(rustdesk.dynamicTerms)）")
        check(InputContext.isRemoteDesktop(bundleID: "com.carriez.rustdesk", appName: "RustDesk"), "识别 RustDesk 为远程桌面")
        check(!InputContext.isRemoteDesktop(bundleID: "com.google.antigravity", appName: "Antigravity"), "正常开发工具不误判为远程桌面")

        // 过滤 SSH 公钥、邮箱、域名、主机名、高熵随机串和省略号截断片段
        let noisyTerms = InputContext.extractTerms(
            windowTitle: "demo-proj… — remote.example.com",
            textBeforeCaret: "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIDummyTestKeyPayload012345/abCD+efGH0123456789+ZzAa alice.smith@example.com desktop-ab12cd3 xy98Z0a ClawChat",
            selectedText: ""
        )
        check(noisyTerms == ["ClawChat"], "SSH 公钥、邮箱、域名、主机名、随机串与截断片段均被过滤，仅保留合法术语（实际 \(noisyTerms)）")

        let keepTech = InputContext.extractTerms(
            windowTitle: "config.json — Qwen3.5",
            textBeforeCaret: "我们升级了 SwiftUI、GPT-4o、Base64 和 v1.2.3",
            selectedText: ""
        )
        check(keepTech.contains("SwiftUI") && keepTech.contains("GPT-4o") && keepTech.contains("Base64") && keepTech.contains("config.json"),
              "正常代码文件名、驼峰词、短型号与技术术语继续保留（实际 \(keepTech)）")

        print("InputContext: \(passed) passed, \(failed) failed")
        if failed > 0 { exit(1) }
    }
}
