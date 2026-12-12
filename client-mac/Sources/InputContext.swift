// 屏幕与光标上下文：按住热键时在后台轻量采集应用类别、窗口标题、光标前文和选中文本（密码框一律跳过），
// 提取当前屏幕里的技术标识和专名用于动态热词召回与润色场景适配。
import Cocoa

struct InputContext: Equatable {
    enum Scene: String, Equatable {
        case code
        case chat
        case doc
        case general

        var polishHint: String? {
            switch self {
            case .code: return "当前在代码或开发工具中，保留英文技术词、文件名和代码标识原样。"
            case .chat: return "当前在聊天软件中，保持自然简洁的口语标点。"
            case .doc: return "当前在文档或邮件中，使用规范书面标点与分段。"
            case .general: return nil
            }
        }
    }

    let appName: String
    let bundleID: String
    let scene: Scene
    let windowTitle: String
    let textBeforeCaret: String
    let selectedText: String
    let dynamicTerms: [String]

    static let empty = InputContext(appName: "", bundleID: "", scene: .general,
                                    windowTitle: "", textBeforeCaret: "", selectedText: "", dynamicTerms: [])

    static let maxSnippetLength = 160
    static let maxDynamicTerms = 8
    static let maxASRUserHotwords = 40

    private static let queue = DispatchQueue(label: "NBIME.context", qos: .userInitiated)
    private static let tokenPattern = try! NSRegularExpression(
        pattern: #"[A-Za-z][A-Za-z0-9_.-]{1,31}"#
    )
    private static let pureHex = try! NSRegularExpression(pattern: #"^[0-9a-fA-F]{7,}$"#)
    private static let emailPattern = try! NSRegularExpression(pattern: #"[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}"#)
    private static let sshKeyPattern = try! NSRegularExpression(
        pattern: #"\b(?:ssh-(?:rsa|ed25519|dss)|ecdsa-sha2-nistp(?:256|384|521)|sk-ssh-ed25519@openssh\.com)\s+[A-Za-z0-9+/=_-]{12,}\b"#
    )
    private static let secretBlobPattern = try! NSRegularExpression(pattern: #"(?<![A-Za-z0-9_.-])[A-Za-z0-9+/=_-]{16,}(?![A-Za-z0-9_.-])"#)
    private static let hostnamePattern = try! NSRegularExpression(pattern: #"^(?i)(?:desktop|laptop|win|macbook|iphone|ipad)-[a-z0-9]{4,}$"#)
    private static let domainTLDs: Set<String> = [
        "com", "net", "org", "io", "cn", "ai", "dev", "app", "local", "lan", "internal", "edu", "gov", "co", "me", "tv", "xyz",
    ]
    private static let codeExtensions: Set<String> = [
        "swift", "py", "ts", "tsx", "js", "jsx", "go", "rs", "md", "json", "yaml", "yml",
        "toml", "ps1", "sh", "zsh", "cpp", "cc", "mm", "h", "hpp", "kt", "java", "rb", "sql", "html", "css",
    ]
    private static let stopWords: Set<String> = [
        "ok", "or", "in", "on", "to", "of", "is", "it", "at", "by", "as", "an", "if", "no", "so", "up", "us",
        "am", "pm", "my", "we", "he", "do", "go", "me", "be", "the", "and", "for", "not", "you", "all", "can",
        "had", "her", "was", "one", "our", "out", "are", "but", "use", "get", "set", "new", "old", "now", "add",
        "run", "fix", "end", "err", "log", "tmp", "src", "app", "doc", "bin", "lib", "var", "let", "def", "int",
        "str", "http", "https", "www", "com", "org", "net", "localhost", "true", "false", "null", "none", "nil",
        "untitled", "document", "window", "chrome", "safari", "finder", "google", "search",
        "voice", "input", "output", "optimization", "settings", "project", "folder", "editor", "browser",
        "update", "review", "report", "design", "system", "general", "history", "about", "files", "workspace",
        "readme", "notes", "draft", "remote", "desktop", "rustdesk",
    ]

    init(appName: String, bundleID: String, scene: Scene? = nil,
         windowTitle: String = "", textBeforeCaret: String = "", selectedText: String = "",
         dynamicTerms: [String]? = nil) {
        self.appName = appName
        self.bundleID = bundleID
        self.scene = scene ?? Self.classify(bundleID: bundleID, appName: appName)
        self.windowTitle = windowTitle
        self.textBeforeCaret = textBeforeCaret
        self.selectedText = selectedText
        let effectiveTitle = Self.isRemoteDesktop(bundleID: bundleID, appName: appName) ? "" : windowTitle
        self.dynamicTerms = dynamicTerms ?? Self.extractTerms(
            windowTitle: effectiveTitle,
            textBeforeCaret: textBeforeCaret,
            selectedText: selectedText,
            limit: Self.maxDynamicTerms
        )
    }

    /// 远程桌面客户端（如 RustDesk）的本机窗口标题通常是远端主机名与软件名，不是用户正在输入的内容。
    static func isRemoteDesktop(bundleID: String, appName: String) -> Bool {
        let id = bundleID.lowercased()
        let name = appName.lowercased()
        let remoteIDs = [
            "com.carriez.rustdesk", "com.apple.screensharing", "com.microsoft.rdc.",
            "com.realvnc.", "com.teamviewer.", "com.philandro.anydesk", "tv.parsec.",
            "com.oray.sunlogin", "com.youqu.todesk",
        ]
        if remoteIDs.contains(where: { id.hasPrefix($0) }) { return true }
        return ["rustdesk", "remote desktop", "screen sharing", "vnc", "teamviewer", "anydesk", "todesk", "向日葵"]
            .contains(where: { name.contains($0) })
    }

    static func classify(bundleID: String, appName: String) -> Scene {
        let id = bundleID.lowercased()
        let name = appName.lowercased()
        let codeIDs = [
            "com.apple.dt.xcode", "com.microsoft.vscode", "com.todesktop.230313mzl4w4u92",
            "com.exafunction.windsurf", "com.googlecode.iterm2", "com.apple.terminal",
            "dev.warp.warp-stable", "com.mitchellh.ghostty", "com.github.wez.wezterm",
            "org.alacritty", "dev.zed.zed", "com.jetbrains.", "com.anthropic.claudefordesktop",
            "com.openai.codex", "com.google.antigravity",
        ]
        if codeIDs.contains(where: { id.hasPrefix($0) }) ||
            ["xcode", "cursor", "visual studio code", "windsurf", "terminal", "iterm", "ghostty", "warp", "zed", "antigravity", "claude", "codex"].contains(where: { name.contains($0) }) {
            return .code
        }
        let chatIDs = [
            "com.tencent.xinwechat", "com.tinyspeck.slackmacgap", "com.hnc.discord",
            "ru.keepcoder.telegram", "com.electron.lark", "com.alibaba.dingtalkmac",
            "com.apple.mobilesms", "net.whatsapp.whatsapp", "com.tencent.qq", "io.clawling.",
        ]
        if chatIDs.contains(where: { id.hasPrefix($0) }) ||
            ["wechat", "微信", "slack", "discord", "telegram", "飞书", "lark", "钉钉", "信息", "messages", "clawchat", "whatsapp"].contains(where: { name.contains($0) }) {
            return .chat
        }
        let docIDs = [
            "com.apple.mail", "com.apple.notes", "notion.id", "md.obsidian",
            "com.apple.iwork.pages", "com.microsoft.word", "net.shinyfrog.bear",
            "com.lukilabs.lukiapp", "abnerworks.typora", "com.linear",
        ]
        if docIDs.contains(where: { id.hasPrefix($0) }) ||
            ["mail", "邮件", "notes", "备忘录", "notion", "obsidian", "pages", "word", "typora", "linear"].contains(where: { name.contains($0) }) {
            return .doc
        }
        return .general
    }

    /// 从选中文本、光标前文、窗口标题中提取有辨识度的英文/技术标识符（过滤 URL、长哈希与常见停用词）。
    static func extractTerms(windowTitle: String, textBeforeCaret: String, selectedText: String,
                             limit: Int = maxDynamicTerms) -> [String] {
        guard limit > 0 else { return [] }
        // 越贴近当前注意力的文本优先级越高：选中文本 → 光标紧邻前文（逆序）→ 窗口标题
        let sources: [(String, Bool)] = [
            (selectedText, false),
            (textBeforeCaret, true),
            (windowTitle, false),
        ]
        var seen = Set<String>()
        var result: [String] = []
        for (source, reverse) in sources {
            let cleaned = stripNoise(source)
            let ns = cleaned as NSString
            let matches = tokenPattern.matches(in: cleaned, range: NSRange(location: 0, length: ns.length))
            let ordered = reverse ? Array(matches.reversed()) : matches
            for match in ordered {
                if isTruncatedByEllipsis(match.range, in: ns) { continue }
                let raw = ns.substring(with: match.range)
                    .trimmingCharacters(in: CharacterSet(charactersIn: ".-_"))
                guard !raw.isEmpty else { continue }
                for candidate in expandCandidate(raw) {
                    guard isUsefulTerm(candidate) else { continue }
                    let key = candidate.lowercased()
                    if seen.insert(key).inserted {
                        result.append(candidate)
                        if result.count >= limit { return result }
                    }
                }
            }
        }
        return result
    }

    /// 构造本次发给 ASR 的热词列表：
    /// 词表较短时保留全部用户热词并追加屏幕动态词；词表超过上限时优先保留命中当前屏幕上下文的热词，抑制热词表回声。
    static func selectASRHotwords(userHotwords: [String], context: InputContext,
                                  maxUserWords: Int = maxASRUserHotwords) -> [String] {
        let limit = max(0, maxUserWords)
        var selectedUser = Array(userHotwords.prefix(limit))
        if limit > 0, userHotwords.count > limit {
            // 只有需要取舍时才调整顺序。远程桌面的窗口名不能参与加权。
            let remote = isRemoteDesktop(bundleID: context.bundleID, appName: context.appName)
            let snippets = [context.selectedText, context.textBeforeCaret,
                            remote ? "" : context.windowTitle, remote ? "" : context.appName]
                .map { stripNoise($0).lowercased() }
            // 匹配完整英文标识和多词专名，避免 Code 挤走 Codex、Term1 抢 Term10。
            func matches(_ word: String, _ snippet: String) -> Bool {
                guard !word.isEmpty else { return false }
                func joined(_ c: Character?) -> Bool {
                    guard let c else { return false }
                    return c.isASCII && (c.isLetter || c.isNumber || c == "_")
                }
                var rest = snippet[...]
                while let hit = rest.range(of: word) {
                    let left = snippet[..<hit.lowerBound].last
                    let right = snippet[hit.upperBound...].first
                    if !(joined(word.first) && joined(left)) && !(joined(word.last) && joined(right)) { return true }
                    rest = rest[hit.upperBound...]
                }
                return false
            }
            var groups = [[String]](repeating: [], count: snippets.count + 1)
            for term in userHotwords {
                let key = term.lowercased()
                let rank = snippets.firstIndex(where: { matches(key, $0) }) ?? snippets.count
                groups[rank].append(term)
            }
            selectedUser = Array(groups.joined().prefix(limit))
        }
        var seen = Set(selectedUser.map { $0.lowercased() })
        var combined = selectedUser
        for term in context.dynamicTerms {
            if seen.insert(term.lowercased()).inserted {
                combined.append(term)
            }
        }
        return combined
    }

    /// 异步采集前台应用的上下文，在 holdThreshold 窗口内完成，不阻塞热键主线程。
    static func captureAsync(app: NSRunningApplication?, focus: AXUIElement?,
                             completion: @escaping (InputContext) -> Void) {
        let appName = app?.localizedName ?? ""
        let bundleID = app?.bundleIdentifier ?? ""
        let pid = app?.processIdentifier ?? 0
        let scene = classify(bundleID: bundleID, appName: appName)
        queue.async {
            let title = pid > 0 ? readWindowTitle(pid: pid) : ""
            let (before, selected) = focus.map(readFieldSnippets) ?? ("", "")
            let ctx = InputContext(appName: appName, bundleID: bundleID, scene: scene,
                                   windowTitle: title, textBeforeCaret: before, selectedText: selected)
            DispatchQueue.main.async { completion(ctx) }
        }
    }

    // MARK: 内部辅助

    /// 过滤 URL、邮箱、SSH 公钥及高熵随机串／Base64 载荷，避免敏感凭证和噪声进入热词表与日志。
    private static func stripNoise(_ text: String) -> String {
        var out = text
        if out.contains("://") {
            out = out.replacingOccurrences(of: #"https?://\S+"#, with: " ", options: .regularExpression)
        }
        if out.contains("@") {
            let ns = out as NSString
            out = emailPattern.stringByReplacingMatches(in: out, range: NSRange(location: 0, length: ns.length), withTemplate: " ")
        }
        if out.contains("ssh-") || out.contains("ecdsa-") {
            let ns = out as NSString
            out = sshKeyPattern.stringByReplacingMatches(in: out, range: NSRange(location: 0, length: ns.length), withTemplate: " ")
        }
        let ns = out as NSString
        let blobs = secretBlobPattern.matches(in: out, range: NSRange(location: 0, length: ns.length))
        if !blobs.isEmpty {
            let mutable = NSMutableString(string: out)
            for match in blobs.reversed() {
                let piece = ns.substring(with: match.range)
                if looksLikeSecretBlob(piece) {
                    mutable.replaceCharacters(in: match.range, with: " ")
                }
            }
            out = mutable as String
        }
        return out
    }

    private static func looksLikeSecretBlob(_ piece: String) -> Bool {
        if piece.contains("+") || piece.contains("/") || piece.hasSuffix("=") {
            let hasLetter = piece.contains(where: \.isLetter)
            let hasDigit = piece.contains(where: \.isNumber)
            let hasUpper = piece.contains(where: \.isUppercase)
            let hasLower = piece.contains(where: \.isLowercase)
            if hasLetter && (hasDigit || (hasUpper && hasLower)) { return true }
        }
        let hasUpper = piece.contains(where: \.isUppercase)
        let hasLower = piece.contains(where: \.isLowercase)
        let hasDigit = piece.contains(where: \.isNumber)
        if hasUpper && hasLower && hasDigit {
            return true
        }
        return false
    }

    private static func isTruncatedByEllipsis(_ range: NSRange, in source: NSString) -> Bool {
        let end = NSMaxRange(range)
        guard end < source.length else { return false }
        let tail = source.substring(from: end)
        return tail.hasPrefix("…") || tail.hasPrefix("...")
    }

    private static func isDomainName(_ token: String) -> Bool {
        guard let dot = token.lastIndex(of: ".") else { return false }
        let ext = String(token[token.index(after: dot)...]).lowercased()
        guard !codeExtensions.contains(ext) else { return false }
        return domainTLDs.contains(ext)
    }

    private static func looksLikeRandomToken(_ token: String) -> Bool {
        guard !token.contains("."), !token.contains("-"), !token.contains("_") else { return false }
        let hasUpper = token.contains(where: \.isUppercase)
        let hasLower = token.contains(where: \.isLowercase)
        let hasDigit = token.contains(where: \.isNumber)
        guard hasUpper && hasLower && hasDigit else { return false }
        if token.count >= 10 { return true }
        // 统计大写／小写／数字三类字符之间的切换次数，区分正常短型号（如 Qwen3、Base64）与随机片段（如 uu98L0e）。
        func cls(_ c: Character) -> Int {
            if c.isNumber { return 2 }
            return c.isUppercase ? 1 : 0
        }
        var transitions = 0
        var prev: Int?
        for c in token {
            let cur = cls(c)
            if let prev, prev != cur { transitions += 1 }
            prev = cur
        }
        return transitions >= 3
    }

    private static func expandCandidate(_ token: String) -> [String] {
        if let dot = token.lastIndex(of: ".") {
            let stem = String(token[..<dot])
            let ext = String(token[token.index(after: dot)...]).lowercased()
            if codeExtensions.contains(ext), !stem.isEmpty {
                return [stem, token]
            }
        }
        return [token]
    }

    private static func isUsefulTerm(_ token: String) -> Bool {
        let count = token.count
        guard count >= 2, count <= 32 else { return false }
        let lower = token.lowercased()
        if stopWords.contains(lower) { return false }
        let fullRange = NSRange(location: 0, length: token.utf16.count)
        if pureHex.firstMatch(in: token, range: fullRange) != nil { return false }
        if hostnamePattern.firstMatch(in: token, range: fullRange) != nil { return false }
        if isDomainName(token) { return false }
        if looksLikeRandomToken(token) { return false }
        let hasUpper = token.contains(where: \.isUppercase)
        let hasLower = token.contains(where: \.isLowercase)
        let hasDigit = token.contains(where: \.isNumber)
        let hasPunct = token.contains(where: { $0 == "_" || $0 == "-" || $0 == "." })
        // 含数字+字母（P0、GPT-4o、Qwen3）、含分隔符（llama-server、AppController.swift）
        if hasDigit && (hasUpper || hasLower) { return true }
        if hasPunct { return true }
        // 驼峰/混写大小写（AppController、macOS、SwiftUI）
        if hasUpper && hasLower {
            let tail = token.dropFirst()
            if tail.contains(where: \.isUppercase) { return true }
            // 纯首字母大写普通词（如 "The", "Monday"）容易噪声多，只保留较长或专名风格词（>=5 字符）
            return count >= 5
        }
        // 全大写缩写（API、SSH、VAD、MLX）
        if hasUpper && !hasLower && count <= 8 { return true }
        return false
    }

    private static func readWindowTitle(pid: pid_t) -> String {
        let appEl = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(appEl, 0.08)
        var winRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(appEl, kAXFocusedWindowAttribute as CFString, &winRef) == .success,
              let winRef, CFGetTypeID(winRef) == AXUIElementGetTypeID() else { return "" }
        let win = winRef as! AXUIElement
        AXUIElementSetMessagingTimeout(win, 0.08)
        var titleRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(win, kAXTitleAttribute as CFString, &titleRef) == .success,
              let title = titleRef as? String else { return "" }
        return String(title.prefix(maxSnippetLength))
    }

    private static func readFieldSnippets(_ el: AXUIElement) -> (before: String, selected: String) {
        AXUIElementSetMessagingTimeout(el, 0.08)
        guard let current = EditWatcher.focused(), CFEqual(el, current), !EditWatcher.isSecure(el) else { return ("", "") }
        var selected = ""
        var selRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(el, kAXSelectedTextAttribute as CFString, &selRef) == .success,
           let s = selRef as? String {
            selected = String(s.trimmingCharacters(in: .whitespacesAndNewlines).prefix(maxSnippetLength))
        }
        var before = ""
        var countRef: CFTypeRef?
        // 超大文档（如整份源码编辑器）避免全量读取 kAXValueAttribute 卡住目标进程。
        let charCount = (AXUIElementCopyAttributeValue(el, kAXNumberOfCharactersAttribute as CFString, &countRef) == .success)
            ? (countRef as? NSNumber)?.intValue : nil
        if (charCount ?? 0) <= 20_000, let range = caretRange(el) {
            var valRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(el, kAXValueAttribute as CFString, &valRef) == .success,
               let val = valRef as? String {
                let ns = val as NSString
                let caret = min(range.location, ns.length)
                let start = max(0, caret - maxSnippetLength)
                if caret > start {
                    before = ns.substring(with: NSRange(location: start, length: caret - start))
                }
            }
        }
        return (before, selected)
    }

    private static func caretRange(_ el: AXUIElement) -> NSRange? {
        var r: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, kAXSelectedTextRangeAttribute as CFString, &r) == .success,
              let r, CFGetTypeID(r) == AXValueGetTypeID() else { return nil }
        var cf = CFRange()
        guard AXValueGetValue(r as! AXValue, .cfRange, &cf), cf.location >= 0, cf.length >= 0 else { return nil }
        return NSRange(location: cf.location, length: cf.length)
    }
}
