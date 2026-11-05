import Foundation
import ApplicationServices

@main struct FocusReaderTest {
    static var checks = 0
    static func expect(_ value: @autoclosure () -> Bool, _ message: String) {
        checks += 1; if !value() { fputs("FAIL: \(message)\n", stderr); exit(1) }
    }
    static func wait(_ reader: FocusReader, pid: pid_t? = 42) -> FocusReadResult {
        var answer: FocusReadResult?
        var callbacks = 0
        reader.read(for: pid) { value in
            expect(Thread.isMainThread, "completion must return to main")
            callbacks += 1; answer = value
        }
        let end = Date().addingTimeInterval(2)
        while answer == nil && Date() < end { _ = RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.01)) }
        expect(answer != nil && callbacks == 1, "exactly one bounded completion is required")
        return answer!
    }
    static func main() {
        let field = NSString(string: "synthetic-field")
        var attempts = 0
        let recovery = FocusReader(probe: { _ in
            expect(!Thread.isMainThread, "probe must not block UI")
            attempts += 1
            return attempts == 1 ? .unavailable(.cannotComplete) : .focused(field)
        }, isTrusted: { true }, retryDelay: 0)
        if case .focused = wait(recovery) {} else { expect(false, "timeout must recover on bounded retry") }
        expect(attempts == 2, "retry once, not forever")
        attempts = 0
        let failed = FocusReader(probe: { _ in attempts += 1; return .unavailable(.noValue) }, isTrusted: { true }, retryDelay: 0)
        if case .unavailable(.noValue) = wait(failed) {} else { expect(false, "retain exact AX failure") }
        expect(attempts == 2, "persistent errors must be bounded")
        attempts = 0
        let nonInput = FocusReader(probe: { _ in attempts += 1; return .unavailable(.notEditable) }, isTrusted: { true }, retryDelay: 0)
        _ = wait(nonInput)
        expect(attempts == 1, "do not blindly retry a positively known non-input")
        let denied = FocusReader(probe: { _ in attempts += 1; return .focused(field) }, isTrusted: { false }, retryDelay: 0)
        if case .unavailable(.permissionDenied) = wait(denied) {} else { expect(false, "report permission denial separately") }
        expect(attempts == 1, "permission denial must not access target")
        if case .unavailable(.missingTarget) = wait(recovery, pid: nil) {} else { expect(false, "nil PID is never a system-wide fallback") }
        expect(FocusReadFailure.from(.cannotComplete) == .cannotComplete && FocusReadFailure.from(.attributeUnsupported) == .unsupported, "preserve AX error classification")
        print("Focus reader tests passed (\(checks) checks; injected backend only)")
    }
}
