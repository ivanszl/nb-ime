// --mic-test：只计采样块和长度，不保存音频、不发送识别、不粘贴。
import Cocoa

enum MicrophoneProbe {
    static func run() {
        let recorder = MicrophoneCapture()
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { _ in recorder.woke() }
        var frames = 0, blocks = 0, failed = false
        recorder.onSamples = { frames += $0.count; blocks += 1 }
        recorder.onFailure = { error in
            failed = true
            print("MIC FAIL: \(error.localizedDescription)")
        }
        let args = CommandLine.arguments
        let rounds = args.firstIndex(of: "--rounds").flatMap { i in args.dropFirst(i + 1).first.flatMap(Int.init) } ?? 3
        func round(_ step: Int) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                frames = 0; blocks = 0
                recorder.start()
                DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                    recorder.stop()
                    print("MIC round=\(step) device=\(recorder.input?.name ?? "麦克风") blocks=\(blocks) samples=\(frames)")
                    if frames == 0 { failed = true }
                    if step < max(1, rounds) { round(step + 1) }
                    else { print(failed ? "MIC FAIL" : "MIC PASS"); exit(failed ? 1 : 0) }
                }
            }
        }
        round(1)
    }
}
