// 主进程只持有按键意图；阻塞在 CoreAudio 的工作进程可以单独结束。
import Cocoa

final class MicrophoneCapture {
    enum StartupState: String {
        case queued = "等待录音队列"
        case opening = "正在打开麦克风"
        case opened = "录音引擎已启动"
    }

    private final class Worker {
        let process = Process()
        let commands = Pipe()
        let replies = Pipe()
        let writer = DispatchQueue(label: "NBIME.microphone.commands")
        var retiring = false

        init(arguments: [String]) {
            process.executableURL = Bundle.main.executableURL
            process.arguments = ["--microphone-worker"] + arguments
            process.standardInput = commands
            process.standardOutput = replies
            _ = fcntl(commands.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        }

        func send(_ message: MicrophoneMessage) {
            let file = commands.fileHandleForWriting
            writer.async { try? message.write(to: file) }
        }

        func retire() {
            guard !retiring else { return }
            retiring = true
            // 只终止自己创建的录音进程。退出通知到达前，下一轮不能启动第二个进程。
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
        }
    }

    private let arguments: () -> [String]
    private let openTimeout: TimeInterval
    private let stopTimeout: TimeInterval
    private var worker: Worker?
    private var round = UUID()
    private var recordingRound: UUID?
    private var stopping: UUID?
    private var held = false
    private var monitoring = false
    private var selection: (id: UUID, device: InputDevice, complete: (Result<Void, Error>) -> Void)?
    private var selecting = false
    private var enqueuedAt = 0.0
    private var openingAt: TimeInterval?
    private var openedAt: TimeInterval?
    private var firstSampleAt: TimeInterval?
    var hasSamples: Bool { firstSampleAt != nil }
    private(set) var startupState: StartupState = .queued
    private(set) var input: InputDevice?
    private(set) var warnedAboutSilence = false
    var onSamples: (([Float]) -> Void)?
    var onSilence: ((InputDevice) -> Void)?
    var onFailure: ((Error) -> Void)?

    init(arguments: @escaping () -> [String] = { [] }, openTimeout: TimeInterval = 4,
         stopTimeout: TimeInterval = 0.6) {
        self.arguments = arguments
        self.openTimeout = openTimeout
        self.stopTimeout = stopTimeout
    }

    func start(id: UUID = UUID()) {
        if held || recordingRound != nil { stop() }
        // 设备试开若仍未返回，不能让它在新一轮迟到后又改掉设备。
        if selecting { worker?.retire() }
        selection = nil
        selecting = false
        round = id
        input = nil
        held = true
        monitoring = false
        warnedAboutSilence = false
        startupState = .queued
        enqueuedAt = DictationTiming.now
        openingAt = nil
        openedAt = nil
        firstSampleAt = nil
        advance()
        DispatchQueue.main.asyncAfter(deadline: .now() + openTimeout) { [weak self] in
            guard let self, self.round == id, self.held, self.firstSampleAt == nil else { return }
            self.fail("麦克风打开超时 · 请再按住说话")
        }
    }

    private func advance() {
        guard stopping == nil, worker?.retiring != true,
              (held && recordingRound == nil) || (selection != nil && !selecting) else { return }
        do {
            let child: Worker
            if let worker { child = worker }
            else {
                child = Worker(arguments: arguments())
                child.process.terminationHandler = { [weak self, weak child] _ in
                    DispatchQueue.main.async { if let child { self?.exited(child) } }
                }
                try child.process.run()
                worker = child
                DispatchQueue.global(qos: .userInitiated).async { [weak self, weak child, file = child.replies.fileHandleForReading] in
                    MicrophoneMessage.read(from: file) { message in
                        DispatchQueue.main.async {
                            guard let self, let child, self.worker === child, !child.retiring else { return }
                            self.receive(message)
                        }
                    }
                }
            }
            if held && recordingRound == nil {
                recordingRound = round
                child.send(.init(kind: .start, round: round, uid: Settings.current.micUID))
                if monitoring { child.send(.init(kind: .monitor, round: round)) }
            }
            if let selection, !selecting {
                selecting = true
                child.send(.init(kind: .select, round: round, device: selection.device))
                let id = selection.id
                DispatchQueue.main.asyncAfter(deadline: .now() + openTimeout) { [weak self] in
                    guard let self, self.selection?.id == id, self.selecting else { return }
                    self.fail("麦克风切换超时")
                }
            }
        } catch { fail("录音进程未能启动") }
    }

    private func receive(_ message: MicrophoneMessage) {
        if message.kind == .stopped, stopping == message.round {
            stopping = nil
            advance()
            return
        }
        guard round == message.round else { return }
        switch message.kind {
        case .opening: openingAt = message.time; startupState = .opening
        case .opened:
            openedAt = message.time
            startupState = .opened
            input = message.device
        case .input: input = message.device
        case .samples:
            guard let bytes = message.bytes, !bytes.isEmpty,
                  bytes.count.isMultiple(of: MemoryLayout<Float>.size) else { return }
            if firstSampleAt == nil { firstSampleAt = message.time }
            var samples = [Float](repeating: 0, count: bytes.count / MemoryLayout<Float>.size)
            _ = samples.withUnsafeMutableBytes { bytes.copyBytes(to: $0) }
            onSamples?(samples)
        case .silence:
            if held, let device = message.device { warnedAboutSilence = true; onSilence?(device) }
        case .failure:
            if held { fail(message.error ?? "录音未能启动") }
        case .selected:
            guard let selection, selecting else { return }
            selecting = false
            self.selection = nil
            if let error = message.error { selection.complete(.failure(Self.error(error))) }
            else { input = message.device; selection.complete(.success(())) }
        default: break
        }
    }

    private func exited(_ child: Worker) {
        guard worker === child else { return }
        worker = nil
        let unexpected = !child.retiring && (recordingRound != nil || selecting)
        recordingRound = nil
        stopping = nil
        if unexpected { fail("录音连接中断 · 请再按住说话") }
        else { advance() }
    }

    func woke() {
        if let worker, !worker.retiring { worker.send(.init(kind: .wake, round: round)) }
    }

    func monitorSilence() {
        monitoring = true
        if held, recordingRound == round { worker?.send(.init(kind: .monitor, round: round)) }
    }

    func switchInput(to device: InputDevice, completion: @escaping (Result<Void, Error>) -> Void) {
        guard selection == nil else { completion(.failure(Self.error("正在切换麦克风"))); return }
        selection = (UUID(), device, completion)
        advance()
    }

    func finish() {
        held = false
        if recordingRound == round { worker?.send(.init(kind: .finish, round: round)) }
    }

    func stop() {
        if enqueuedAt > 0 {
            func ms(_ t: TimeInterval?) -> String { t.map { String(Int((($0 - enqueuedAt) * 1000).rounded())) } ?? "-" }
            Log.w("MIC_TIMING id=\(round) queued_ms=0 opening_ms=\(ms(openingAt)) opened_ms=\(ms(openedAt)) first_sample_ms=\(ms(firstSampleAt)) stop_ms=\(ms(DictationTiming.now))")
            enqueuedAt = 0
        }
        held = false
        guard let id = recordingRound, let child = worker else { return }
        recordingRound = nil
        stopping = id
        child.send(.init(kind: .stop, round: id))
        DispatchQueue.main.asyncAfter(deadline: .now() + stopTimeout) { [weak self, weak child] in
            guard let self, self.stopping == id, let child, self.worker === child else { return }
            Log.w("MIC_WORKER outcome=stop_timeout")
            child.retire()
        }
    }

    private static func error(_ text: String) -> Error {
        NSError(domain: "NBIME.microphone", code: 1, userInfo: [NSLocalizedDescriptionKey: text])
    }

    private func fail(_ message: String) {
        let wasHeld = held
        let callback = selection?.complete
        selection = nil
        selecting = false
        stop()
        worker?.retire()
        let error = Self.error(message)
        if wasHeld { onFailure?(error) }
        callback?(.failure(error))
    }

    func shutdown() {
        held = false
        selection = nil
        selecting = false
        worker?.retire()
    }

    deinit { worker?.retire() }
}
