import Foundation

@main struct MouseReportBufferTest {
    private static let packetSize = 121
    private static let defaultLimit = 128
    private typealias ExpectedReport = (data: Data, time: TimeInterval)

    // Explicit failures remain enabled in both -O and -Onone builds.
    private static func expect(
        _ condition: @autoclosure () -> Bool,
        _ message: String,
        file: StaticString = #file,
        line: UInt = #line
    ) {
        if !condition() {
            fatalError(message, file: file, line: line)
        }
    }

    private static func expectTime(_ actual: TimeInterval, _ expected: TimeInterval, _ context: String) {
        expect(actual.bitPattern == expected.bitPattern, "\(context): timestamp was not preserved exactly")
    }

    private static func packet(_ identifier: Int = 0, index: UInt8? = nil) -> Data {
        var bytes = Data(repeating: UInt8(truncatingIfNeeded: identifier), count: packetSize)
        bytes[0] = 0xa5
        bytes[1] = 0x77
        bytes[2] = 0x41
        bytes[3] = 0x80
        bytes[4] = index ?? UInt8(identifier % 89)
        // Give even large loops distinct payloads, rather than repeating every 256 packets.
        for offset in 0..<4 {
            bytes[5 + offset] = UInt8(truncatingIfNeeded: identifier >> (offset * 8))
        }
        return bytes
    }

    private static func expectBatch(
        _ batch: MouseReportBatch,
        reports: [ExpectedReport],
        overflowed: Bool = false,
        lastTime: TimeInterval,
        context: String
    ) {
        expect(batch.overflowed == overflowed, "\(context): incorrect overflow flag")
        expectTime(batch.lastReportTime, lastTime, "\(context) batch lastReportTime")
        expect(batch.reports.count == reports.count, "\(context): incorrect report count")
        for (offset, expected) in reports.enumerated() {
            expect(batch.reports[offset].data == expected.data, "\(context): report \(offset) bytes/order changed")
            expectTime(batch.reports[offset].time, expected.time, "\(context) report \(offset)")
        }
    }

    private static func expectNoUpdates(_ buffer: MouseReportBuffer, lastTime: TimeInterval) {
        expect(!buffer.hasUpdates, "empty buffer must not advertise updates")
        expectTime(buffer.lastReportTime, lastTime, "empty buffer lastReportTime")
    }

    private static func expectReset(_ buffer: MouseReportBuffer) {
        expectNoUpdates(buffer, lastTime: 0)
        expectBatch(buffer.drain(), reports: [], lastTime: 0, context: "drain after reset")
        expectNoUpdates(buffer, lastTime: 0)
    }

    private static func fill(
        _ buffer: MouseReportBuffer,
        count: Int,
        origin: TimeInterval,
        firstID: Int = 0
    ) -> [ExpectedReport] {
        var expected: [ExpectedReport] = []
        for offset in 0..<count {
            let bytes = packet(firstID + offset)
            let time = origin + Double(offset) * 0.125
            expect(buffer.append(bytes, at: time), "valid report \(offset) was rejected while filling")
            expect(buffer.hasUpdates, "accepted report must advertise updates")
            expectTime(buffer.lastReportTime, time, "fill lastReportTime")
            expected.append((bytes, time))
        }
        return expected
    }

    private static func invalidPackets() -> [(String, Data)] {
        let good = packet()
        var cases: [(String, Data)] = []
        for length in [0, 1, 2, 3, 4, 5, 7, 120, 122, 242, 4096] {
            var bytes = Data(repeating: 0, count: length)
            for offset in 0..<min(length, packetSize) {
                bytes[offset] = good[offset]
            }
            cases.append(("length \(length)", bytes))
        }
        for offset in 0..<3 {
            for value in 0...255 where UInt8(value) != good[offset] {
                var bytes = good
                bytes[offset] = UInt8(value)
                cases.append(("header[\(offset)]=\(value)", bytes))
            }
        }
        for index in 89...255 {
            cases.append(("index \(index)", packet(index: UInt8(index))))
        }
        return cases
    }

    private static func testDrainClearsReportsButKeepsTime() {
        let buffer = MouseReportBuffer()
        expect(buffer.maximumPackets == defaultLimit, "default capacity must be 128")
        expectNoUpdates(buffer, lastTime: 0)
        expectBatch(buffer.drain(), reports: [], lastTime: 0, context: "initial empty drain")

        let expected = fill(buffer, count: 3, origin: 10)
        let lastTime = expected[2].time
        let batch = buffer.drain()
        expectBatch(batch, reports: expected, lastTime: lastTime, context: "normal drain")
        expectNoUpdates(buffer, lastTime: lastTime)
        for _ in 0..<3 {
            expectBatch(buffer.drain(), reports: [], lastTime: lastTime, context: "repeated empty drain")
            expectNoUpdates(buffer, lastTime: lastTime)
        }
        let fresh = packet(100, index: 88)
        expect(buffer.append(fresh, at: 11), "drained buffer cannot accept a new report")
        expect(buffer.hasUpdates, "fresh report after drain must advertise updates")
        expectBatch(buffer.drain(), reports: [(fresh, 11)], lastTime: 11, context: "reuse after drain")
        expectNoUpdates(buffer, lastTime: 11)
        expectBatch(batch, reports: expected, lastTime: lastTime, context: "previous batch remains independent")
    }

    private static func testInvalidReportsNeverUpdateState() {
        let invalid = invalidPackets()
        expect(invalid.count == 943, "invalid-input matrix unexpectedly changed")
        let buffer = MouseReportBuffer()

        func rejectAll(_ phase: String, reports: [ExpectedReport], overflowed: Bool = false) {
            let lastTime = buffer.lastReportTime
            let hadUpdates = buffer.hasUpdates
            for (offset, entry) in invalid.enumerated() {
                let (label, bytes) = entry
                let time = offset.isMultiple(of: 2) ? -10_000.0 : 1_000_000.0
                expect(!buffer.append(bytes, at: time), "\(phase): accepted invalid \(label)")
                expectTime(buffer.lastReportTime, lastTime, "\(phase), invalid \(label)")
                expect(buffer.hasUpdates == hadUpdates, "\(phase): invalid input changed hasUpdates")
            }
            expectBatch(buffer.drain(), reports: reports, overflowed: overflowed,
                        lastTime: lastTime, context: "invalid reports while \(phase)")
            expectNoUpdates(buffer, lastTime: lastTime)
        }

        rejectAll("empty", reports: [])
        let pending = fill(buffer, count: 2, origin: 10)
        rejectAll("pending", reports: pending)
        rejectAll("already drained", reports: [])
        let full = fill(buffer, count: defaultLimit, origin: 20, firstID: 200)
        // Invalid reports at capacity must not trigger overflow or discard valid reports.
        rejectAll("exactly full", reports: full)
        _ = fill(buffer, count: defaultLimit, origin: 100, firstID: 400)
        expect(!buffer.append(packet(600), at: 200), "overflow-triggering report was accepted")
        rejectAll("overflowed", reports: [], overflowed: true)
        _ = fill(buffer, count: 1, origin: 300)
        buffer.reset()
        rejectAll("reset", reports: [])
        expectReset(buffer)
    }

    private static func testExactTimestampsAndArrivalOrder() {
        let buffer = MouseReportBuffer()
        let times: [TimeInterval] = [
            0, Double.leastNonzeroMagnitude,
            0.1.nextDown, 0.1, 0.1.nextUp,
            0.8.nextDown, 0.8, 0.8, 0.8.nextUp,
            12345.6789012345, 1_000_000_000.125.nextUp,
        ]
        var expected: [ExpectedReport] = []
        for (offset, time) in times.enumerated() {
            let bytes = packet(offset, index: offset.isMultiple(of: 2) ? 0 : 88)
            expect(buffer.append(bytes, at: time), "timestamp test rejected report \(offset)")
            expect(buffer.hasUpdates, "timestamp test lost a pending report")
            expectTime(buffer.lastReportTime, time, "timestamp test append \(offset)")
            expected.append((bytes, time))
        }
        let lastTime = times[times.count - 1]
        let snapshot = buffer.drain()
        expectBatch(snapshot, reports: expected, lastTime: lastTime, context: "exact timestamps and order")
        expectNoUpdates(buffer, lastTime: lastTime)
        _ = fill(buffer, count: 4, origin: lastTime + 1, firstID: 1000)
        buffer.reset()
        expectReset(buffer)
        expectBatch(snapshot, reports: expected, lastTime: lastTime, context: "snapshot after append/reset")
    }

    private static func testDefaultCapacityIsInclusive() {
        let buffer = MouseReportBuffer()
        expect(buffer.maximumPackets == 128, "default report capacity changed")
        for cycle in 0..<2 {
            let expected = fill(buffer, count: 128, origin: Double(cycle) * 32, firstID: cycle * 128)
            let lastTime = expected[127].time
            let batch = buffer.drain()
            expectBatch(batch, reports: expected, lastTime: lastTime, context: "exactly 128 reports")
            let byteCount = batch.reports.reduce(0) { $0 + $1.data.count }
            expect(byteCount == 15_488, "full batch must contain exactly 128 * 121 bytes")
            expectNoUpdates(buffer, lastTime: lastTime)
        }
    }

    private static func testOverflowDropsSegmentUntilDrainAndRecovers() {
        let buffer = MouseReportBuffer()
        for cycle in 0..<3 {
            let origin = Double(cycle) * 1000
            _ = fill(buffer, count: defaultLimit, origin: origin, firstID: cycle * 200)
            let overflowTime = origin + 32
            expect(!buffer.append(packet(10_000 + cycle), at: overflowTime), "129th report must overflow")
            expect(buffer.hasUpdates, "overflow without reports must still advertise updates")
            expectTime(buffer.lastReportTime, overflowTime, "overflow-triggering report")
            var lastTime = overflowTime
            for offset in 1...8 {
                lastTime = overflowTime + Double(offset) * 0.125
                expect(!buffer.append(packet(20_000 + offset), at: lastTime), "overflow resumed before drain")
                expect(buffer.hasUpdates, "blocked append lost pending overflow notification")
                expectTime(buffer.lastReportTime, lastTime, "valid but blocked report")
                expect(!buffer.append(packet(index: 89), at: lastTime + 100), "blocked invalid report accepted")
                expectTime(buffer.lastReportTime, lastTime, "invalid report during overflow")
            }
            // Neither the original 128 reports nor the trigger/blocked reports may escape.
            expectBatch(buffer.drain(), reports: [], overflowed: true,
                        lastTime: lastTime, context: "whole overflowed segment discarded")
            expectNoUpdates(buffer, lastTime: lastTime)
            for _ in 0..<3 {
                expectBatch(buffer.drain(), reports: [], lastTime: lastTime, context: "overflow reported only once")
                expectNoUpdates(buffer, lastTime: lastTime)
            }
            let fresh = packet(30_000 + cycle)
            expect(buffer.append(fresh, at: lastTime + 1), "drain did not release overflow latch")
            expect(buffer.hasUpdates, "recovered report must advertise updates")
            expectBatch(buffer.drain(), reports: [(fresh, lastTime + 1)],
                        lastTime: lastTime + 1, context: "clean post-overflow segment")
            expectNoUpdates(buffer, lastTime: lastTime + 1)
        }
    }

    private static func testConfiguredSmallCapacities() {
        for limit in [1, 2, 7] {
            let buffer = MouseReportBuffer(maximumPackets: limit)
            expect(buffer.maximumPackets == limit, "configured capacity was not retained")
            let expected = fill(buffer, count: limit, origin: 0)
            expectBatch(buffer.drain(), reports: expected, lastTime: expected[limit - 1].time,
                        context: "configured capacity \(limit), inclusive bound")
            _ = fill(buffer, count: limit, origin: 10)
            expect(!buffer.append(packet(100), at: 20), "configured capacity \(limit) was exceeded")
            expect(!buffer.append(packet(101), at: 21), "small overflow latch did not block")
            expectBatch(buffer.drain(), reports: [], overflowed: true,
                        lastTime: 21, context: "configured capacity \(limit), overflow")
            let fresh = packet(102)
            expect(buffer.append(fresh, at: 22), "small capacity failed to recover after drain")
            expectBatch(buffer.drain(), reports: [(fresh, 22)], lastTime: 22, context: "small-capacity recovery")
            expectNoUpdates(buffer, lastTime: 22)
        }
    }

    private static func testResetClearsEveryState() {
        for state in ["empty", "pending", "full", "overflowed", "drained"] {
            let buffer = MouseReportBuffer()
            switch state {
            case "pending":
                _ = fill(buffer, count: 3, origin: 100)
            case "full", "overflowed":
                _ = fill(buffer, count: defaultLimit, origin: 100)
                if state == "overflowed" {
                    expect(!buffer.append(packet(1000), at: 200), "reset-overflow setup failed")
                    expect(!buffer.append(packet(1001), at: 201), "reset-blocked setup failed")
                }
            case "drained":
                let expected = fill(buffer, count: 2, origin: 100)
                expectBatch(buffer.drain(), reports: expected, lastTime: 100.125, context: "reset-drained setup")
            default:
                expectNoUpdates(buffer, lastTime: 0)
            }
            // In particular, reset must release overflow without requiring a prior drain.
            buffer.reset()
            expectReset(buffer)
            buffer.reset()
            expectReset(buffer)
            expect(buffer.maximumPackets == defaultLimit, "reset changed configured capacity")
            let fresh = packet(2000, index: 88)
            expect(buffer.append(fresh, at: 0), "cannot restart with a fresh clock after resetting \(state)")
            expect(buffer.hasUpdates, "time-zero restart must still advertise updates")
            expectBatch(buffer.drain(), reports: [(fresh, 0)], lastTime: 0, context: "restart after resetting \(state)")
            let full = fill(buffer, count: defaultLimit, origin: 1)
            expectBatch(buffer.drain(), reports: full, lastTime: full[defaultLimit - 1].time,
                        context: "full capacity restored after resetting \(state)")
        }
    }

    private static func testTenThousandReportsWhileConsumerBlocked() {
        let buffer = MouseReportBuffer()
        _ = fill(buffer, count: defaultLimit, origin: 0)
        expect(!buffer.append(packet(128), at: 16), "blocked-consumer overflow setup failed")
        var lastTime: TimeInterval = 16
        // Simulate a stalled consumer: no drain/reset during any of these 10,000 appends.
        // Check the public backlog contract, without private-field reflection or flaky RSS limits.
        for attempt in 0..<10_000 {
            lastTime = 32 + Double(attempt) * 0.125
            expect(!buffer.append(packet(1000 + attempt), at: lastTime), "blocked consumer accumulated report \(attempt)")
            expect(buffer.hasUpdates, "blocked consumer lost overflow notification at \(attempt)")
            expectTime(buffer.lastReportTime, lastTime, "blocked consumer append \(attempt)")
            expect(buffer.maximumPackets == defaultLimit, "blocked consumer expanded its capacity")
            if attempt.isMultiple(of: 127) {
                expect(!buffer.append(Data(), at: lastTime + 100_000), "blocked consumer accepted empty report")
                expectTime(buffer.lastReportTime, lastTime, "blocked consumer invalid report")
            }
        }
        let overflow = buffer.drain()
        expectBatch(overflow, reports: [], overflowed: true, lastTime: lastTime, context: "10000 blocked appends")
        expectNoUpdates(buffer, lastTime: lastTime)
        expectBatch(buffer.drain(), reports: [], lastTime: lastTime, context: "blocked overflow notification consumed")
        let recovered = fill(buffer, count: defaultLimit, origin: lastTime + 1, firstID: 20_000)
        let batch = buffer.drain()
        expectBatch(batch, reports: recovered, lastTime: recovered[defaultLimit - 1].time,
                    context: "bounded full batch after blocked recovery")
        expect(batch.reports.count <= 128, "recovered backlog exceeded 128 reports")
        expect(batch.reports.reduce(0) { $0 + $1.data.count } <= 15_488, "recovered payload exceeded its bound")
        expectNoUpdates(buffer, lastTime: recovered[defaultLimit - 1].time)
        print("  stress: 10000 blocked valid appends rejected without an intervening drain; recovered capacity 128")
    }

    private static func expectGateState(
        _ gate: MouseDeliveryGate,
        pendingAt: TimeInterval?,
        acknowledgedAt: TimeInterval,
        context: String
    ) {
        expect(gate.pendingAt?.bitPattern == pendingAt?.bitPattern, "\(context): incorrect pending delivery time")
        expectTime(gate.acknowledgedAt, acknowledgedAt, "\(context) acknowledged observation time")
    }

    private static func testGateDelayedAckRequiresTailTick() {
        let inbox = MouseReportBuffer()
        let gate = MouseDeliveryGate()
        let stream = MouseStream()
        let bytes = packet(100)
        let queuedAt: TimeInterval = 100.1
        let mainAvailableAt: TimeInterval = 102
        expect(inbox.append(bytes, at: 100), "delayed-ACK report setup failed")
        expect(gate.shouldDeliver(hasUpdates: inbox.hasUpdates, lastReportTime: inbox.lastReportTime),
               "initial report must be delivered")
        let queuedBatch = inbox.drain()
        gate.begin(at: queuedAt)
        expectGateState(gate, pendingAt: queuedAt, acknowledgedAt: 0, context: "queued at 100.1")
        expectNoUpdates(inbox, lastTime: 100)
        expect(!gate.shouldDeliver(hasUpdates: false, lastReportTime: 100), "pending delivery must suppress a tail duplicate")

        // Main is blocked until 102, but processes the observation captured at 100.1.
        expect(mainAvailableAt - queuedAt > 1.3, "test must exceed the removed wall-clock cutoff")
        expectBatch(queuedBatch, reports: [(bytes, 100)], lastTime: 100, context: "delayed main delivery")
        for report in queuedBatch.reports {
            expect(stream.append(report.data, at: report.time), "delayed stream append failed")
        }
        expect(!stream.shouldFinish(at: queuedAt), "first captured observation must not finish the stream")
        gate.acknowledge()
        expectGateState(gate, pendingAt: nil, acknowledgedAt: queuedAt, context: "main ACK at wall time 102")
        expect(gate.shouldDeliver(hasUpdates: inbox.hasUpdates, lastReportTime: inbox.lastReportTime),
               "empty inbox still needs a tail tick after the delayed 100.1 ACK")
        let tail = inbox.drain()
        expectBatch(tail, reports: [], lastTime: 100, context: "empty tail delivery")
        gate.begin(at: mainAvailableAt)
        expectGateState(gate, pendingAt: 102, acknowledgedAt: queuedAt, context: "tail queued, not yet ACKed")
        expect(!gate.shouldDeliver(hasUpdates: false, lastReportTime: 100), "pending tail must not be queued twice")
        expect(stream.shouldFinish(at: mainAvailableAt), "102 tail tick must finish the idle stream")
        gate.acknowledge()
        expectGateState(gate, pendingAt: nil, acknowledgedAt: 102, context: "tail ACK")
        expect(!gate.shouldDeliver(hasUpdates: false, lastReportTime: 100), "tail delivery must stop after the 102 ACK")
    }

    private static func testGateNewReportDuringDelayedDelivery() {
        let inbox = MouseReportBuffer()
        let gate = MouseDeliveryGate()
        let stream = MouseStream()
        let first = packet(100)
        let second = packet(1019, index: 88)
        expect(inbox.append(first, at: 100), "first pending report setup failed")
        expect(gate.shouldDeliver(hasUpdates: inbox.hasUpdates, lastReportTime: inbox.lastReportTime), "first delivery missing")
        let firstBatch = inbox.drain()
        gate.begin(at: 100.1)
        expect(inbox.append(second, at: 101.9), "report arriving while main is blocked was rejected")
        expect(!gate.shouldDeliver(hasUpdates: inbox.hasUpdates, lastReportTime: inbox.lastReportTime),
               "new report must not queue another main delivery while the old one is pending")
        expectGateState(gate, pendingAt: 100.1, acknowledgedAt: 0, context: "new report awaits old ACK")
        expectBatch(firstBatch, reports: [(first, 100)], lastTime: 100, context: "old batch stays independent")
        expect(stream.append(firstBatch.reports[0].data, at: firstBatch.reports[0].time), "first stream append failed")
        expect(!stream.shouldFinish(at: 100.1), "old delivery must use its captured observation time")

        // Simulate the old delivery ACK arriving at wall time 102: it only ACKs 100.1.
        gate.acknowledge()
        expectGateState(gate, pendingAt: nil, acknowledgedAt: 100.1, context: "old delivery ACK with newer report waiting")
        expect(gate.shouldDeliver(hasUpdates: inbox.hasUpdates, lastReportTime: inbox.lastReportTime),
               "new 101.9 report must be delivered after the old ACK, not cut off by wall time 102")
        let newBatch = inbox.drain()
        expectBatch(newBatch, reports: [(second, 101.9)], lastTime: 101.9, context: "new report after delayed ACK")
        gate.begin(at: 102)
        expect(!gate.shouldDeliver(hasUpdates: false, lastReportTime: 101.9), "new pending delivery was duplicated")
        expect(stream.append(newBatch.reports[0].data, at: newBatch.reports[0].time), "new stream append failed")
        var expected = first
        expected.append(second)
        expect(stream.data == expected && stream.packetCount == 2, "waiting report was dropped or reordered")
        expect(!stream.shouldFinish(at: 102), "new 101.9 report must prevent premature stream completion at 102")
        gate.acknowledge()
        expectGateState(gate, pendingAt: nil, acknowledgedAt: 102, context: "new report ACK")
        expect(gate.shouldDeliver(hasUpdates: inbox.hasUpdates, lastReportTime: inbox.lastReportTime),
               "new report still needs its own idle tail after the 102 ACK")
        expectBatch(inbox.drain(), reports: [], lastTime: 101.9, context: "new report idle tail")
        gate.begin(at: 102.75)
        expect(stream.shouldFinish(at: 102.75), "new report must eventually finish on its own tail")
        gate.acknowledge()
        expectGateState(gate, pendingAt: nil, acknowledgedAt: 102.75, context: "new report tail ACK")
        expect(!gate.shouldDeliver(hasUpdates: false, lastReportTime: 101.9), "new report tail did not stop after ACK")
    }

    private static func testGatePendingDeliveryCannotBeDuplicated() {
        let gate = MouseDeliveryGate()
        expect(gate.shouldDeliver(hasUpdates: true, lastReportTime: 100), "pending test initial delivery missing")
        gate.begin(at: 100.1)
        for attempt in 0..<10_000 {
            let hasUpdates = attempt.isMultiple(of: 2)
            let lastReportTime: TimeInterval = attempt.isMultiple(of: 3) ? 0 : 100 + Double(attempt) * 0.125
            expect(!gate.shouldDeliver(hasUpdates: hasUpdates, lastReportTime: lastReportTime),
                   "pending delivery queued another main callback on poll \(attempt)")
            expectGateState(gate, pendingAt: 100.1, acknowledgedAt: 0, context: "pending poll \(attempt)")
        }
        gate.acknowledge()
        expectGateState(gate, pendingAt: nil, acknowledgedAt: 100.1, context: "release pending delivery")
        gate.acknowledge()
        expectGateState(gate, pendingAt: nil, acknowledgedAt: 100.1, context: "duplicate ACK is a no-op")
        expect(gate.shouldDeliver(hasUpdates: true, lastReportTime: 101.9), "ACK did not permit queued new data")
        expect(gate.shouldDeliver(hasUpdates: false, lastReportTime: 100), "ACK did not permit an outstanding idle tail")
    }

    private static func testGateIdleWithoutInputDoesNotDeliver() {
        let gate = MouseDeliveryGate()
        for _ in 0..<1024 {
            expect(!gate.shouldDeliver(hasUpdates: false, lastReportTime: 0), "no-input gate must remain idle")
            gate.acknowledge()
            expectGateState(gate, pendingAt: nil, acknowledgedAt: 0, context: "idle ACK without pending work")
        }
        // hasUpdates must work even when lastReportTime is zero; pendingAt == 0 is not nil.
        expect(gate.shouldDeliver(hasUpdates: true, lastReportTime: 0), "explicit updates at time zero were suppressed")
        gate.begin(at: 0)
        expectGateState(gate, pendingAt: 0, acknowledgedAt: 0, context: "time-zero pending delivery")
        expect(!gate.shouldDeliver(hasUpdates: true, lastReportTime: 0), "time-zero pending callback was duplicated")
        gate.acknowledge()
        expectGateState(gate, pendingAt: nil, acknowledgedAt: 0, context: "time-zero delivery ACK")
        expect(!gate.shouldDeliver(hasUpdates: false, lastReportTime: 0), "zero lastReportTime must not create idle tails")
        expect(gate.shouldDeliver(hasUpdates: true, lastReportTime: 0), "later explicit update was suppressed")
        gate.begin(at: 102)
        gate.acknowledge()
        for _ in 0..<1024 {
            expect(!gate.shouldDeliver(hasUpdates: false, lastReportTime: 0), "completed update with no input kept scheduling")
            expectGateState(gate, pendingAt: nil, acknowledgedAt: 102, context: "idle after completed update")
        }
    }

    private static func testGateAcknowledgedIdleBoundary() {
        let gate = MouseDeliveryGate()
        let lastReportTime: TimeInterval = 0.25
        let boundary: TimeInterval = 1.05
        expect(boundary - lastReportTime == 0.8, "gate boundary setup must represent exactly 0.8 seconds")
        expect(gate.shouldDeliver(hasUpdates: false, lastReportTime: lastReportTime), "unobserved report needs delivery")
        gate.begin(at: boundary.nextDown)
        gate.acknowledge()
        expect(gate.shouldDeliver(hasUpdates: false, lastReportTime: lastReportTime), "one ULP before idle boundary still needs a tail")
        expectGateState(gate, pendingAt: nil, acknowledgedAt: boundary.nextDown, context: "before acknowledged idle boundary")
        gate.begin(at: boundary)
        expectGateState(gate, pendingAt: boundary, acknowledgedAt: boundary.nextDown, context: "boundary awaits ACK")
        gate.acknowledge()
        expect(!gate.shouldDeliver(hasUpdates: false, lastReportTime: lastReportTime), "exactly 0.8 acknowledged seconds must stop tails")
        expect(gate.shouldDeliver(hasUpdates: true, lastReportTime: lastReportTime), "updates must override a completed idle tail")
        gate.begin(at: boundary.nextUp)
        gate.acknowledge()
        expect(!gate.shouldDeliver(hasUpdates: false, lastReportTime: lastReportTime), "one ULP after idle boundary must stay idle")
        gate.begin(at: 0.5)
        expectGateState(gate, pendingAt: 0.5, acknowledgedAt: boundary.nextUp, context: "older observation pending")
        gate.acknowledge()
        expectGateState(gate, pendingAt: nil, acknowledgedAt: boundary.nextUp, context: "ACK time never rewinds")
        expect(!gate.shouldDeliver(hasUpdates: false, lastReportTime: lastReportTime), "older ACK reactivated a completed tail")
    }

    private static func testGateContinuousSpeechAndFinalTail() {
        let inbox = MouseReportBuffer()
        let gate = MouseDeliveryGate()
        let stream = MouseStream()
        var lastReportTime: TimeInterval = 0
        for offset in 0..<2048 {
            lastReportTime = 100 + Double(offset) * 0.25
            let observationTime = lastReportTime + 0.125
            let previousAck = offset == 0 ? 0 : lastReportTime - 0.125
            let bytes = packet(offset)
            expect(inbox.append(bytes, at: lastReportTime), "continuous report rejected")
            expect(gate.shouldDeliver(hasUpdates: inbox.hasUpdates, lastReportTime: inbox.lastReportTime),
                   "continuous speech stopped scheduling at report \(offset)")
            let batch = inbox.drain()
            expectBatch(batch, reports: [(bytes, lastReportTime)], lastTime: lastReportTime, context: "continuous gate batch \(offset)")
            gate.begin(at: observationTime)
            expectGateState(gate, pendingAt: observationTime, acknowledgedAt: previousAck, context: "continuous report pending")
            expect(!gate.shouldDeliver(hasUpdates: true, lastReportTime: lastReportTime), "continuous pending callback duplicated")
            expect(stream.append(batch.reports[0].data, at: batch.reports[0].time), "continuous stream append failed")
            expect(!stream.shouldFinish(at: observationTime), "continuous speech finished before idle")
            gate.acknowledge()
            expectGateState(gate, pendingAt: nil, acknowledgedAt: observationTime, context: "continuous report ACK")
            expect(gate.shouldDeliver(hasUpdates: inbox.hasUpdates, lastReportTime: inbox.lastReportTime),
                   "latest continuous report must retain the ability to send a tail")
        }
        expect(stream.packetCount == 2048, "continuous gate lost stream packets")
        let tailTime = lastReportTime + 1
        expectBatch(inbox.drain(), reports: [], lastTime: lastReportTime, context: "continuous final tail batch")
        gate.begin(at: tailTime)
        expect(!gate.shouldDeliver(hasUpdates: false, lastReportTime: lastReportTime), "continuous final tail duplicated")
        expect(stream.shouldFinish(at: tailTime), "continuous speech did not finish after input stopped")
        gate.acknowledge()
        for _ in 0..<1024 {
            expect(!gate.shouldDeliver(hasUpdates: inbox.hasUpdates, lastReportTime: inbox.lastReportTime),
                   "continuous speech kept scheduling after final tail ACK")
            expectGateState(gate, pendingAt: nil, acknowledgedAt: tailTime, context: "continuous speech now idle")
        }
        expect(inbox.append(packet(3000), at: tailTime + 1), "new speech could not enter idle inbox")
        expect(gate.shouldDeliver(hasUpdates: inbox.hasUpdates, lastReportTime: inbox.lastReportTime), "idle gate did not restart for new speech")
        print("  gate stress: 10000 pending polls; 2048 continuous deliveries plus final ACKed tail")
    }

    static func main() {
        let tests: [(String, () -> Void)] = [
            ("drain clears reports and keeps lastReportTime", testDrainClearsReportsButKeepsTime),
            ("invalid reports preserve state (943 inputs x 6 states)", testInvalidReportsNeverUpdateState),
            ("arrival order, bit-exact timestamps, and independent batches", testExactTimestampsAndArrivalOrder),
            ("default 128-report bound is inclusive and reusable", testDefaultCapacityIsInclusive),
            ("overflow drops whole segment, reports once, and recovers after drain", testOverflowDropsSegmentUntilDrainAndRecovers),
            ("configured small capacities and overflow recovery", testConfiguredSmallCapacities),
            ("reset fully clears five states and restores full capacity", testResetClearsEveryState),
            ("10000 blocked-consumer appends remain bounded", testTenThousandReportsWhileConsumerBlocked),
            ("gate delayed 100.1 ACK at 102 still requires an empty tail tick", testGateDelayedAckRequiresTailTick),
            ("gate preserves report 101.9 arriving before old 100.1 ACK", testGateNewReportDuringDelayedDelivery),
            ("gate suppresses 10000 duplicate pending deliveries", testGatePendingDeliveryCannotBeDuplicated),
            ("gate stays idle without input and handles time-zero pending work", testGateIdleWithoutInputDoesNotDeliver),
            ("gate acknowledged 0.8-second boundary and monotonic ACK", testGateAcknowledgedIdleBoundary),
            ("gate handles continuous speech, final tail ACK, and restart", testGateContinuousSpeechAndFinalTail),
        ]
        for (name, test) in tests {
            test()
            print("PASS: \(name)")
        }
        print("MouseReportBuffer tests passed (\(tests.count) suites)")
    }
}
