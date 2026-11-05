import Cocoa

// Pure state regression tests: no app launch, HID opening, microphone recording,
// focus AX queries, model process, clipboard writes or synthetic key presses.
@main struct AppStateTest {
    static func expect(_ value: @autoclosure () -> Bool, _ message: String) {
        if !value() { fatalError(message) }
    }
    static func packet() -> Data { Data([0xa5, 0x77, 0x41, 0x80, 0, 0, 0] + [UInt8](repeating: 0, count: 114)) }
    static func main() {
        let app = App()
        let frame = packet()
        app.mouseDropping = true; app.mouseLastSeen = 1; app.busy = true
        expect(!app.clearMouseDropIfIdle(at: 100), "must not resume while inference is busy")
        app.busy = false
        expect(!app.clearMouseDropIfIdle(at: 1.79), "must wait for a full inter-utterance gap")
        expect(app.clearMouseDropIfIdle(at: 2), "must resume after idle even without timer ticks")
        expect(!app.mouseDropping, "old dropped utterance stayed latched")

        app.mouseDropping = true; app.mouseLastSeen = 1
        app.acceptMouseReport(frame, at: 3)
        expect(!app.mouseDropping && app.mouseStream.packetCount == 1, "first packet after long inference must not be lost")
        app.stopMouseInput()
        expect(app.mouseStream.packetCount == 0 && app.mouseSession == nil, "stop must clear buffered audio and focus")

        app.busy = true
        app.acceptMouseReport(frame, at: 4)
        expect(app.mouseDropping && app.mouseStream.packetCount == 0, "speech during inference must be explicitly dropped")
        app.busy = false
        app.acceptMouseReport(frame, at: 4.3)
        expect(app.mouseDropping && app.mouseLastSeen == 4.3, "must not resume in the middle of dropped speech")
        app.acceptMouseReport(frame, at: 5.2)
        expect(!app.mouseDropping && app.mouseStream.packetCount == 1, "fresh utterance after a real gap must resume")

        let oldSession = app.mouseSession
        app.acceptMouseBatch(MouseReportBatch(reports: [], overflowed: true, lastReportTime: 6), at: 6.1)
        expect(app.mouseStream.packetCount == 0 && app.mouseDropping, "overflow must discard the whole incomplete segment")
        expect(app.mouseSession !== oldSession && app.mouseSession == nil, "overflow must invalidate async focus queries")
        app.acceptMouseReport(frame, at: 6.2)
        expect(app.mouseStream.packetCount == 0, "must not splice trailing overflow audio into a new segment")
        app.acceptMouseReport(frame, at: 7.2)
        expect(app.mouseStream.packetCount == 1, "must recover cleanly from overflow")

        app.finishMouseSegment()
        expect(app.mouseStream.packetCount == 0 && app.status.title == "录音太短，请重试", "short speech must not launch inference")

        app.mouseDropping = true
        app.mouseLastSeen = ProcessInfo.processInfo.systemUptime - 10
        app.busy = true
        app.finishTranscriptionUI("测试完成")
        expect(!app.busy && !app.mouseDropping && app.status.title == "测试完成", "completion must unlatch old dropped speech without extra HID ticks")

        let prefixed = Data(repeating: 0, count: 9) + frame
        let slice = prefixed[9...]
        expect(slice.startIndex != 0 && MouseStream.isValid(slice), "non-zero-index Data slice must validate without trapping")
        expect(app.mouseStream.append(slice, at: 1), "valid sliced data must append")
        print("App state tests passed (busy/idle recovery, overflow, cancellation, short speech, Data slices)")
    }
}
