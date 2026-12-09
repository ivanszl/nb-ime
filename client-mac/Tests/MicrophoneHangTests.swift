// 真匿名管道、工作进程及退出回调，只有硬件被替换。临时目录作为跨进程栅栏。
import Cocoa
import CoreAudio

private struct Gates {
    let dir: URL
    func path(_ name: String) -> URL { dir.appendingPathComponent(name) }
    func mark(_ name: String) { try! Data().write(to: path(name)) }
    func exists(_ name: String) -> Bool { FileManager.default.fileExists(atPath: path(name).path) }
    func block(_ name: String) {
        mark("blocked-" + name)
        while !exists("release") { Thread.sleep(forTimeInterval: 0.005) }
    }
}

private final class Engine: RecordingEngine {
    let gates: Gates
    let fault: String
    let ownership: Int32
    var isRunning = false
    var sequence = 0
    var previous: (([Float]) -> Void)?
    var notificationObject: AnyObject { self }

    init(_ gates: Gates, fault: String) {
        self.gates = gates
        self.fault = fault
        ownership = open(gates.path("ownership").path, O_CREAT | O_RDWR, 0o600)
        precondition(ownership >= 0)
    }
    var format: RecordingFormat {
        if fault == "format" { gates.block("format") }
        return RecordingFormat(rate: 48000, channels: 1)
    }
    func selectDevice(_ id: AudioDeviceID) throws {}
    func start(mayOpen: () -> Bool, _ samples: @escaping ([Float]) -> Void) throws {
        guard flock(ownership, LOCK_EX | LOCK_NB) == 0 else { gates.mark("overlap"); exit(3) }
        if fault == "start" {
            gates.mark("blocked-start")
            while !gates.exists("release") {
                if !mayOpen() { gates.mark("cancel-seen") }
                Thread.sleep(forTimeInterval: 0.005)
            }
        }
        guard mayOpen() else { flock(ownership, LOCK_UN); throw CancellationError() }
        isRunning = true
        previous?([-1])
        previous = samples
        sequence += 1
        if fault != "healthy" { gates.mark("started-" + fault) }
        samples([Float(sequence)])
    }
    func stop() {
        if fault == "stop", isRunning { gates.block("stop") }
        isRunning = false
        flock(ownership, LOCK_UN)
    }
    deinit { close(ownership) }
}

private final class QuitProbe: NSObject, NSApplicationDelegate {
    let gates: Gates
    let capture: MicrophoneCapture
    let controller: AppController
    let bar = MenuBar(recentEntries: { [] }, hotkeys: { [61] }, editedCount: { 0 })
    var paused = false

    init(gates: Gates) {
        self.gates = gates
        capture = MicrophoneCapture(arguments: { [gates.dir.path, "lookup"] })
        controller = AppController(recorder: capture)
    }
    func applicationDidFinishLaunching(_ notification: Notification) {
        capture.start()
        DispatchQueue.global().asyncAfter(deadline: .now() + 8) { exit(2) }
        Timer.scheduledTimer(withTimeInterval: 0.02, repeats: true) { timer in
            guard self.gates.exists("blocked-lookup") else { return }
            timer.invalidate()
            self.bar.onPause = { self.paused = true }
            self.bar.menuWillOpen(self.bar.menu)
            self.bar.menuNeedsUpdate(self.bar.menu)
            for title in ["暂停语音输入", "退出"] {
                self.bar.menu.performActionForItem(at: self.bar.menu.indexOfItem(withTitle: title))
            }
        }
    }
    func applicationWillTerminate(_ notification: Notification) {
        controller.applicationWillTerminate(notification)
        precondition(paused)
        try? FileManager.default.removeItem(at: gates.dir)
        print("Microphone menu: 2 passed, 0 failed")
        fflush(stdout)
    }
}

@main enum MicrophoneHangTests {
    static func main() {
        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "--microphone-worker") {
            let gates = Gates(dir: URL(fileURLWithPath: args[i + 1]))
            gates.mark("worker-alive")
            let fault = args[i + 2]
            MicrophoneWorker.run(makeEngine: { Engine(gates, fault: fault) }, currentDevice: { uid in
                if uid == "second" { return InputDevice(id: 2, uid: uid, name: "second") }
                if fault == "lookup" { gates.block("lookup") }
                return InputDevice(id: 1, uid: "fixture", name: "fixture")
            }, watchDevices: false)
        }

        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try! FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        if args.contains("--quit-stalled") {
            let probe = QuitProbe(gates: Gates(dir: root))
            NSApp.setActivationPolicy(.accessory)
            NSApp.delegate = probe
            withExtendedLifetime(probe) { NSApp.run() }
            return
        }
        defer { try? FileManager.default.removeItem(at: root) }
        var passed = 0
        func check(_ value: Bool, _ name: String) {
            if !value { print("FAIL: " + name); exit(1) }
            passed += 1
        }
        func until(_ condition: () -> Bool, _ label: String) {
            let deadline = ProcessInfo.processInfo.systemUptime + 5
            while !condition() && ProcessInfo.processInfo.systemUptime < deadline {
                RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.008))
            }
            check(condition(), label)
        }

        for fault in ["lookup", "format", "start", "stop", "timeout", "release-in-start"] {
            let gates = Gates(dir: root.appendingPathComponent(fault))
            try! FileManager.default.createDirectory(at: gates.dir, withIntermediateDirectories: true)
            var launches = 0, samples: [Float] = [], failures = 0
            let stage = fault == "timeout" ? "lookup" : fault == "release-in-start" ? "start" : fault
            let capture = MicrophoneCapture(arguments: {
                launches += 1
                return [gates.dir.path, launches == 1 ? stage : "healthy"]
            }, openTimeout: fault == "timeout" ? 1.5 : 4, stopTimeout: 0.35)
            capture.onSamples = { samples += $0 }
            capture.onFailure = { error in failures += 1; print("Worker result", fault, error.localizedDescription, "launched", gates.exists("worker-alive")) }
            capture.start()
            if fault == "stop" {
                until({ samples == [1] }, "initial capture")
                capture.finish()
                capture.stop()
                samples.removeAll()
            }
            until({ gates.exists("blocked-" + stage) }, "reached hardware barrier " + fault)
            if fault == "timeout" {
                until({ failures == 1 }, "bounded open timeout")
                check(!capture.hasSamples, "blocked device never reports sampled silence")
            } else if fault != "stop" {
                capture.finish()
                capture.stop()
            }

            if fault == "release-in-start" {
                until({ gates.exists("cancel-seen") }, "release cancels pending device start")
                gates.mark("release")
            } else {
                // 阻塞尚未解除时连续短按，已松开的意图不能累积或启动新进程。
                for _ in 0..<4 { capture.start(); capture.finish(); capture.stop() }
            }
            let expectedLaunches = fault == "release-in-start" ? 1 : 2
            for turn in 1...20 {
                capture.start()
                until({ samples.count >= turn }, "next key records " + fault)
                capture.finish()
                capture.stop()
            }
            check(capture.hasSamples && samples == (1...20).map(Float.init), "late samples excluded " + fault)
            check(launches == expectedLaunches && !gates.exists("overlap"), "bounded and exclusive " + fault)
            check(failures == (fault == "timeout" ? 1 : 0), "no stale failure " + fault)
            if fault != "stop" && fault != "release-in-start" {
                check(!gates.exists("started-" + stage), "cancelled request never recorded " + fault)
            }
            if fault == "lookup" {
                let other = InputDevice(id: 2, uid: "second", name: "second")
                var selected = false
                capture.switchInput(to: other) { selected = (try? $0.get()) != nil }
                until({ selected }, "idle selection completes after stop")
                check(samples.count == 20 && capture.input?.uid == other.uid, "idle selection never captures")
                capture.start()
                until({ samples.count == 21 }, "new key after idle switch")
                selected = false
                capture.switchInput(to: other) { selected = (try? $0.get()) != nil }
                until({ selected && samples.count == 22 }, "live switch delivers from new device")
                check(capture.input?.uid == other.uid && !gates.exists("overlap"), "live switch remains exclusive")
                capture.woke()
                until({ samples.count == 23 }, "wake resumes one live capture")
                check(capture.input?.uid == other.uid, "wake retains explicitly selected device")
                capture.finish()
                capture.woke()
                capture.stop()
                RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.08))
                check(samples.count == 23, "wake after release cannot start another capture")
            }
            capture.shutdown()
        }
        print("MicrophoneHang: \(passed) passed, 0 failed")
    }
}
