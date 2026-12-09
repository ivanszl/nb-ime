// 同时在识别或润色的几轮按开始顺序投递。只有已核实的上一次插入可以移动下一轮的原始锚点。
import Cocoa

final class DictationDeliveryOrder {
    enum Outcome {
        case skipped, notSent, unconfirmed
        case confirmed(value: String, caret: Int)
    }

    enum Decision {
        case deliver(PasteFocus?)
        case retain
    }

    private final class Round {
        let id: UUID
        let predecessor: UUID?
        var destination: PasteFocus?
        var previousInsert: (native: NativeTextDelivery, value: String, caret: Int)?
        var uncertainEditor = false
        var submitted = false
        var action: ((Decision) -> Void)?
        var deadline: TimeInterval?

        init(_ id: UUID, predecessor: UUID?, destination: PasteFocus?) {
            self.id = id
            self.predecessor = predecessor
            self.destination = destination
        }

        func sharesEditor(with other: Round) -> Bool {
            guard let a = destination, let b = other.destination, a.target == b.target,
                  let first = a.element, let second = b.element else { return false }
            return CFEqual(first, second)
        }
    }

    private var rounds: [Round] = []
    private var lastStarted: UUID?
    private let now: () -> TimeInterval
    private let later: PasteDelivery.Later

    init(now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
         later: @escaping PasteDelivery.Later = { delay, work in DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work) }) {
        self.now = now
        self.later = later
    }

    func contains(_ id: UUID) -> Bool { rounds.contains { $0.id == id } }

    func begin(_ id: UUID, destination: PasteFocus?) {
        guard !contains(id) else { return }
        rounds.append(Round(id, predecessor: rounds.isEmpty ? nil : lastStarted, destination: destination))
        lastStarted = id
    }

    func ready(_ id: UUID, deliver: @escaping (Decision) -> Void) {
        guard let round = rounds.first(where: { $0.id == id }), !round.submitted else { return }
        round.submitted = true
        round.action = deliver
        if rounds.first === round {
            dispatchFirst()
        } else {
            round.deadline = now() + 4
            later(4) { [weak self, weak round] in
                guard let self, let round, round.action != nil else { return }
                self.retain(round)
            }
        }
    }

    func finish(_ id: UUID, _ outcome: Outcome) {
        guard let i = rounds.firstIndex(where: { $0.id == id }) else { return }
        let completed = rounds.remove(at: i)
        switch outcome {
        case let .confirmed(value, caret):
            if i < rounds.count, rounds[i].predecessor == id, completed.sharesEditor(with: rounds[i]),
               let native = completed.destination?.native as? NativeTextDelivery {
                rounds[i].previousInsert = (native, value, caret)
            }
        case .unconfirmed:
            // 原生直写结果未知时，已同时开录的同一输入框不应继续写；
            // 剪贴板粘贴由 Paster 自身串行排队，不阻断连续输入。
            if completed.destination?.native != nil {
                for successor in rounds[i...] where completed.sharesEditor(with: successor) {
                    successor.uncertainEditor = true
                }
            }
        case .skipped, .notSent:
            break
        }
        if i == 0, rounds.first?.action != nil {
            later(0) { [weak self] in self?.dispatchFirst() }
        }
    }

    private func dispatchFirst() {
        guard let round = rounds.first, let action = round.action else { return }
        if round.uncertainEditor || round.deadline.map({ now() >= $0 }) == true {
            retain(round)
            return
        }
        if let previous = round.previousInsert {
            guard var next = round.destination, let original = next.native as? NativeTextDelivery,
                  let following = original.following(previous.native, confirmedValue: previous.value, caret: previous.caret) else {
                retain(round)
                return
            }
            next.native = following
            round.destination = next
            round.previousInsert = nil
        }
        round.action = nil
        action(.deliver(round.destination))
    }

    private func retain(_ round: Round) {
        guard let action = round.action else { return }
        round.action = nil
        finish(round.id, .notSent)
        action(.retain)
    }
}
