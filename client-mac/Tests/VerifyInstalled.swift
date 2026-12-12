import Cocoa

let url = URL(fileURLWithPath: CommandLine.arguments[1]).standardizedFileURL
let apps = NSRunningApplication.runningApplications(withBundleIdentifier: "com.newbaselab.nbime")
    .filter { $0.executableURL?.standardizedFileURL == url.appendingPathComponent("Contents/MacOS/NBIME") }
if CommandLine.arguments[2] == "quit" {
    for app in apps {
        guard app.terminate() else { exit(1) }
        for _ in 0..<100 where !app.isTerminated { RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.1)) }
        guard app.isTerminated else { exit(1) }
    }
    exit(0)
}
guard let app = apps.first, apps.count == 1, let bundle = Bundle(url: url),
      bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String == CommandLine.arguments[2] else { exit(1) }
var taps = [CGEventTapInformation](repeating: CGEventTapInformation(), count: 512)
var count: UInt32 = 0
guard CGGetEventTapList(512, &taps, &count) == .success,
      taps.prefix(Int(count)).contains(where: {
        $0.tappingProcess == app.processIdentifier && $0.enabled &&
        $0.eventsOfInterest & (1 << CGEventType.flagsChanged.rawValue) != 0
      }) else { exit(1) }
print("PID", app.processIdentifier, url.path, "build", CommandLine.arguments[2], "hotkey enabled")
