// swiftc -swift-version 5 Sources/Audio.swift Sources/RecordingEngine.swift Tests/RecorderTests.swift -o /tmp/nbime-recorder-tests
// 不访问真实麦克风或用户设置；运行生产 Recorder 的恢复和通知逻辑。
import AVFoundation
import Cocoa
import CoreAudio

enum Settings {
    struct Value { var micUID = ""; var sounds = false }
    static var current = Value()
}
enum Log { static func w(_ text: String) {} }

final class RecorderClock {
    var now: TimeInterval = 100
    private var jobs: [(TimeInterval, () -> Void)] = []
    func later(_ delay: TimeInterval, _ work: @escaping () -> Void) { jobs.append((now + delay, work)) }
    func advance(_ duration: TimeInterval) {
        let end = now + duration
        while let i = jobs.indices.min(by: { jobs[$0].0 < jobs[$1].0 }), jobs[i].0 <= end + 0.00001 {
            let job = jobs.remove(at: i); now = job.0; job.1()
        }
        now = end
    }
}
final class FakeRecordingEngine: RecordingEngine {
    var format = RecordingFormat(rate: 48000, channels: 1)
    var isRunning = false
    var notificationObject: AnyObject { self }
    var selected: AudioDeviceID?
    var startFailure = false
    var selectFailure = false
    var starts = 0
    var stops = 0
    var callback: (([Float]) -> Void)?
    func selectDevice(_ id: AudioDeviceID) throws {
        if selectFailure { throw NSError(domain: "test", code: 1) }
        selected = id
    }
    func start(mayOpen: () -> Bool, _ onSamples: @escaping ([Float]) -> Void) throws {
        starts += 1
        if startFailure { throw NSError(domain: "test", code: 2) }
        callback = onSamples; isRunning = true
    }
    func stop() { stops += 1; isRunning = false }
}
final class RecorderHarness {
    let clock = RecorderClock()
    let notifications = NotificationCenter()
    let workspace = NotificationCenter()
    var device: InputDevice? = InputDevice(id: 1, uid: "one", name: "test")
    var engines: [FakeRecordingEngine] = []
    var setup: ((FakeRecordingEngine) -> Void)?
    var samples: [Float] = []
    var failures = 0
    lazy var recorder: Recorder = {
        let r = Recorder(makeEngine: { [unowned self] in
            let e = FakeRecordingEngine(); self.setup?(e); self.engines.append(e); return e
        }, currentDevice: { [unowned self] _ in self.device }, deliver: { $0() }, now: { [unowned self] in self.clock.now },
        later: clock.later, notifications: notifications, workspaceNotifications: workspace)
        r.onSamples = { [weak self] in self?.samples += $0 }
        r.onFailure = { [weak self] _ in self?.failures += 1 }
        return r
    }()
    func start() throws { try recorder.start() }
    func feed(_ values: [Float] = [0]) { engines.last?.callback?(values) }
    func change() { notifications.post(name: .inputDevicesChanged, object: nil); clock.advance(0) }
    func wake() { workspace.post(name: NSWorkspace.didWakeNotification, object: nil); clock.advance(0) }
    func quietTicks(_ count: Int) {
        for _ in 0..<count { feed(); clock.advance(0.25) }
    }
}

@main enum RecorderTests {
    static var passed = 0, failed = 0
    static func check(_ value: @autoclosure () -> Bool, _ name: String) {
        if value() { passed += 1 } else { failed += 1; print("FAIL: \(name)") }
    }
    static func main() throws {
        let builtIn = InputDevice(id: 2, uid: "mac", name: "内建麦克风", isBuiltIn: true)
        // 蓝牙切换时 format 暂时为零或设备选择失败：构建失败的引擎
        // 也可能已发出配置通知，不能跳过正常替换时的延迟释放。
        for failure in ["select", "format"] {
            let h = RecorderHarness()
            h.setup = { e in
                if failure == "select" { e.selectFailure = true }
                else { e.format = RecordingFormat(rate: 0, channels: 0) }
            }
            do { try h.recorder.switchInput(to: builtIn); check(false, "失败的引擎不能报告准备成功") }
            catch {}
            weak var failedEngine = h.engines.last
            h.engines.removeAll()
            check(failedEngine != nil, "\(failure) 失败后保留引擎，等待硬件通知退栈")
            check(failedEngine?.stops == 1, "\(failure) 失败的引擎退役时停止一次")
            h.clock.advance(1)
            check(failedEngine != nil, "\(failure) 失败后的延迟释放不能提前")
            h.clock.advance(1)
            check(failedEngine == nil, "\(failure) 失败的引擎最终释放，不永久泄漏")
            h.setup = nil
            try h.recorder.switchInput(to: builtIn)
            check(h.engines.count == 1, "\(failure) 失败后设备恢复仍可准备")
        }
        do {
            let notifications = NotificationCenter()
            let clock = RecorderClock()
            var pending: [() -> Void] = []
            let r = Recorder(deliver: { pending.append($0) }, later: clock.later,
                             notifications: notifications, workspaceNotifications: NotificationCenter())
            weak var payload: NSObject?
            autoreleasepool {
                let object = NSObject()
                payload = object
                notifications.post(name: .AVAudioEngineConfigurationChange, object: object)
            }
            check(payload == nil, "跨队列只传配置通知的身份，不携带硬件对象或整个通知")
            for work in pending { work() }
            withExtendedLifetime(r) {}
        }
        do {
            let notifications = NotificationCenter()
            let clock = RecorderClock()
            var pending: [() -> Void] = []
            var engines: [FakeRecordingEngine] = []
            var device = builtIn
            let r = Recorder(makeEngine: {
                let e = FakeRecordingEngine(); engines.append(e); return e
            }, currentDevice: { _ in device }, deliver: { pending.append($0) }, later: clock.later,
                             notifications: notifications, workspaceNotifications: NotificationCenter())
            try r.switchInput(to: device)
            notifications.post(name: .AVAudioEngineConfigurationChange, object: engines[0])
            device = InputDevice(id: 3, uid: "other", name: "新麦克风")
            try r.switchInput(to: device)
            let stale = pending; pending.removeAll()
            for work in stale { work() }
            try r.switchInput(to: device)
            check(engines.count == 2, "迟到的旧硬件通知不能失效新引擎")
            notifications.post(name: .AVAudioEngineConfigurationChange, object: engines[1])
            let current = pending; pending.removeAll()
            for work in current { work() }
            try r.switchInput(to: device)
            check(engines.count == 3, "当前引擎的配置通知仍能触发正常重建")
            r.shutdown()
            clock.advance(2)
        }
        do {
            let h = RecorderHarness()
            var warnings: [String] = []
            h.recorder.onSilence = { warnings.append($0.uid) }
            try h.start(); h.quietTicks(9)
            check(warnings.isEmpty, "尚未确认按住听写时不提醒")
            h.recorder.monitorSilence(); h.quietTicks(7)
            check(warnings.isEmpty, "首轮持续静音未满两秒不提示")
            h.quietTicks(9)
            check(warnings == ["one"], "持续全零采样在按住期间提醒一次")
            h.recorder.finish(); h.recorder.stop()
            try h.start(); h.recorder.monitorSilence(); h.quietTicks(3)
            check(warnings.count == 1, "同一设备连续静音仍给开口时间")
            h.quietTicks(1)
            check(warnings == ["one", "one"], "上次静音的同一设备一秒即提示")
            let wireless = h.engines.last!
            try h.recorder.switchInput(to: builtIn)
            check(h.recorder.running && h.engines.last?.selected == 2 && h.recorder.input?.uid == "mac", "按住不松手即可换到内建麦")
            let n = h.samples.count
            wireless.callback?([0.9]); h.feed([0.2])
            check(Array(h.samples.dropFirst(n)) == [0.2], "切换点仅接收新麦克风的声音")
            h.quietTicks(12)
            check(warnings.count == 2, "已切内建麦没有重复切换提示")
            h.recorder.stop()
        }
        do {
            let h = RecorderHarness()
            var warnings = 0
            h.recorder.onSilence = { _ in warnings += 1 }
            try h.start(); h.feed([0.003]); h.recorder.monitorSilence(); h.quietTicks(16)
            check(warnings == 0, "已收到很轻的声音，句间停顿也不报无声")
            h.recorder.finish(); h.recorder.stop()
            try h.start(); h.recorder.monitorSilence(); h.quietTicks(3)
            h.recorder.finish(); h.quietTicks(8)
            check(warnings == 0, "已松开的尾音期不弹实时提醒")
            h.recorder.stop()
            try h.recorder.switchInput(to: builtIn)
            check(!h.recorder.running && h.engines.last?.starts == 0 && h.recorder.input?.isBuiltIn == true, "松开后选择内建麦只准备，不自行录音")
        }
        do {
            let h = RecorderHarness()
            try h.start(); h.recorder.monitorSilence()
            h.setup = { e in e.startFailure = true; h.setup = nil }
            do { try h.recorder.switchInput(to: builtIn); check(false, "失败不能报告切换成功") }
            catch {
                check(h.recorder.running && h.engines.last?.selected == 1 && h.failures == 0, "新麦开不了时原麦恢复当前录音")
            }
            h.recorder.stop()
        }
        do {
            let h = RecorderHarness()
            var warnings = 0; h.recorder.onSilence = { _ in warnings += 1 }
            try h.start(); h.recorder.monitorSilence(); h.clock.advance(2.25)
            check(warnings == 1 && h.recorder.running, "完全没有回调时持续计时，同时保留引擎自恢复")
            h.clock.advance(1)
            check(h.failures == 1 && !h.recorder.running, "持续断流在原有上限停止录音")
            try h.start(); h.recorder.monitorSilence(); h.quietTicks(4)
            check(warnings == 2, "断流已自动结束，下次同一麦克风仍提前提醒")
            h.recorder.finish(); h.recorder.stop()
            h.device = InputDevice(id: 3, uid: "other", name: "另一个外置麦")
            try h.start(); h.recorder.monitorSilence(); h.quietTicks(4)
            check(warnings == 2, "新外置设备不继承上一支的连续静音")
            h.recorder.stop()
        }
        do {
            let h = RecorderHarness(); try h.start()
            h.clock.advance(0.75)
            check(h.engines.count == 1, "正常启动等待首块音频，不立即重建")
            h.clock.advance(0.25)
            check(h.engines.count == 2 && h.recorder.running, "启动成功却零回调：同一次按住自动重建")
            h.feed([0.3]); check(h.samples == [0.3], "重建后采样仍交给当前录音")
            h.recorder.stop()
        }
        do {
            let h = RecorderHarness(); try h.start()
            for _ in 0..<12 { h.feed(); h.clock.advance(0.25) }
            check(h.engines.count == 1 && h.samples.count == 12, "持续静音有采样，不重建、不丢弃静音")
            h.recorder.stop()
        }
        do {
            let h = RecorderHarness(); try h.start(); h.feed([0.4]); h.clock.advance(1)
            check(h.engines.count == 2, "录音中途断流也恢复")
            h.engines[0].callback?([0.9]); h.feed([0.5])
            check(h.samples == [0.4, 0.5], "旧引擎迟到回调不污染恢复后的音频")
            h.recorder.stop()
        }
        do {
            let h = RecorderHarness(); try h.start(); h.recorder.finish(); h.clock.advance(1.25)
            check(h.engines.count == 1 && h.recorder.running, "松开后的尾音期间断流不重新开麦")
            h.feed([0.1]); check(h.samples == [0.1], "收尾期间仍接收最后的音频")
            h.wake(); check(h.engines.count == 1, "收尾期间唤醒不重新开麦")
            h.recorder.stop()
        }
        do {
            let h = RecorderHarness(); try h.start(); h.recorder.stop(); h.clock.advance(10)
            check(h.engines.count == 1 && !h.recorder.running, "松开后 watchdog 不开麦")
            try h.start()
            check(h.engines.count == 2, "无采样短按后下一次重建")
            h.engines[0].callback?([0.9]); h.feed([0.5])
            check(h.samples == [0.5], "上一次录音迟到回调不串进下一次")
            h.recorder.stop()
        }
        do {
            let h = RecorderHarness(); try h.start(); h.clock.advance(4)
            check(h.engines.count == 3 && h.failures == 1 && !h.recorder.running, "恢复有上限，持续故障只报错一次并关麦")
            h.clock.advance(10); check(h.engines.count == 3, "失败后不无限重建")
            try h.start(); h.feed([0.7]); check(h.samples == [0.7], "下一次按键可重新尝试，不永久卡死")
            h.recorder.stop()
        }
        do {
            let h = RecorderHarness(); try h.start(); h.feed(); h.recorder.stop(); h.wake()
            check(h.engines.count == 1 && !h.recorder.running, "空闲唤醒只让缓存失效")
            try h.start(); check(h.engines.count == 2, "唤醒后的实际按键才建新引擎")
            h.recorder.stop()
        }
        do {
            let h = RecorderHarness(); try h.start(); h.wake(); h.feed([0.2])
            check(h.engines.count == 2 && h.recorder.running && h.samples == [0.2], "按住期间唤醒恢复原录音")
            h.recorder.stop()
        }
        do {
            let h = RecorderHarness(); try h.start(); h.device = InputDevice(id: 2, uid: "two", name: "new"); h.change()
            check(h.engines.count == 2 && h.engines.last?.selected == 2, "按住期间切设备重建并选择新设备")
            h.feed([0.2]); h.recorder.stop()
            h.device = InputDevice(id: 1, uid: "one", name: "old"); h.change()
            check(h.engines.count == 2 && !h.recorder.running, "空闲切设备不打开新引擎")
        }
        do {
            let h = RecorderHarness(); try h.start(); h.feed(); h.recorder.stop(); h.change()
            try h.start(); check(h.engines.count == 2, "同一 ID 重连后的按键也会重建")
        }
        do {
            let h = RecorderHarness(); try h.start(); h.feed()
            h.notifications.post(name: .AVAudioEngineConfigurationChange, object: h.engines[0])
            h.clock.advance(0.25)
            check(h.engines.count == 1, "正常运行且格式没变的初始化通知不循环重建")
            h.engines[0].isRunning = false
            h.notifications.post(name: .AVAudioEngineConfigurationChange, object: h.engines[0])
            h.clock.advance(0.25)
            check(h.engines.count == 2 && h.recorder.running, "格式没变但引擎被系统停掉时仍恢复")
            h.notifications.post(name: .AVAudioEngineConfigurationChange, object: h.engines[0]); h.feed(); h.clock.advance(0.25)
            check(h.engines.count == 2, "忽略旧引擎通知")
            h.recorder.stop()
        }
        do {
            let h = RecorderHarness(); try h.start(); h.feed(); h.recorder.stop()
            h.engines[0].format = RecordingFormat(rate: 44100, channels: 2)
            try h.start(); check(h.engines.count == 2, "采样率或声道改变重建")
            h.recorder.stop()
        }
        do {
            let h = RecorderHarness(); try h.start(); h.setup = { $0.startFailure = true }; h.clock.advance(1)
            check(h.failures == 1 && !h.recorder.running && h.engines.last?.isRunning == false, "恢复启动失败清理引擎并报告")
        }
        do {
            let h = RecorderHarness(); h.setup = { $0.selectFailure = true }
            do { try h.start(); check(false, "设备选择失败必须抛错") } catch { check(!h.recorder.running, "设备选择失败不冒充默认设备成功") }
            h.setup = nil; try h.start(); h.feed(); h.recorder.stop()
            check(h.engines.count == 2, "选择设备失败后可重试")
        }
        do {
            let h = RecorderHarness(); try h.start()
            h.notifications.post(name: .inputDevicesChanged, object: nil); h.recorder.stop(); h.clock.advance(5)
            check(!h.recorder.running && h.engines.allSatisfy { !$0.isRunning }, "设备通知排队后松开不能再次开麦")
        }
        do {
            check(!Recorder.shouldWarnSilenceOnRelease(holdSeconds: 0.35, holdThreshold: 0.3, warnedDuringHold: false),
                  "刚过起录时长的短按误触不弹无声/切换麦克风提醒")
            check(!Recorder.shouldWarnSilenceOnRelease(holdSeconds: 1.4, holdThreshold: 0.3, warnedDuringHold: false),
                  "按压不足 1.5 秒且未触发按住提醒时不弹切换麦克风提醒")
            check(Recorder.shouldWarnSilenceOnRelease(holdSeconds: 1.5, holdThreshold: 0.3, warnedDuringHold: false),
                  "按压达到 1.5 秒仍全程无声时弹出提醒")
            check(!Recorder.shouldWarnSilenceOnRelease(holdSeconds: 1.5, holdThreshold: 0.6, warnedDuringHold: false),
                  "起录阈值较高时按有效听写时长判断，不提前误报")
            check(Recorder.shouldWarnSilenceOnRelease(holdSeconds: 1.8, holdThreshold: 0.6, warnedDuringHold: false),
                  "起录阈值较高且有效听写满 1.2 秒后正常提醒")
            check(Recorder.shouldWarnSilenceOnRelease(holdSeconds: 1.3, holdThreshold: 0.3, warnedDuringHold: true),
                  "按住期间已弹出静音提醒的连续无声，松手后保留切换入口")

            let h = RecorderHarness()
            var warnings: [String] = []
            h.recorder.onSilence = { warnings.append($0.uid) }
            try h.start(); h.recorder.monitorSilence(); h.quietTicks(3)
            h.recorder.finish(); h.recorder.stop()
            try h.start(); h.recorder.monitorSilence(); h.quietTicks(5)
            check(warnings.isEmpty, "短按无声误触不缩短下一次的静音提醒等待时间")
            h.recorder.finish(); h.recorder.stop()
            try h.start(); h.recorder.monitorSilence(); h.quietTicks(4)
            check(warnings == ["one"], "较长按压无声（满 1.2 秒）才计入连续静音，下次 1 秒即提醒")
            h.recorder.stop()
        }
        print("Recorder: \(passed) passed, \(failed) failed")
        if failed > 0 { exit(1) }
    }
}
