// 识别历史：本地存最近 200 条（文字、时间、时长、当时的前台应用、录音文件名、输入后被改成的样子）。录音只留最近 20 段，见 Recordings。

import Foundation

extension Notification.Name {
    static let historyChanged = Notification.Name("NBHistoryChanged")
}

enum HistoryDelivery: String {
    case legacy, waiting, notSent, pending, unconfirmed, confirmed

    var canRetype: Bool { self != .waiting && self != .unconfirmed && self != .pending }

    var copyHint: String? {
        switch self {
        case .waiting: return "等待输入"
        case .notSent: return "复制未发送结果"
        case .pending, .unconfirmed: return "结果未确认 · 复制"
        default: return nil
        }
    }

    var description: String? {
        switch self {
        case .waiting: return "等待输入"
        case .notSent: return "未发送"
        case .pending: return "投递结果未知"
        case .unconfirmed: return "已发出，结果未确认"
        case .confirmed: return "已确认输入"
        case .legacy: return nil
        }
    }
}

struct HistoryEntry {
    var id = UUID()
    var text: String
    var date: Date
    var seconds: Double
    var app: String
    var audio: String? = nil
    var edited: String? = nil      // 输入后在输入框里被改成了什么（没改、没读到都是 nil），见 Edits.swift
    var delivery: HistoryDelivery = .legacy
    var needsPasteRecovery: Bool { delivery == .notSent }
}

enum History {
    static let limit = 200
    static var url: URL { Settings.dir.appendingPathComponent("history.json") }
    private(set) static var items: [HistoryEntry] = load()   // 新的在前

    private static func load() -> [HistoryEntry] {
        if !FileManager.default.fileExists(atPath: url.path) {
            let old = importLegacyLog()
            if !old.isEmpty { write(old) }
            return old
        }
        guard let data = try? Data(contentsOf: url),
              let arr = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return [] }
        return arr.compactMap { j in
            guard let text = j["text"] as? String, let t = j["time"] as? Double else { return nil }
            var delivery = (j["delivery"] as? String).flatMap(HistoryDelivery.init(rawValue:))
                ?? (j["needsPasteRecovery"] as? Bool == true ? .notSent : .legacy)
            if delivery == .waiting { delivery = .notSent }  // 等待中的轮次还没有调用宿主。
            return HistoryEntry(id: (j["id"] as? String).flatMap(UUID.init(uuidString:)) ?? UUID(),
                                text: text, date: Date(timeIntervalSince1970: t),
                                seconds: j["seconds"] as? Double ?? 0, app: j["app"] as? String ?? "", audio: j["audio"] as? String,
                                edited: j["edited"] as? String, delivery: delivery)
        }
    }

    /// v0.1 没有存历史，只在日志里记了识别结果；第一次启动时从旧日志里捞回来
    private static func importLegacyLog() -> [HistoryEntry] {
        let log = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/ITXVoice.log")
        guard let text = try? String(contentsOf: log, encoding: .utf8) else { return [] }
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
        let year = Calendar.current.component(.year, from: Date())
        var secs: [String: Double] = [:]
        var out: [HistoryEntry] = []
        for line in text.split(separator: "\n") {
            let parts = line.split(separator: " ", maxSplits: 4).map(String.init)
            guard parts.count == 5 else { continue }
            if parts[2] == "送出", parts[4].hasPrefix("时长 ") {
                secs[parts[3]] = Double(parts[4].dropFirst(3).prefix { $0 != "s" })
            } else if parts[2] == "结果", let i = parts[4].firstIndex(of: "："), parts[4].hasPrefix("松开后") {
                let t = String(parts[4][parts[4].index(after: i)...]).trimmingCharacters(in: .whitespaces)
                guard !t.isEmpty, var d = f.date(from: "\(year)-\(parts[0]) \(parts[1])") else { continue }
                if d > Date() { d = Calendar.current.date(byAdding: .year, value: -1, to: d) ?? d }
                out.append(HistoryEntry(text: t, date: d, seconds: secs[parts[3]] ?? 0, app: ""))
            }
        }
        Log.w("从旧日志里找回 \(out.count) 条识别记录")
        return Array(out.reversed().prefix(limit))
    }

    private static let writeQueue = DispatchQueue(label: "com.newbaselab.nbime.history.write", qos: .utility)

    private static func save() {
        let snapshot = items
        let targetURL = url
        writeQueue.async {
            write(snapshot, to: targetURL)
        }
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: .historyChanged, object: nil)
        }
    }

    private static func write(_ items: [HistoryEntry], to targetURL: URL = url) {
        let arr: [[String: Any]] = items.map {
            var j: [String: Any] = ["text": $0.text, "time": $0.date.timeIntervalSince1970, "seconds": $0.seconds, "app": $0.app]
            j["id"] = $0.id.uuidString
            if $0.delivery != .legacy { j["delivery"] = $0.delivery.rawValue }
            if $0.needsPasteRecovery { j["needsPasteRecovery"] = true }
            j["audio"] = $0.audio
            j["edited"] = $0.edited
            return j
        }
        if let d = try? JSONSerialization.data(withJSONObject: arr, options: [.prettyPrinted]) {
            try? d.write(to: targetURL, options: .atomic)
        }
    }

    static func add(_ e: HistoryEntry) {
        let index = items.firstIndex { $0.date <= e.date } ?? items.endIndex
        items.insert(e, at: index)
        if items.count > limit { items.removeLast(items.count - limit) }
        save()
    }

    static func canRetype(_ entry: HistoryEntry) -> Bool {
        entry.delivery.canRetype && items.first(where: { $0.id == entry.id })?.delivery == entry.delivery
    }

    static func markDelivery(_ id: UUID, _ delivery: HistoryDelivery) {
        guard let index = items.firstIndex(where: { $0.id == id }), items[index].delivery != delivery else { return }
        items[index].delivery = delivery
        save()
    }

    /// 按录音文件名找到那一条，记下改成了什么
    static func markEdited(audio: String, final: String) {
        guard let i = items.firstIndex(where: { $0.audio == audio }) else { return }
        items[i].edited = final
        save()
    }

    static func clear() {
        items = []
        save()
    }

    /// 「今天 15:13」「昨天 09:02」「10月21日 18:40」
    static func when(_ d: Date) -> String {
        let cal = Calendar.current
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        if cal.isDateInToday(d) { return "今天 " + f.string(from: d) }
        if cal.isDateInYesterday(d) { return "昨天 " + f.string(from: d) }
        f.dateFormat = "M月d日 HH:mm"
        return f.string(from: d)
    }
}
