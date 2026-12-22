import Foundation

/// 只记录同一轮的相对时间和状态。重连重认仍沿用起始轮次。
final class DictationTiming {
    let id: UUID
    let date = Date()
    private let pressed: TimeInterval
    private let previewEnabled: Bool
    private(set) var voice: TimeInterval?
    private var draft: TimeInterval?
    private(set) var released: TimeInterval?
    private var asr: TimeInterval?
    private var polished: TimeInterval?
    private var posted: TimeInterval?
    var voiceEdit: VoiceEdit?
    var checkingRemoteSelection = false
    var focusRecovery: FocusRecovery?
    var pasteFocus: PasteFlow.FocusTiming?
    var pasteDelivery: PasteDelivery.Timing?
    var remoteDestination = false
    var pasteJoinMS: Int?
    var pasteSubmitted: TimeInterval?

    init(id: UUID, pressed: TimeInterval, previewEnabled: Bool) {
        self.id = id
        self.pressed = pressed
        self.previewEnabled = previewEnabled
    }

    func heardVoice(at time: TimeInterval) { if voice == nil { voice = time } }
    func showedDraft() { if draft == nil { draft = Self.now } }
    func release(at time: TimeInterval) { released = time }
    func recognized() { asr = Self.now }
    func finalized() { polished = Self.now }

    static var now: TimeInterval { ProcessInfo.processInfo.systemUptime }
    var releaseMilliseconds: Int { released.map { Int((Self.now - $0) * 1000) } ?? -1 }

    /// 按听写/编辑及目标应用类型独立比较，本次样本不参与自己的耗时基线。
    struct LatencyWindow {
        private var samples: [Int] = []

        mutating func record(milliseconds: Int) -> Bool {
            guard milliseconds >= 0 else { return false }
            let threshold = samples.count < 8 ? 1500 : max(750, samples.sorted()[samples.count / 2] * 5 / 2)
            if samples.count >= 32 { samples.removeFirst() }
            samples.append(milliseconds)
            return milliseconds > threshold
        }
    }

    private static var recent: [String: LatencyWindow] = [:]
    private static let recentLock = NSLock()

    private func slowStage() -> String? {
        guard let released, let posted, posted >= released else { return nil }
        let route = (voiceEdit == nil ? "dictate" : "edit") + (remoteDestination ? "_remote" : "_local")
        let elapsed = Int(((posted - released) * 1000).rounded())
        Self.recentLock.lock()
        let slow = Self.recent[route, default: LatencyWindow()].record(milliseconds: elapsed)
        Self.recentLock.unlock()
        guard slow else { return nil }
        var stage = "unknown"
        if let asr, let polished, asr <= polished, polished <= posted {
            let stages = [("asr", asr - released), ("process", polished - asr), ("deliver", posted - polished)]
            stage = stages.max(by: { $0.1 < $1.1 })?.0 ?? stage
        }
        return "DICTATION_SLOW id=\(id.uuidString) route=\(route) release_to_post_ms=\(elapsed) longest=\(stage)"
    }

    func report(_ outcome: String, console: Bool = false) {
        if outcome == "posted", posted == nil {
            posted = Self.now
            if let slow = slowStage() { output(slow, console: console) }
        }
        if outcome == "observed" {
            output("DICTATION_OBSERVED id=\(id.uuidString) observed_ms=\(ms(Self.now))", console: console)
            return
        }
        let line = "DICTATION_TIMING id=\(id.uuidString) outcome=\(outcome) preview=\(previewEnabled ? "on" : "off")"
            + " pressed_ms=0 voice_ms=\(ms(voice)) draft_ms=\(ms(draft)) released_ms=\(ms(released))"
            + " asr_ms=\(ms(asr)) polished_ms=\(ms(polished)) posted_ms=\(ms(posted))"
        output(line + pasteFields(), console: console)
    }

    private func pasteFields() -> String {
        guard let focus = pasteFocus else { return "" }
        let host = remoteDestination ? "rustdesk" : "local"
        var fields = " paste_submit_ms=\(ms(pasteSubmitted)) paste_host=\(host)"
        fields += " focus_ms=\(focus.elapsedMS) focus_check_ms=\(focus.checkMS) focus_checks=\(focus.checks)"
        fields += " join_ms=\(field(pasteJoinMS))"
        if let delivery = pasteDelivery {
            fields += " via=\(delivery.viaClipboard ? "clipboard" : "native")"
            if delivery.viaClipboard {
                fields += " queue_ms=\(delivery.queueMS) clip_ms=\(field(delivery.clipboardMS))"
                fields += " sync_ms=\(field(delivery.syncWaitMS)) key_ms=\(field(delivery.keyPostMS))"
            }
        }
        return fields
    }

    private func field(_ value: Int?) -> String { value.map(String.init) ?? "-" }

    private func ms(_ stamp: TimeInterval?) -> String {
        stamp.map { String(Int((($0 - pressed) * 1_000).rounded())) } ?? "-"
    }

    private func output(_ line: String, console: Bool) {
        Log.w(line)
        if console { print(line) }
    }
}
