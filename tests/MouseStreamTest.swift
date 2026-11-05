import Foundation

@main struct MouseStreamTest {
    private static let packetSize = 121
    private static let packetLimit = 4200

    // Unlike assert, these checks also run in release (-O) test binaries.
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

    private struct State {
        let data: Data
        let packetCount: Int
        let lastTime: TimeInterval

        init(_ stream: MouseStream) {
            data = stream.data
            packetCount = stream.packetCount
            lastTime = stream.lastTime
        }
    }

    private static func expectUnchanged(_ stream: MouseStream, _ state: State, _ context: String) {
        expect(stream.data == state.data, "\(context): buffered bytes changed")
        expect(stream.packetCount == state.packetCount, "\(context): packet count changed")
        expect(stream.lastTime == state.lastTime, "\(context): lastTime changed")
    }

    private static func expectEmpty(_ stream: MouseStream) {
        expect(stream.data.isEmpty, "reset must clear buffered bytes")
        expect(stream.packetCount == 0, "reset must clear the packet count")
        expect(stream.lastTime == 0, "reset must clear lastTime")
        for time in [0.0, 0.8, 1_000_000.0] {
            expect(!stream.shouldFinish(at: time), "an empty stream must never finish")
        }
    }

    private static func packet(index: UInt8 = 0, marker: UInt8 = 0) -> Data {
        var bytes = Data(repeating: marker, count: packetSize)
        bytes[0] = 0xa5
        bytes[1] = 0x77
        bytes[2] = 0x41
        bytes[3] = 0x80
        bytes[4] = index
        return bytes
    }

    private static func invalidPackets() -> [(String, Data)] {
        let good = packet()
        var cases: [(String, Data)] = []
        // Include truncated headers, a truncated payload, and oversized reports.
        for length in [0, 1, 2, 3, 4, 5, 7, 120, 122, 242, 4096] {
            var bytes = Data(repeating: 0, count: length)
            for offset in 0..<min(length, packetSize) {
                bytes[offset] = good[offset]
            }
            cases.append(("length \(length)", bytes))
        }
        // Each header byte must be validated independently, not just all-zero headers.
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

    private static func testInvalidPacketsPreserveState() {
        let stream = MouseStream()
        let invalid = invalidPackets()
        expect(invalid.count == 943, "invalid-input matrix unexpectedly changed")

        func rejectAll(_ phase: String) {
            let before = State(stream)
            for (offset, entry) in invalid.enumerated() {
                let (label, bytes) = entry
                // Invalid reports must neither rewind nor extend the idle deadline.
                let time = offset.isMultiple(of: 2) ? -100.0 : 10_000.0
                expect(!stream.append(bytes, at: time), "\(phase): accepted \(label)")
                expectUnchanged(stream, before, "\(phase), \(label)")
            }
        }

        rejectAll("empty")
        expectEmpty(stream)
        expect(stream.append(packet(index: 0, marker: 1), at: 10), "index 0 must be accepted")
        expect(stream.append(packet(index: 88, marker: 2), at: 10.25), "index 88 must be accepted")
        rejectAll("active")
        expect(!stream.shouldFinish(at: 11), "invalid reports caused early completion")
        expect(stream.shouldFinish(at: 11.125), "invalid reports postponed idle completion")
        stream.reset()
        rejectAll("after reset")
        expectEmpty(stream)
        expect(stream.append(packet(index: 88), at: 0), "invalid reports poisoned a new segment")
        expect(stream.packetCount == 1 && stream.lastTime == 0, "new segment has stale state")
    }

    private static func testValidPacketsPreserveBytes() {
        let stream = MouseStream()
        var expected = Data()
        for (offset, index) in [UInt8(0), 1, 87, 88].enumerated() {
            let bytes = packet(index: index, marker: UInt8(offset * 73))
            let time = Double(offset) * 0.25
            expect(stream.append(bytes, at: time), "valid packet \(offset) was rejected")
            expected.append(bytes)
            expect(stream.data == expected, "packet contents or ordering changed")
            expect(stream.data.count == (offset + 1) * packetSize, "incorrect buffered byte count")
            expect(stream.packetCount == offset + 1, "incorrect accepted packet count")
            expect(stream.lastTime == time, "lastTime must track the latest accepted packet")
        }
    }

    private static func testShortSegmentReset() {
        let stream = MouseStream()
        // A one- or two-packet segment may be discarded by the caller after idle.
        // MouseStream itself does not automatically discard short segments.
        for count in [1, 2] {
            var expected = Data()
            for offset in 0..<count {
                let bytes = packet(marker: UInt8(count * 10 + offset))
                expect(stream.append(bytes, at: 100 + Double(offset) * 0.25), "short append failed")
                expected.append(bytes)
            }
            let before = State(stream)
            expect(!stream.shouldFinish(at: stream.lastTime + 0.75), "short segment finished early")
            expect(stream.shouldFinish(at: stream.lastTime + 0.875), "short segment did not finish")
            expectUnchanged(stream, before, "short-segment idle observation")
            expect(stream.data == expected, "short-segment bytes were lost before reset")
            stream.reset()
            expectEmpty(stream)
        }
        let fresh = packet(index: 88, marker: 0xee)
        expect(stream.append(fresh, at: 0), "cannot restart after discarding short segments")
        expect(stream.data == fresh && stream.packetCount == 1, "short-segment bytes leaked into restart")
        expect(!stream.shouldFinish(at: 0.75), "old short-segment deadline survived reset")
    }

    private static func testIdleBoundary() {
        let stream = MouseStream()
        let boundary: TimeInterval = 0.8
        expect(!stream.shouldFinish(at: boundary), "empty stream finished at idle boundary")
        // A zero origin avoids rounding (lastTime + 0.8) back below the boundary.
        expect(stream.append(packet(), at: 0), "boundary setup failed")
        let before = State(stream)
        expect(!stream.shouldFinish(at: boundary.nextDown), "finished one ULP before 0.8 seconds")
        expect(stream.shouldFinish(at: boundary), "must finish at exactly 0.8 seconds")
        expect(stream.shouldFinish(at: boundary.nextUp), "must finish one ULP after 0.8 seconds")
        expectUnchanged(stream, before, "idle-boundary observations")

        // An accepted packet moves the deadline; an invalid packet near it does not.
        expect(stream.append(packet(index: 88), at: 0.25), "deadline refresh append failed")
        expect(!stream.shouldFinish(at: boundary), "accepted packet did not refresh idle deadline")
        let refreshed = State(stream)
        expect(!stream.append(packet(index: 89), at: 1), "invalid near-deadline packet was accepted")
        expectUnchanged(stream, refreshed, "invalid near-deadline packet")
        expect(!stream.shouldFinish(at: 1), "refreshed deadline fired early")
        let refreshedBoundary: TimeInterval = 1.05
        expect(refreshedBoundary - 0.25 == boundary, "nonzero-origin boundary must be exact")
        expect(!stream.shouldFinish(at: refreshedBoundary.nextDown), "refreshed deadline fired one ULP early")
        expect(stream.shouldFinish(at: refreshedBoundary), "invalid packet extended the refreshed deadline")
        expect(stream.shouldFinish(at: refreshedBoundary.nextUp), "refreshed deadline missed completion")
        expectUnchanged(stream, refreshed, "refreshed idle-boundary observations")
    }

    private static func testContinuousPacketsDoNotFinishEarly() {
        let stream = MouseStream()
        let bytes = packet(index: 88, marker: 0x5a)
        var expected = Data()
        // Total duration far exceeds 0.8 s, but every inter-packet gap is only 0.5 s.
        for offset in 0..<(packetLimit - 1) {
            let time = Double(offset) * 0.5
            expect(!stream.shouldFinish(at: time), "continuous stream finished before packet \(offset)")
            expect(stream.append(bytes, at: time), "continuous packet \(offset) was rejected")
            expected.append(bytes)
            expect(stream.packetCount == offset + 1, "continuous packet count drifted")
            expect(stream.data.count == (offset + 1) * packetSize, "continuous buffer size drifted")
            expect(stream.lastTime == time, "continuous packets did not refresh lastTime")
            expect(!stream.shouldFinish(at: time + 0.25), "continuous stream split before the cap")
        }
        expect(stream.data == expected, "continuous-stream payload changed")
        expect(!stream.shouldFinish(at: stream.lastTime + 0.75), "4199 packets finished before idle")
        expect(stream.shouldFinish(at: stream.lastTime + 0.875), "continuous stream failed to finish after idle")
    }

    private static func testPacketCapAndBoundedBuffer() {
        let stream = MouseStream()
        expect(stream.maxPackets == packetLimit, "the regression limit must remain 4200 packets")
        var expected = Data()
        for offset in 0..<packetLimit {
            let bytes = packet(index: UInt8(offset % 89), marker: UInt8(truncatingIfNeeded: offset))
            let time = Double(offset) * 0.25
            expect(!stream.shouldFinish(at: time), "cap reached before accepting packet \(offset + 1)")
            expect(stream.append(bytes, at: time), "packet \(offset + 1) rejected before the cap")
            expected.append(bytes)
            expect(stream.data.count == (offset + 1) * packetSize, "buffer grew by more than one packet")
        }
        let full = State(stream)
        expect(full.packetCount == packetLimit, "4200th packet was not counted")
        expect(full.data == expected, "capped stream contents changed")
        expect(full.data.count == 508_200, "buffer must be bounded to 4200 * 121 bytes")
        expect(stream.shouldFinish(at: full.lastTime), "4200th packet must finish immediately, without idle")

        let extra = packet(index: 88, marker: 0xff)
        // Stress retained buffer size, not allocator/RSS, which is platform-dependent.
        // Check *all* observable state on every rejection, including far-future times.
        for attempt in 0..<50_000 {
            let time = attempt.isMultiple(of: 2) ? 0 : full.lastTime + Double(attempt) + 1
            expect(!stream.append(extra, at: time), "accepted packet beyond the 4200-packet cap")
            expectUnchanged(stream, full, "full-buffer rejection \(attempt)")
            expect(stream.data.count <= packetLimit * packetSize, "retained buffer exceeded its bound")
            expect(stream.shouldFinish(at: full.lastTime), "rejection cleared cap completion")
        }
        stream.reset()
        expectEmpty(stream)
        let fresh = packet(index: 0, marker: 0x7b)
        expect(stream.append(fresh, at: 0), "full stream cannot restart after reset")
        expect(stream.data == fresh && stream.packetCount == 1, "full-stream data leaked across reset")
        expect(!stream.shouldFinish(at: 0), "cap completion survived reset")
    }

    private static func testResetAndRestart() {
        let stream = MouseStream()
        stream.reset()
        stream.reset()
        expectEmpty(stream)
        expect(stream.append(packet(marker: 1), at: 100), "reset-empty stream could not start")
        stream.reset() // Explicit cancellation before any idle timeout.
        expectEmpty(stream)
        stream.reset()
        expectEmpty(stream)
        let fresh = packet(index: 88, marker: 2)
        expect(stream.append(fresh, at: 0), "reset must permit a fresh clock origin")
        expect(stream.data == fresh && stream.packetCount == 1, "reset retained previous segment data")
        expect(stream.lastTime == 0, "restart retained the previous segment timestamp")
        expect(!stream.shouldFinish(at: 0.8.nextDown), "restart finished early")
        expect(stream.shouldFinish(at: 0.8), "restart missed its own idle boundary")
        stream.reset()
        expectEmpty(stream)
    }

    private static func testManyReuseCycles() {
        let stream = MouseStream()
        let valid = [packet(index: 0, marker: 0x11), packet(index: 44, marker: 0x55),
                     packet(index: 88, marker: 0xaa)]
        var badHeader = packet()
        badHeader[1] = 0
        let invalid = [Data(), badHeader, packet(index: 89), packet(index: 255)]
        var accepted = 0
        var rejected = 0
        // No wall clock, sleeps, randomness, HID, or application callbacks.
        for cycle in 0..<2048 {
            expectEmpty(stream)
            var expected = Data()
            let count = 1 + cycle % 96
            for offset in 0..<count {
                let time = Double(cycle) * 128 + Double(offset) * 0.25
                let bytes = valid[(cycle + offset) % valid.count]
                expect(!stream.shouldFinish(at: time), "cycle \(cycle) split a continuous segment")
                expect(stream.append(bytes, at: time), "cycle \(cycle) rejected a valid packet")
                accepted += 1
                expected.append(bytes)
                expect(stream.data == expected, "cycle \(cycle) mixed or reordered segment bytes")
                expect(stream.packetCount == offset + 1, "cycle \(cycle) packet count drifted")
                expect(stream.lastTime == time, "cycle \(cycle) timestamp drifted")
                let before = State(stream)
                let bad = invalid[(cycle + offset) % invalid.count]
                expect(!stream.append(bad, at: time + 10_000), "cycle \(cycle) accepted invalid input")
                rejected += 1
                expectUnchanged(stream, before, "reuse cycle \(cycle), packet \(offset)")
                expect(!stream.shouldFinish(at: time + 0.75), "cycle \(cycle) finished before idle")
            }
            expect(stream.shouldFinish(at: stream.lastTime + 0.875), "reuse cycle missed idle completion")
            stream.reset()
            expectEmpty(stream)
        }
        expect(accepted > 98_000 && rejected == accepted, "large-loop coverage unexpectedly shrank")
        print("  stress: 2048 reset/reuse cycles, \(accepted) accepted + \(rejected) invalid packets")
    }

    static func main() {
        let tests: [(String, () -> Void)] = [
            ("invalid length/header/index preserve state (943 inputs x 3 states)", testInvalidPacketsPreserveState),
            ("valid packet boundaries and exact byte ordering", testValidPacketsPreserveBytes),
            ("short-segment reset and clean restart", testShortSegmentReset),
            ("0.8-second idle boundary and deadline refresh", testIdleBoundary),
            ("continuous packets never split before idle or cap", testContinuousPacketsDoNotFinishEarly),
            ("4200-packet cap, bounded buffer, and 50000 overflow rejections", testPacketCapAndBoundedBuffer),
            ("idempotent reset, cancellation, and clock-origin restart", testResetAndRestart),
            ("large deterministic reset/reuse loop", testManyReuseCycles),
        ]
        for (name, test) in tests {
            test()
            print("PASS: \(name)")
        }
        print("MouseStream tests passed (\(tests.count) suites)")
    }
}
