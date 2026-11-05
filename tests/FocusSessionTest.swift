import Foundation
import ApplicationServices

@main struct FocusSessionTest {
    static var checks = 0
    static func expect(_ value: @autoclosure () -> Bool, _ message: String) {
        checks += 1
        if !value() { fputs("FAIL: \(message)\n", stderr); exit(1) }
    }
    static func main() {
        let fieldA = NSString(string: "synthetic-field-a")
        let fieldB = NSString(string: "synthetic-field-b")
        let session = FocusSession(pid: 42)
        session.observe(.unavailable(.cannotComplete))
        expect(session.blockReason == nil, "a timeout is unknown focus, not an observed field change")
        expect(session.element == nil && session.lastReadFailure == .cannotComplete, "retain a diagnostic without inventing a target")
        session.observe(.focused(fieldA))
        expect(session.element != nil && session.lastReadFailure == nil, "a later successful read must recover")
        session.observe(.unavailable(.noValue))
        expect(session.element != nil && session.blockReason == nil, "temporary loss must preserve the verified original target")
        session.observe(.focused(NSString(string: "synthetic-field-a")))
        expect(session.blockReason == nil, "CF-equivalent AX handles must compare equal")
        session.observe(.focused(fieldB))
        expect(session.blockReason == .fieldChanged, "a positively observed new field must cancel insertion")
        session.observe(.focused(fieldA))
        expect(session.blockReason == .fieldChanged, "returning to the old field must not undo cancellation")

        let moved = FocusSession(pid: 42)
        moved.observe(.focused(fieldA))
        moved.observeFrontmost(43)
        moved.observeFrontmost(42)
        expect(moved.blockReason == .applicationChanged, "app switch and return must stay cancelled")
        let missing = FocusSession(pid: nil)
        missing.observeFrontmost(nil)
        expect(missing.blockReason == nil && missing.pid == nil, "missing target must never become an arbitrary app")
        let nonText = FocusSession(pid: 42)
        nonText.observe(.focused(fieldA))
        nonText.observe(.unavailable(.notEditable))
        expect(nonText.blockReason == .notEditable, "known non-input focus is not a transient read failure")
        let initialNonText = FocusSession(pid: 42)
        initialNonText.observe(.unavailable(.notEditable))
        initialNonText.observe(.focused(fieldB))
        expect(initialNonText.blockReason == .notEditable, "an initially known non-input target must not silently become a later field")
        let secure = FocusSession(pid: 42)
        secure.observe(.unavailable(.secureField))
        expect(secure.blockReason == .secureField, "do not auto-paste into a secure input")
        let stopped = FocusSession(pid: 42)
        stopped.cancel()
        stopped.observe(.focused(fieldA))
        expect(stopped.blockReason == .cancelled, "a stopped session cannot resume from a late AX callback")
        expect(FocusReadFailure.cannotComplete.retryable && FocusReadFailure.noValue.retryable, "transient AX errors should be retried")
        expect(!FocusReadFailure.permissionDenied.retryable && !FocusReadFailure.notEditable.retryable, "do not blindly retry permissions or a non-input field")
        print("Focus session tests passed (\(checks) checks)")
    }
}
