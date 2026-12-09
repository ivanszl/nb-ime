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

    func report(_ outcome: String, console: Bool = false) {
        if outcome == "posted" { posted = Self.now }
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
