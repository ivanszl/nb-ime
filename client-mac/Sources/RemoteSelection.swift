import Cocoa

// 单独绑定 RustDesk 的 peer 和已由用户信任的 SSH 主机。普通听写不使用这条连接。
struct SelectionBinding: Codable {
    let peer: String
    let host: String
    let machine: String

    static func load() -> Self? {
        let url = Settings.dir.appendingPathComponent("remote-selection.json")
        guard let data = try? Data(contentsOf: url), let bound = try? JSONDecoder().decode(Self.self, from: data),
              !bound.peer.isEmpty, bound.host.range(of: #"^[A-Za-z0-9_][A-Za-z0-9_.@-]*$"#, options: .regularExpression) != nil,
              bound.machine.range(of: #"^[A-Za-z0-9_-]+$"#, options: .regularExpression) != nil else { return nil }
        return bound
    }

    func target(_ original: PasteTarget) -> PasteTarget? {
        guard original.isRustDesk, let live = RustDeskPaste.current(pid: original.pid, matchingAlias: true),
              live.platform == "Windows", live.peer == peer else { return nil }
        var target = original
        target.rustDeskSession = live
        return target
    }

    func anchor(_ focus: PasteFocus) -> (() -> Bool)? {
        guard let current = target(focus.target),
              let initial = RetypeFocus.capture(RetypeFocus.observe(target: current)) else { return nil }
        return {
            guard NSWorkspace.shared.frontmostApplication?.processIdentifier == current.pid,
                  self.target(current) == current else { return false }
            return initial.matches(RetypeFocus.observe(target: current))
        }
    }
}

// SSH 子进程只传输有界的单行协议。不写日志、不使用命令行参数传用户正文。
final class SelectionChannel {
    let binding: SelectionBinding
    private var process: Process?
    private var writer: FileHandle?
    private var buffer = Data()
    private var callbacks: [(UUID, (String?) -> Void)] = []
    private(set) var ready = false
    private let output = DispatchQueue(label: "nbime.selected-text")
    init(_ binding: SelectionBinding) { self.binding = binding }

    func connect() {
        guard process == nil else { return }
        let task = Process(), input = Pipe(), response = Pipe()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
        task.arguments = ["-T", "-oBatchMode=yes", "-oStrictHostKeyChecking=yes", "-oConnectTimeout=4",
                          "-oServerAliveInterval=10", "-oServerAliveCountMax=2", "-oClearAllForwardings=yes",
                          binding.host, #""%LOCALAPPDATA%\NBIME-Selection\NBSelection.exe" --relay"#]
        task.standardInput = input
        // SSH 随时可能退出，写入断开的管道时只让本轮失败。
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        task.standardOutput = response
        task.standardError = FileHandle.nullDevice
        response.fileHandleForReading.readabilityHandler = { [weak self, weak task] file in
            let data = file.availableData
            if data.isEmpty { file.readabilityHandler = nil }
            DispatchQueue.main.async { [weak self, weak task] in
                guard let self, let task, self.process === task else { return }
                self.receive(data)
            }
        }
        do {
            try task.run()
            process = task
            writer = input.fileHandleForWriting
            DispatchQueue.main.asyncAfter(deadline: .now() + 7) { [weak self, weak task] in
                guard let self, let task, self.process === task, !self.ready else { return }
                self.close()
            }
        } catch {
            response.fileHandleForReading.readabilityHandler = nil
        }
    }

    private func receive(_ data: Data) {
        guard !data.isEmpty, buffer.count + data.count <= 65536 else { close(); return }
        buffer.append(data)
        while let end = buffer.firstIndex(of: 10) {
            let line = String(decoding: buffer[..<end], as: UTF8.self).trimmingCharacters(in: .newlines)
            buffer.removeSubrange(...end)
            if !ready {
                guard line == "READY " + binding.machine else { close(); return }
                ready = true
                Log.w("REMOTE_SELECTION ready")
            } else {
                guard !callbacks.isEmpty else { close(); return }
                callbacks.removeFirst().1(line)
            }
        }
    }

    func request(_ message: String, reply: @escaping (String?) -> Void) {
        guard ready, let writer, callbacks.count < 4 else { reply(nil); return }
        let id = UUID()
        callbacks.append((id, reply))
        output.async { [weak self] in
            do { try writer.write(contentsOf: Data((message + "\n").utf8)) }
            catch { DispatchQueue.main.async { [weak self] in self?.timeout(id) } }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in self?.timeout(id) }
    }
    private func timeout(_ id: UUID) {
        if callbacks.contains(where: { $0.0 == id }) { close() }
    }
    func close() {
        ready = false
        if let process, process.isRunning { process.terminate() }
        process = nil
        writer = nil
        buffer.removeAll()
        let pending = callbacks
        callbacks = []
        pending.forEach { $0.1(nil) }
    }
}

final class RemoteSelection {
    let text: String
    let id: UUID
    private let current: () -> Bool
    private let exchange: (String, @escaping (String?) -> Void) -> Void
    private var consumed = false
    init(text: String, id: UUID, current: @escaping () -> Bool,
         exchange: @escaping (String, @escaping (String?) -> Void) -> Void) {
        self.text = text
        self.id = id
        self.current = current
        self.exchange = exchange
    }
    var valid: Bool { !consumed && current() }
    func commit(_ replacement: String, done: @escaping (String?) -> Void) {
        guard valid, Self.accepts(replacement) else { done("STALE"); return }
        consumed = true
        exchange("SET " + id.uuidString + " " + Data(replacement.utf8).base64EncodedString(), done)
    }
    static func accepts(_ text: String) -> Bool {
        text.utf16.count <= 6000 && NativeTextDelivery.isTextPayload(text, allowsLineBreaks: false)
            && !text.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) || CharacterSet.newlines.contains($0) })
    }
    static func decode(_ reply: String) -> String? {
        guard reply.hasPrefix("TEXT "), let data = Data(base64Encoded: String(reply.dropFirst(5))),
              let text = String(data: data, encoding: .utf8), text.count <= 1500, text.utf16.count <= 6000,
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return text
    }
}
