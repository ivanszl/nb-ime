import Darwin
import Foundation

enum Log {
    private static let lock = NSLock()
    static let url = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Logs/NBIME.log")
    static let fmt: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "MM-dd HH:mm:ss.SSS"
        return f
    }()

    static func w(_ s: String) {
        lock.lock(); defer { lock.unlock() }
        let line = "\(fmt.string(from: Date())) \(s)\n"
        let data = Data(line.utf8)
        // 父进程与录音子进程可同时记一行，由内核在写入时定位文件末尾。
        let fd = open(url.path, O_WRONLY | O_CREAT | O_APPEND | O_CLOEXEC, 0o600)
        if fd >= 0 {
            let h = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            try? h.write(contentsOf: data)
            try? h.close()
        }
        if isatty(2) != 0 { FileHandle.standardError.write(data) }
    }
}
