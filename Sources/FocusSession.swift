import Foundation
import ApplicationServices

enum FocusReadFailure: Equatable {
    case missingTarget, permissionDenied, cannotComplete, noValue, unsupported, notImplemented
    case invalidElement, notEditable, secureField
    case otherAXError(Int32)

    var code: String {
        switch self {
        case .missingTarget: return "missing_target"
        case .permissionDenied: return "accessibility_denied"
        case .cannotComplete: return "ax_cannot_complete"
        case .noValue: return "ax_no_value"
        case .unsupported: return "ax_unsupported"
        case .notImplemented: return "ax_not_implemented"
        case .invalidElement: return "ax_invalid_element"
        case .notEditable: return "not_editable"
        case .secureField: return "secure_field"
        case .otherAXError: return "ax_other_error"
        }
    }
    var retryable: Bool {
        switch self {
        case .cannotComplete, .noValue, .unsupported, .notImplemented, .invalidElement: return true
        default: return false
        }
    }
    var axError: Int32? {
        switch self {
        case .permissionDenied: return AXError.apiDisabled.rawValue
        case .cannotComplete: return AXError.cannotComplete.rawValue
        case .noValue: return AXError.noValue.rawValue
        case .unsupported: return AXError.attributeUnsupported.rawValue
        case .notImplemented: return AXError.notImplemented.rawValue
        case .invalidElement: return AXError.invalidUIElement.rawValue
        case .otherAXError(let code): return code
        default: return nil
        }
    }
    static func from(_ error: AXError) -> FocusReadFailure {
        switch error {
        case .apiDisabled: return .permissionDenied
        case .cannotComplete: return .cannotComplete
        case .noValue: return .noValue
        case .attributeUnsupported: return .unsupported
        case .notImplemented: return .notImplemented
        case .invalidUIElement: return .invalidElement
        default: return .otherAXError(error.rawValue)
        }
    }
}
enum FocusReadResult {
    case focused(CFTypeRef)
    case unavailable(FocusReadFailure)
}
protocol FocusReading: AnyObject {
    func read(for pid: pid_t?, completion: @escaping (FocusReadResult) -> Void)
}

// Main-thread state shared by capture, inference and the final paste. An unknown
// AX response is NOT evidence that focus changed. Positive changes stay latched.
final class FocusSession {
    enum BlockReason: String {
        case applicationChanged = "application_changed"
        case fieldChanged = "focused_field_changed"
        case notEditable = "not_editable"
        case secureField = "secure_field"
        case cancelled
    }
    let id = UUID()
    let pid: pid_t?
    private(set) var element: CFTypeRef?
    private(set) var blockReason: BlockReason?
    private(set) var lastReadFailure: FocusReadFailure?
    init(pid: pid_t?) { self.pid = pid }
    func observeFrontmost(_ current: pid_t?) {
        if let pid, pid != current, blockReason == nil { blockReason = .applicationChanged }
    }
    func observe(_ result: FocusReadResult) {
        switch result {
        case .focused(let current):
            lastReadFailure = nil
            if let original = element {
                if !CFEqual(original, current), blockReason == nil { blockReason = .fieldChanged }
            } else { element = current }
        case .unavailable(let failure):
            lastReadFailure = failure
            if blockReason == nil {
                if failure == .secureField { blockReason = .secureField }
                else if failure == .notEditable { blockReason = .notEditable }
            }
        }
    }
    func cancel() { if blockReason == nil { blockReason = .cancelled } }
}
