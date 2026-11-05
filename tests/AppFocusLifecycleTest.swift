import Cocoa
import ApplicationServices

final class DeferredFocusReader: FocusReading {
    var pending: [(FocusReadResult) -> Void] = []
    func read(for pid: pid_t?, completion: @escaping (FocusReadResult) -> Void) { pending.append(completion) }
    func resolve(_ result: FocusReadResult) {
        precondition(!pending.isEmpty)
        pending.removeFirst()(result)
    }
}
final class CaptureApp: App {
    struct Call { let session: FocusSession }
    var calls: [Call] = []
    var currentPID: pid_t? = 42
    override func frontmostPID() -> pid_t? { currentPID }
    override func transcribe(audio: URL, session: FocusSession) {
        calls.append(Call(session: session))
        try? FileManager.default.removeItem(at: audio)
    }
}
@main struct AppFocusLifecycleTest {
    static var checks = 0
    static func expect(_ value: @autoclosure () -> Bool, _ message: String) {
        checks += 1
        if !value() { fputs("FAIL: \(message)\n", stderr); exit(1) }
    }
    static func frame() -> Data { Data([0xa5, 0x77, 0x41, 0x80, 0, 0, 0] + [UInt8](repeating: 0, count: 114)) }
    static func seed(_ app: CaptureApp, at start: TimeInterval = 1) {
        for i in 0..<10 { app.acceptMouseReport(frame(), at: start + Double(i)/100) }
    }
    static func main() {
        let fieldA = NSString(string: "synthetic-field-a")
        let fieldB = NSString(string: "synthetic-field-b")
        do {
            let reader = DeferredFocusReader(); let app = CaptureApp(focusReader: reader)
            seed(app)
            app.sampleMouseFocus(at: 1.1); reader.resolve(.focused(fieldA))
            app.acceptMouseBatch(MouseReportBatch(reports: [], overflowed: false, lastReportTime: 1.09), at: 2)
            expect(reader.pending.count == 1, "tail starts its final focus read")
            expect(app.calls.isEmpty && app.busy, "REGRESSION: wait for pending focus instead of immediately rejecting auto-paste")
            reader.resolve(.focused(fieldA))
            expect(app.calls.count == 1 && app.calls[0].session.blockReason == nil, "same field after async tail must remain eligible")
            expect(app.calls[0].session.element != nil && app.mouseSession == nil, "carry verified target into inference, not stale capture state")
        }
        do {
            let reader = DeferredFocusReader(); let app = CaptureApp(focusReader: reader)
            seed(app); app.sampleMouseFocus(at: 1.1); reader.resolve(.unavailable(.cannotComplete))
            expect(app.mouseSession?.blockReason == nil, "REGRESSION: a first timeout must not permanently disable auto-paste")
            app.acceptMouseBatch(MouseReportBatch(reports: [], overflowed: false, lastReportTime: 1.09), at: 2)
            reader.resolve(.focused(fieldA))
            expect(app.calls.count == 1 && app.calls[0].session.element != nil && app.calls[0].session.blockReason == nil, "final successful lookup recovers from initial transient error")
        }
        do {
            let reader = DeferredFocusReader(); let app = CaptureApp(focusReader: reader)
            seed(app); app.sampleMouseFocus(at: 1.1); reader.resolve(.focused(fieldA))
            app.acceptMouseBatch(MouseReportBatch(reports: [], overflowed: false, lastReportTime: 1.09), at: 2)
            app.currentPID = 43
            reader.resolve(.focused(fieldA))
            expect(app.calls.count == 1 && app.calls[0].session.blockReason == .applicationChanged, "app change while finishing must cancel insertion, not lose transcription")
        }
        do {
            let reader = DeferredFocusReader(); let app = CaptureApp(focusReader: reader)
            seed(app); app.sampleMouseFocus(at: 1.1); reader.resolve(.focused(fieldA))
            app.acceptMouseBatch(MouseReportBatch(reports: [], overflowed: false, lastReportTime: 1.09), at: 2)
            reader.resolve(.focused(fieldB))
            expect(app.calls.count == 1 && app.calls[0].session.blockReason == .fieldChanged, "known field change while finishing must cancel insertion")
        }
        do {
            let reader = DeferredFocusReader(); let app = CaptureApp(focusReader: reader)
            seed(app); app.sampleMouseFocus(at: 1.1)
            app.acceptMouseBatch(MouseReportBatch(reports: [], overflowed: false, lastReportTime: 1.09), at: 2)
            app.stopMouseInput(); reader.resolve(.focused(fieldA))
            expect(app.calls.isEmpty && !app.busy && app.mouseSession == nil, "stop must cancel a pending segment without starting inference or leaving busy latched")
        }
        do {
            let reader = DeferredFocusReader(); let app = CaptureApp(focusReader: reader)
            seed(app); app.sampleMouseFocus(at: 1.1)
            let old = app.mouseSession
            app.stopMouseInput(); seed(app, at: 5)
            let fresh = app.mouseSession
            reader.resolve(.focused(fieldB))
            expect(old !== fresh && fresh?.element == nil, "late callback from an old capture must not contaminate a new target")
        }
        do {
            let reader = DeferredFocusReader(); let app = CaptureApp(focusReader: reader)
            seed(app); app.sampleMouseFocus(at: 1.1)
            app.acceptMouseBatch(MouseReportBatch(reports: [], overflowed: false, lastReportTime: 1.09), at: 2)
            app.acceptMouseBatch(MouseReportBatch(reports: [], overflowed: true, lastReportTime: 2.1), at: 2.2)
            reader.resolve(.focused(fieldA))
            expect(app.calls.count == 1 && !app.mouseEndingSegment, "later-audio overflow must not erase a prior segment's final callback and latch busy")
        }
        do {
            let reader = DeferredFocusReader(); let app = CaptureApp(focusReader: reader)
            seed(app); app.finishMouseSegment()
            expect(reader.pending.count == 1 && app.calls.isEmpty, "a segment with no prior query must obtain a final target")
            reader.resolve(.focused(fieldA))
            app.currentPID = 43; app.foregroundApplicationDidChange()
            app.currentPID = 42; app.foregroundApplicationDidChange()
            expect(app.calls.count == 1 && app.calls[0].session.blockReason == .applicationChanged, "inference must retain app-switch cancellation even after switching back")
        }
        do {
            let reader = DeferredFocusReader(); let app = CaptureApp(focusReader: reader)
            app.currentPID = nil; seed(app); app.finishMouseSegment()
            expect(app.calls.count == 1 && app.calls[0].session.pid == nil && reader.pending.isEmpty, "missing app still permits transcription but never an arbitrary paste target")
        }
        print("App focus lifecycle tests passed (\(checks) checks; no live AX, clipboard, keys, HID, or inference)")
    }
}
