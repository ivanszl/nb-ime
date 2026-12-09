// 私有子进程的 stdin/stdout 只连父进程的匿名管道。采样不经过磁盘。
import Cocoa

struct MicrophoneMessage: Codable {
    enum Kind: String, Codable {
        case start, monitor, finish, stop, select, wake
        case opening, opened, samples, input, silence, failure, stopped, selected
    }
    let kind: Kind
    let round: UUID
    var uid: String?
    var device: InputDevice?
    var bytes: Data?
    var error: String?
    var time = ProcessInfo.processInfo.systemUptime

    func write(to file: FileHandle) throws {
        var data = try JSONEncoder().encode(self)
        data.append(10)
        try file.write(contentsOf: data)
    }

    static func read(from file: FileHandle, receive: (Self) -> Void) {
        var pending = Data()
        var chunk = [UInt8](repeating: 0, count: 8192)
        do {
            while true {
                // 按管道当前可读字节处理，不能等短控制消息填满缓冲区。
                let count = Darwin.read(file.fileDescriptor, &chunk, chunk.count)
                if count < 0 && errno == EINTR { continue }
                guard count > 0 else { return }
                pending.append(contentsOf: chunk.prefix(count))
                while let end = pending.firstIndex(of: 10) {
                    receive(try JSONDecoder().decode(Self.self, from: pending[..<end]))
                    pending.removeSubrange(...end)
                }
            }
        } catch { return }
    }
}

enum MicrophoneWorker {
    // 即使硬件队列阻塞，读命令的线程也能取消该轮打开设备的许可。
    private final class Permission {
        private let lock = NSLock()
        private var active: UUID?
        func set(_ id: UUID?) { lock.lock(); active = id; lock.unlock() }
        func allows(_ id: UUID) -> Bool {
            lock.lock(); defer { lock.unlock() }
            return active == id
        }
    }

    static func run(makeEngine: @escaping () -> RecordingEngine = { SystemRecordingEngine() },
                    currentDevice: @escaping (String) -> InputDevice? = InputDevices.current,
                    watchDevices: Bool = true) -> Never {
        let queue = DispatchQueue(label: "NBIME.microphone.hardware", qos: .userInitiated)
        let wake = NotificationCenter()
        let recorder = Recorder(makeEngine: makeEngine, currentDevice: currentDevice,
                                deliver: { work in queue.async { work() } },
                                later: { delay, work in queue.asyncAfter(deadline: .now() + delay) { work() } },
                                workspaceNotifications: wake)
        let permission = Permission()
        if watchDevices { InputDevices.watch() }
        DispatchQueue.global(qos: .userInitiated).async {
            MicrophoneMessage.read(from: .standardInput) { request in
                let id = request.round
                switch request.kind {
                case .start: permission.set(id)
                case .finish, .stop: permission.set(nil)
                default: break
                }
                queue.async {
                    func send(_ kind: MicrophoneMessage.Kind, device: InputDevice? = nil,
                              bytes: Data? = nil, error: Error? = nil) {
                        let reply = MicrophoneMessage(kind: kind, round: id, device: device, bytes: bytes,
                                                      error: error?.localizedDescription)
                        do { try reply.write(to: .standardOutput) } catch { _exit(0) }
                    }
                    switch request.kind {
                    case .start:
                        guard permission.allows(id) else { return }
                        send(.opening)
                        recorder.preferredUID = request.uid ?? ""
                        recorder.mayOpen = { permission.allows(id) }
                        recorder.onInput = { send(.input, device: $0) }
                        recorder.onSilence = { send(.silence, device: $0) }
                        recorder.onFailure = { send(.failure, error: $0) }
                        recorder.onSamples = { samples in
                            samples.withUnsafeBytes { send(.samples, bytes: Data($0)) }
                        }
                        do { try recorder.start(); send(.opened, device: recorder.input) }
                        catch { if permission.allows(id) { send(.failure, error: error) } }
                    case .wake: wake.post(name: NSWorkspace.didWakeNotification, object: nil)
                    case .monitor: recorder.monitorSilence()
                    case .finish: recorder.finish()
                    case .stop: recorder.stop(); send(.stopped)
                    case .select:
                        guard let device = request.device else { return }
                        do {
                            try recorder.switchInput(to: device)
                            recorder.preferredUID = device.uid
                            send(.selected, device: device)
                        }
                        catch { send(.selected, error: error) }
                    default: break
                    }
                }
            }
            // 父进程退出时立即交还该进程的音频资源，即使 CoreAudio 未返回。
            _exit(0)
        }
        CFRunLoopRun()
        _exit(0)
    }
}
