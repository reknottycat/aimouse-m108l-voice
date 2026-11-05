import Foundation

struct TimedMouseReport {
    let data: Data
    let time: TimeInterval
}

struct MouseReportBatch {
    let reports: [TimedMouseReport]
    let overflowed: Bool
    let lastReportTime: TimeInterval
}

// Confined to the HID queue. A stalled UI must never build an unbounded backlog.
final class MouseReportBuffer {
    let maximumPackets: Int
    private var reports: [TimedMouseReport] = []
    private var overflowed = false
    private(set) var lastReportTime: TimeInterval = 0
    var hasUpdates: Bool { !reports.isEmpty || overflowed }

    init(maximumPackets: Int = 128) {
        precondition(maximumPackets > 0)
        self.maximumPackets = maximumPackets
    }

    @discardableResult
    func append(_ data: Data, at time: TimeInterval) -> Bool {
        guard MouseStream.isValid(data) else { return false }
        lastReportTime = time
        guard !overflowed else { return false }
        guard reports.count < maximumPackets else {
            // Do not splice incomplete speech into a seemingly valid transcript.
            reports.removeAll(keepingCapacity: true)
            overflowed = true
            return false
        }
        reports.append(TimedMouseReport(data: data, time: time))
        return true
    }

    func drain() -> MouseReportBatch {
        let batch = MouseReportBatch(reports: reports, overflowed: overflowed, lastReportTime: lastReportTime)
        reports = []
        overflowed = false
        return batch
    }

    func reset() {
        reports.removeAll(keepingCapacity: false)
        overflowed = false
        lastReportTime = 0
    }
}

// Tracks the observation time actually processed by the main thread, not wall
// time. Otherwise a delayed final delivery could suppress its own idle tail.
final class MouseDeliveryGate {
    private(set) var pendingAt: TimeInterval?
    private(set) var acknowledgedAt: TimeInterval = 0

    func shouldDeliver(hasUpdates: Bool, lastReportTime: TimeInterval) -> Bool {
        pendingAt == nil && (hasUpdates || (lastReportTime > 0 && acknowledgedAt - lastReportTime < 0.8))
    }

    func begin(at time: TimeInterval) {
        precondition(pendingAt == nil)
        pendingAt = time
    }

    func acknowledge() {
        guard let time = pendingAt else { return }
        acknowledgedAt = max(acknowledgedAt, time)
        pendingAt = nil
    }
}
