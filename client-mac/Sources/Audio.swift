// 录音（转成 16kHz 单声道 float32）、能录音的设备、提示音。

import AVFoundation
import Cocoa
import CoreAudio

/// 录音引擎和状态都归麦克风串行队列；通知、计时器与采样也回到同一队列。
final class Recorder {
    private var engine: RecordingEngine?
    private var engineDevice: AudioDeviceID?
    private var builtFormat = RecordingFormat(rate: 0, channels: 0)
    private let makeEngine: () -> RecordingEngine
    private let currentDevice: (String) -> InputDevice?
    var preferredUID = ""
    var mayOpen = { true }
    var onInput: ((InputDevice) -> Void)?
    private let deliver: (@escaping () -> Void) -> Void
    private var changes = 0
    private let now: () -> TimeInterval
    private let later: (TimeInterval, @escaping () -> Void) -> Void
    private let notifications: NotificationCenter
    private let workspaceNotifications: NotificationCenter
    private var observers: [NSObjectProtocol] = []
    private var wakeObserver: NSObjectProtocol?
    private var generation = 0
    private var lastSamplesAt: TimeInterval = 0
    private var receivedSamples = false
    private var recoveries = 0
    private var recoveryAllowed = false
    private(set) var input: InputDevice?
    private var listeningSince: TimeInterval?
    private var heardSignal = false
    private var priorSilentUID: String?
    private(set) var warnedAboutSilence = false
    var onSilence: ((InputDevice) -> Void)?
    private(set) var running = false
    var onSamples: (([Float]) -> Void)?
    var onFailure: ((Error) -> Void)?
    static let noDataTimeout: TimeInterval = 1
    static let recoveryLimit = 2
    static let releaseSilenceMinHold: TimeInterval = 1.5
    static let releaseSilenceMinListening: TimeInterval = 1.2

    /// 松开后全程无声时，按压足够久（或按住期间已触发静音提醒）才提示没听到声音 / 切换麦克风，避免短按误触弹出提醒。
    static func shouldWarnSilenceOnRelease(holdSeconds: TimeInterval,
                                           holdThreshold: TimeInterval,
                                           warnedDuringHold: Bool) -> Bool {
        warnedDuringHold || holdSeconds >= max(releaseSilenceMinHold, holdThreshold + releaseSilenceMinListening)
    }

    init(makeEngine: @escaping () -> RecordingEngine = { SystemRecordingEngine() },
         currentDevice: @escaping (String) -> InputDevice? = InputDevices.current,
         deliver: @escaping (@escaping () -> Void) -> Void,
         now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
         later: @escaping (TimeInterval, @escaping () -> Void) -> Void,
         notifications: NotificationCenter = .default,
         workspaceNotifications: NotificationCenter = NSWorkspace.shared.notificationCenter) {
        self.makeEngine = makeEngine
        self.currentDevice = currentDevice
        self.deliver = deliver
        self.now = now
        self.later = later
        self.notifications = notifications
        self.workspaceNotifications = workspaceNotifications
        observers.append(notifications.addObserver(forName: .AVAudioEngineConfigurationChange, object: nil, queue: nil) { [weak self] n in
            // 在通知栈内取身份。不要把整个通知/硬件对象带到另一队列，
            // 否则旧引擎退役后仍可能在异步闭包里触碰其通知对象。
            guard let object = n.object as AnyObject? else { return }
            let identity = ObjectIdentifier(object)
            deliver { [weak self] in
                guard let self, let engine = self.engine,
                      identity == ObjectIdentifier(engine.notificationObject) else { return }
                if !self.running || !engine.isRunning || engine.format != self.builtFormat { self.engineDevice = nil }
            }
        })
        observers.append(notifications.addObserver(forName: .inputDevicesChanged, object: nil, queue: nil) { [weak self] _ in
            deliver { [weak self] in self?.refreshAfterChange("输入设备变化") }
        })
        wakeObserver = workspaceNotifications.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: nil) { [weak self] _ in
            deliver { [weak self] in self?.refreshAfterChange("睡眠唤醒") }
        }
    }

    deinit {
        for observer in observers { notifications.removeObserver(observer) }
        if let wakeObserver { workspaceNotifications.removeObserver(wakeObserver) }
        engine?.stop()
    }

    private func prepare(_ dev: InputDevice) throws {
        guard dev.id != engineDevice else { return }
        let old = engine
        engine = nil
        engineDevice = nil
        retire(old)
        let next = makeEngine()
        let format: RecordingFormat
        do {
            try next.selectDevice(dev.id)
            format = next.format
            guard format.rate > 0, format.channels > 0 else { throw Self.error("拿不到麦克风") }
        } catch {
            // 蓝牙设备过渡期间，即使准备失败，引擎也可能已启动硬件查询
            // 并发出了配置通知，必须和成功替换的旧引擎采用相同退役流程。
            retire(next)
            throw error
        }
        engine = next
        builtFormat = format
        engineDevice = dev.id
        if input?.uid != dev.uid {
            if listeningSince != nil { listeningSince = now() }
            warnedAboutSilence = false
            heardSignal = false
        }
        input = dev
        onInput?(dev)
        Log.w("录音设备换成 \(dev.name)（\(Int(format.rate)) Hz \(format.channels) 声道）")
    }

    private func retire(_ old: RecordingEngine?) {
        guard let old else { return }
        old.stop()
        // CoreAudio 可能仍在退出 IO 回调，且不能在配置通知栈上释放引擎。
        later(2) { withExtendedLifetime(old) {} }
    }

    func start() throws {
        guard !running else { return }
        recoveries = 0
        heardSignal = false
        warnedAboutSilence = false
        listeningSince = nil
        try beginCapture()
    }

    /// 确认是按住听写后再计时；热键短按和组合键不会报静音。
    func monitorSilence() { listeningSince = now() }

    /// 在当前录音里换输入。新设备真正可用后，调用方才保存设置。
    func switchInput(to device: InputDevice) throws {
        let capturing = running && mayOpen(), original = input
        stop()
        do {
            if capturing { try beginCapture(using: device) }
            else { try prepare(device) }
        } catch {
            if capturing, let original {
                do { try beginCapture(using: original) }
                catch { fail(error) }
            }
            throw error
        }
    }

    private func beginCapture(using requested: InputDevice? = nil) throws {
        guard let dev = requested ?? currentDevice(preferredUID) else { throw Self.error("没有能录音的设备") }
        try prepare(dev)
        if engine?.format != builtFormat {
            engineDevice = nil
            try prepare(dev)
        }
        guard mayOpen() else { throw CancellationError() }
        guard let engine else { throw Self.error("拿不到麦克风") }
        generation += 1
        let token = generation
        lastSamplesAt = now()
        receivedSamples = false
        do {
            let deliver = self.deliver
            try engine.start(mayOpen: mayOpen) { [weak self] samples in
                deliver { [weak self] in self?.receive(samples, token: token) }
            }
            guard mayOpen() else { throw CancellationError() }
            running = true
            recoveryAllowed = true
            watch(token)
        } catch {
            engine.stop()
            engineDevice = nil
            generation += 1
            throw error
        }
    }

    private func receive(_ samples: [Float], token: Int) {
        guard generation == token, running, !samples.isEmpty else { return }
        lastSamplesAt = now()
        receivedSamples = true
        if !heardSignal, Self.level(samples) > 0 {
            heardSignal = true
            priorSilentUID = nil
        }
        onSamples?(samples)
    }

    private func watch(_ token: Int) {
        later(0.25) { [weak self] in
            guard let self, self.running, self.recoveryAllowed, self.generation == token else { return }
            if let since = self.listeningSince, let device = self.input, !device.isBuiltIn,
               !self.heardSignal, !self.warnedAboutSilence,
               self.now() - since >= (self.priorSilentUID == device.uid ? 1 : 2) {
                self.warnedAboutSilence = true
                self.onSilence?(device)
            }
            if self.engine?.isRunning != true || self.now() - self.lastSamplesAt >= Self.noDataTimeout {
                self.recover("收不到音频数据")
            } else {
                self.watch(token)
            }
        }
    }

    private func refreshAfterChange(_ reason: String) {
        // 离开硬件通知栈再拆旧引擎。延迟任务必须确认录音还是原来那次。
        // 空闲时仅让缓存失效。下次实际按住才访问新路由。
        engineDevice = nil
        guard running else { return }
        changes += 1
        let change = changes
        let token = generation
        later(0) { [weak self] in
            guard let self, self.generation == token, self.changes == change else { return }
            if self.running { self.recover(reason) }
        }
    }

    private func recover(_ reason: String) {
        guard running, recoveryAllowed, mayOpen() else { return }
        stop()
        engineDevice = nil
        generation += 1  // 丢弃旧引擎迟到的采样和定时任务。
        guard recoveries < Self.recoveryLimit else {
            fail(Self.error("麦克风持续收不到音频，请检查输入设备"))
            return
        }
        recoveries += 1
        Log.w("\(reason)，自动重建录音引擎（\(recoveries)/\(Self.recoveryLimit)）")
        do { try beginCapture() }
        catch { fail(error) }
    }

    private func fail(_ error: Error) {
        finish()  // 断流重建耗尽也算本次按住结束，下一次沿用该设备的静音记录。
        Log.w("录音恢复失败：\(error.localizedDescription)")
        onFailure?(error)
    }

    /// 松开后只收尾音，后台不再开新引擎。
    func finish() {
        if let since = listeningSince, !heardSignal,
           warnedAboutSilence || now() - since >= Self.releaseSilenceMinListening {
            priorSilentUID = input?.uid
        }
        listeningSince = nil
        recoveryAllowed = false
    }

    func stop() {
        recoveryAllowed = false
        guard running else { return }
        running = false
        engine?.stop()
        if !receivedSamples { engineDevice = nil } // 短按还没到 watchdog 时，下次也不复用断流引擎。
    }

    /// 在硬件队列释放引擎，已经排队的通知与恢复任务都失效。
    func shutdown() {
        generation += 1
        stop()
        engine = nil
    }

    private static func error(_ message: String) -> NSError {
        NSError(domain: "NBIME", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }


    /// 一段采样的音量，映射到 0…1（-55 dB 以下算 0，-15 dB 以上算 1）。
    static func level(_ samples: [Float]) -> Float {
        guard !samples.isEmpty else { return 0 }
        var sum: Float = 0
        for x in samples { sum += x * x }
        let db = 10 * log10(max(sum / Float(samples.count), 1e-12))
        return min(1, max(0, (db + 55) / 40))
    }
}

// MARK: - 能录音的设备

extension Notification.Name {
    static let inputDevicesChanged = Notification.Name("NBInputDevicesChanged")
}

struct InputDevice: Codable {
    let id: AudioDeviceID
    let uid: String
    let name: String
    var isBuiltIn = false
}

enum InputDevices {
    /// 所有有输入通道的设备，按系统给的顺序
    static func all() -> [InputDevice] {
        let sys = AudioObjectID(kAudioObjectSystemObject)
        var addr = address(kAudioHardwarePropertyDevices)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(sys, &addr, 0, nil, &size) == noErr else { return [] }
        var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(sys, &addr, 0, nil, &size, &ids) == noErr else { return [] }
        return ids.compactMap { id in
            var streams = address(kAudioDevicePropertyStreams, kAudioObjectPropertyScopeInput)
            var n: UInt32 = 0
            guard AudioObjectGetPropertyDataSize(id, &streams, 0, nil, &n) == noErr, n > 0,
                  let uid = string(id, kAudioDevicePropertyDeviceUID), let name = string(id, kAudioObjectPropertyName)
            else { return nil }
            var transport = UInt32(0)
            var type = address(kAudioDevicePropertyTransportType)
            var bytes = UInt32(MemoryLayout.size(ofValue: transport))
            let builtIn = AudioObjectGetPropertyData(id, &type, 0, nil, &bytes, &transport) == noErr
                && transport == kAudioDeviceTransportTypeBuiltIn
            return InputDevice(id: id, uid: uid, name: name, isBuiltIn: builtIn)
        }
    }

    static var defaultID: AudioDeviceID? {
        var addr = address(kAudioHardwarePropertyDefaultInputDevice)
        var id = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &id) == noErr else { return nil }
        return id
    }

    /// 录音实际用的：设置里选了而且还连着就用它，否则用系统默认的
    static func current(preferredUID uid: String) -> InputDevice? {
        let devices = all()
        if !uid.isEmpty, let selected = devices.first(where: { $0.uid == uid }) { return selected }
        let id = defaultID
        return devices.first { $0.id == id }
    }

    /// 插拔设备、系统换默认麦克风时发 .inputDevicesChanged
    static func watch() {
        queue.async {
            for sel in [kAudioHardwarePropertyDevices, kAudioHardwarePropertyDefaultInputDevice] {
                var addr = address(sel)
                AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &addr, queue) { _, _ in
                    DispatchQueue.main.async { NotificationCenter.default.post(name: .inputDevicesChanged, object: nil) }
                    refreshCatalog()
                }
            }
            refreshCatalog()
        }
    }

    // 菜单和设置窗口只读最近一次完成的快照，打开菜单不会向硬件查询。
    private static let queue = DispatchQueue(label: "NBIME.input-devices")
    private(set) static var devices: [InputDevice] = []
    private(set) static var defaultName: String?
    static let catalogChanged = Notification.Name("NBInputDeviceCatalogChanged")

    private static func refreshCatalog() {
        let devices = all(), id = defaultID
        let name = devices.first { $0.id == id }?.name
        DispatchQueue.main.async {
            self.devices = devices
            self.defaultName = name
            NotificationCenter.default.post(name: catalogChanged, object: nil)
        }
    }

    private static func address(_ sel: AudioObjectPropertySelector,
                                _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: sel, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    private static func string(_ id: AudioObjectID, _ sel: AudioObjectPropertySelector) -> String? {
        var addr = address(sel)
        var v: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &v) == noErr, let v else { return nil }
        return v.takeRetainedValue() as String
    }
}

enum Sounds {
    static func start() { if Settings.current.sounds { NSSound(named: "Tink")?.play() } }
    static func stop() { if Settings.current.sounds { NSSound(named: "Pop")?.play() } }
}
