// 从 client-mac 目录编译 Sources（不含 main.swift）和本文件。只用合成文本，不连接服务。
import Foundation

@main enum PolishFidelityTests {
    static var passed = 0, failed = 0

    static func expect(_ ok: Bool, _ detail: String) {
        if ok { passed += 1 }
        else { failed += 1; print("FAIL \(detail)") }
    }

    static func main() {
        func check(_ input: String, _ output: String, _ accept: Bool, _ clean: Polish.Level = .mid,
                   hot: [String] = [], protected: [String] = []) {
            let reason = Polish.problem(raw: input, out: output, clean: clean, hotwords: hot, preserving: protected)
            expect((reason == nil) == accept, "\(input) → \(output) \(reason ?? "误放行")")
        }

        // 正确值、旧值、缺条件、编造值和关闭清理分别验证。
        for (old, new, wrong) in [
            ("15秒", "50秒", "60秒"), ("80毫秒", "200毫秒", "200秒"),
            ("15个", "50个", "50次"), ("19.05元", "19.50元", "19.5元"),
            ("-3.5度", "+3.5度", "3.5度"), ("AB-103", "AB-130", "AB-310"),
            ("v1.2.3", "v1.3.2", "v1.2"), ("P0", "P2", "P1"),
            ("007", "070", "70"), ("0.10%", "0.15%", "0.15"),
            ("周三上午", "周五下午", "周五上午"), ("128", "256", "257")
        ] {
            let raw = "目标是\(old)，嗯，不对，是\(new)，重试次数不变。"
            check(raw, "目标是\(new)，重试次数不变。", true)
            check(raw, "目标是\(old)，重试次数不变。", false)
            check(raw, "目标是\(wrong)，重试次数不变。", false)
            check(raw, "目标是\(new)。", false)
            check(raw, "目标是\(new)，重试次数不变。", false, .off)
        }
        check("订单编号是 AB-103，呃，不对，是 AB-130，金额是 103 元。", "订单编号是 AB-130，金额是 103 元。", true)
        check("订单编号是 AB-103，呃，不对，是 AB-130，金额是 103 元。", "订单编号是 AB-130，金额是 130 元。", false)
        check("超时是15秒不对是50秒", "超时是50秒。", true)
        check("不是周三，是周四。", "周四。", true)
        check("不是周三，也不是周四。", "周四。", false)
        check("数量从15个改到50个。", "数量从50个。", false)
        check("时间设成15秒，不对，是50秒，重试三次。", "时间设成50秒，重试三次。", true, .strong)
        check("给小林发一份，不对，给小周发一份，抄送小王。", "给小周发一份，抄送小王。", true)
        check("发给小林，不对，发给小周，抄送小王。", "发给小周。", false)
        check("先备份，发给小林，不对，发给小周。", "发给小周。", false)
        check("先备份，发给小林，不对，发给小周。", "先备份，发给小周。", true)
        check("先发邮件，再开会。不对，先开会，再发邮件。", "先开会，再发邮件。", true)
        check("明天上午十点见，不对，十一点见。", "明天上午十一点见。", true)
        check("先把 /a 移走，不对，移走 /b。", "先把 /b 移走。", true)
        check("把 /tmp/build 删掉。不是，删 /tmp/build-old。", "把 /tmp/build-old 删掉。", true)
        check("把 /tmp/build 删掉。不是，移动 /tmp/build-old。", "把 /tmp/build-old 删掉。", false)
        check("把 /a 删掉，不对，删 /b，先备份。", "把 /b 删掉。", false)
        check("用 P0，不对，是 P1。", "用 P1。", false, hot: ["P0"])
        check("用 P0，不对，是 P1。", "用 P1。", false, protected: ["P0"])
        check("用 Cloud，不对，是 River。", "用 River。", false)
        check("用 P0，不对，是 P1，不对，是 P2。", "用 P2。", false)
        check("密码不对，请检查。", "密码对，请检查。", false)
        check("A 不对 B 开放。", "B 开放。", false)
        check("温度是负三度，注意安全。", "温度是三度，注意安全。", false)
        check("不要不要提交。", "不要提交。", true)
        check("不能不能推送。", "不能推送。", true)
        check("先不要提交，也不要推送。", "先不要提交，也推送。", false)
        check("我没说要删除原文件。我说的是不要删除原文件。", "我没说要删除原文件。", false)
        check("给他们开放写权限，呃，不对，只开放读权限。", "给他们开放读权限。", false)
        check("至少保留一周，最多保留两周。", "保留一周，最多保留两周。", false)
        for word in ["不", "不能", "不要", "没", "没有", "禁止", "别", "无需", "只", "仅", "除非", "才", "至少", "最多", "必须"] {
            check("请确认\(word)开放预览。", "请确认开放预览。", false)
            check("嗯，请确认\(word)开放预览。", "请确认\(word)开放预览。", true)
        }
        for (a, b) in [
            ("15%", "15"), ("-3.5", "3.5"), ("1.00", "100"), ("0.05", "005"),
            ("007", "07"), ("30秒", "30"), ("2小时", "2时"), ("50万元", "50元"),
            ("50万元", "50万"), ("/项目/缓存", "/项目/存"), ("/中文/文件", "/中文文件"),
            ("./src/a-b.ts", "./src/ab.ts"), ("../build", "./build"), ("/foo/bar", "/foobar"),
            ("git status --short", "git status short"), ("git diff --stat", "git diff -stat"),
            ("API_BASE_URL", "APIBASEURL"), ("feature/Alpha", "feature/alpha"),
            (#"C:\Temp\A"#, #"C:\TempA"#), ("192.168.1.10", "192.168.110"),
            ("0.0.0.0:8080", "0.0.0.08080"), ("v1.2.3", "v1.23")
        ] {
            check("请保留 \(a) 这个值。", "请保留 \(b) 这个值。", false)
            check("呃，请保留 \(a) 这个值。", "请保留 \(a) 这个值。", true)
        }
        for (l, r) in [("“","”"), ("「","」"), ("『","』"), ("《","》"), ("‘","’"), ("\"","\""), ("'","'"), ("`","`")] {
            let q = "\(l)周三，不对，周四\(r)"
            check("他说\(q)，请记下来。", "他说\(l)周四\(r)，请记下来。", false)
            check("嗯，标题是\(q)。", "标题是\(q)。", true)
        }
        check("比如我说不要提交，不对，提交吧，这句话怎么识别？", "比如我说提交吧，这句话怎么识别？", false)
        check("他说的原话是“先发邮件”。请逐字记录。", "他说的原话是“先发邮件”。", false)
        check("这次是2天，做了15个测试。", "这次是两天，做了十五个测试。", true)
        let verbatim = "请逐字记录：“请检查请检查配置”。"
        expect(Polish.prepare(verbatim, clean: .mid, hotwords: []).text == verbatim, "本机预处理保护引文")
        expect(Polish.prepare("请检查请检查配置。", clean: .mid, hotwords: []).text == "请检查配置。", "普通重说仍清理")
        expect(!Polish.acceptsReferenced(raw: "设成15秒，不对，是50秒。", out: "设成50秒。",
                                          previous: "之前是50秒。", clean: .mid, hotwords: [], preserving: []), "前句参考不放宽")
        print("PolishFidelity: \(passed) passed, \(failed) failed, 0 skipped")
        if failed > 0 { exit(1) }
    }
}
