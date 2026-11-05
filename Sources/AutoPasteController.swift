import Foundation
import ApplicationServices
import Carbon

// It never activates a target app, reads user field contents, or retries a
// paste after sending keys.
final class AutoPasteController {
    enum Outcome: String {
        case posted = "keys_posted"
        case missingTarget = "missing_target"
        case ownApplication = "own_application"
        case applicationChanged = "application_changed"
        case fieldChanged = "focused_field_changed"
        case notEditable = "not_editable"
        case secureField = "secure_field"
        case focusUnavailable = "focus_unavailable"
        case clipboardChanged = "clipboard_changed"
        case clipboardUnavailable = "clipboard_write_failed"
        case permissionMissing = "accessibility_denied"
        case cancelled
        case eventUnavailable = "event_unavailable"
        case modifiersHeld = "modifiers_held"
    }
    typealias TargetVerifier = (@escaping (Bool) -> Void) -> Void
    typealias SendPaste = (@escaping () -> Bool, @escaping TargetVerifier, @escaping (PasteKeyResult) -> Void) -> Void
    private let reader: FocusReading
    private let frontmostPID: () -> pid_t?
    private let clipboardChangeCount: () -> Int
    private let isTrusted: () -> Bool
    private let isSecureInput: () -> Bool
    private let schedule: (TimeInterval, @escaping () -> Void) -> Void
    private let sendPaste: SendPaste
    private let ownPID: pid_t
    init(reader: FocusReading, frontmostPID: @escaping () -> pid_t?, clipboardChangeCount: @escaping () -> Int,
         isTrusted: @escaping () -> Bool, isSecureInput: @escaping () -> Bool = { IsSecureEventInputEnabled() },
         ownPID: pid_t = ProcessInfo.processInfo.processIdentifier,
         schedule: @escaping (TimeInterval, @escaping () -> Void) -> Void = { delay, work in DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work) },
         sendPaste: @escaping SendPaste) {
        self.reader = reader; self.frontmostPID = frontmostPID; self.clipboardChangeCount = clipboardChangeCount
        self.isTrusted = isTrusted; self.ownPID = ownPID; self.schedule = schedule; self.sendPaste = sendPaste
        self.isSecureInput = isSecureInput
    }
    func paste(session: FocusSession, expectedClipboardChangeCount: Int, completion: @escaping (Outcome) -> Void) {
        var finished = false
        func finish(_ result: Outcome) { guard !finished else { return }; finished = true; completion(result) }
        func unsafeReason() -> Outcome? {
            guard let pid = session.pid else { return .missingTarget }
            guard pid != ownPID else { return .ownApplication }
            session.observeFrontmost(frontmostPID())
            if let reason = session.blockReason {
                switch reason {
                case .applicationChanged: return .applicationChanged
                case .fieldChanged: return .fieldChanged
                case .notEditable: return .notEditable
                case .secureField: return .secureField
                case .cancelled: return .cancelled
                }
            }
            guard isTrusted() else { return .permissionMissing }
            guard !isSecureInput() else { return .secureField }
            if let failure = session.lastReadFailure {
                switch failure {
                // Standard clipboard paste does not require AX field metadata.
                // This does not establish which field (or window) will receive it.
                case .noValue, .unsupported, .notImplemented: break
                case .permissionDenied: return .permissionMissing
                default: return .focusUnavailable
                }
            } else if session.element == nil {
                return .focusUnavailable
            }
            guard clipboardChangeCount() == expectedClipboardChangeCount else { return .clipboardChanged }
            return nil
        }
        if let reason = unsafeReason() { finish(reason); return }
        var verificationFailure: Outcome?
        // The sender invokes this AFTER its last scheduled wait and before any
        // Command-down. Its successful callback posts the down-pair in one main
        // turn, not across a 20ms (or stalled-loop) stale-field window. There is
        // no OS primitive making cross-process AX + key delivery truly atomic.
        let verifyTarget: TargetVerifier = { [self] verified in
            guard !finished else { verified(false); return }
            if let reason = unsafeReason() { verificationFailure = reason; verified(false); return }
            reader.read(for: session.pid) { [self] result in
                guard !finished else { verified(false); return }
                session.observeFrontmost(frontmostPID()); session.observe(result)
                if let reason = unsafeReason() { verificationFailure = reason; verified(false); return }
                // observe compares any available field to the original; the
                // safety gate above allows only the three metadata-absence errors.
                verified(true)
            }
        }
        schedule(0.15) { [self] in
            guard !finished else { return }
            if let reason = unsafeReason() { finish(reason); return }
            sendPaste({ !finished && unsafeReason() == nil }, verifyTarget) { result in
                switch result {
                case .posted: finish(.posted)
                case .unavailable: finish(.eventUnavailable)
                case .modifiersHeld: finish(.modifiersHeld)
                case .cancelled: finish(unsafeReason() ?? verificationFailure ?? .cancelled)
                }
            }
        }
    }
}
