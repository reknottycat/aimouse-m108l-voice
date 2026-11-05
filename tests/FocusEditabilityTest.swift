import Foundation
import ApplicationServices

@main struct FocusEditabilityTest {
    static var checks = 0
    static func expect(_ value: @autoclosure () -> Bool, _ message: String) {
        checks += 1; if !value() { fputs("FAIL: \(message)\n", stderr); exit(1) }
    }
    static func cap(_ attribute: String, _ error: AXError, _ settable: Bool) -> FocusAttributeCapability {
        FocusAttributeCapability(attribute: attribute, error: error, settable: settable)
    }
    static func main() {
        // This is the production gate used before SystemFocusProbe can return
        // a compatibility-eligible metadata error to AutoPasteController.
        for role in ["AXButton", "AXSlider", "AXWindow", "AXStaticText", "AXMenuItem"] {
            for error: AXError in [.notImplemented, .noValue, .attributeUnsupported, .success, .cannotComplete, .apiDisabled, .invalidUIElement] {
                expect(FocusEditability.metadataFailure(role: role, subrole: nil, subroleError: error) == .notEditable,
                       "known non-input \(role) must remain blocked despite subrole result \(error.rawValue)")
            }
        }
        for error: AXError in [.success, .notImplemented, .noValue, .attributeUnsupported] {
            expect(FocusEditability.metadataFailure(role: "AXTextField", subrole: "AXSecureTextField", subroleError: error) == .secureField, "known secure subrole always blocks")
        }
        for error: AXError in [.success, .noValue, .attributeUnsupported] {
            expect(FocusEditability.metadataFailure(role: "AXTextArea", subrole: nil, subroleError: error) == nil, "ordinary text role semantics stay unchanged")
        }
        expect(FocusEditability.metadataFailure(role: "AXTextArea", subrole: nil, subroleError: .notImplemented) == .notImplemented, "unknown subrole on a text role remains compatibility eligible")
        expect(FocusEditability.metadataFailure(role: "AXGroup", subrole: nil, subroleError: .cannotComplete) == .cannotComplete, "custom role timeout remains blocked")
        let selected = kAXSelectedTextAttribute as String
        let value = kAXValueAttribute as String
        expect(FocusEditability.classify(role: "AXSlider", capabilities: [cap(selected, .attributeUnsupported, false), cap(value, .success, true)]) == .notEditable, "REGRESSION: a writable AXValue is not proof of a text input")
        expect(FocusEditability.classify(role: "AXButton", capabilities: [cap(selected, .success, true)]) == .notEditable, "known non-text roles must not be promoted by a writable generic attribute")
        expect(FocusEditability.classify(role: "AXGroup", capabilities: [cap(selected, .invalidUIElement, false)]) == .invalidElement, "REGRESSION: failed custom-editor metadata is unknown, not positive non-input")
        expect(FocusEditability.classify(role: "AXGroup", capabilities: [cap(selected, .cannotComplete, false)]) == .cannotComplete, "preserve timeout for retry")
        expect(FocusEditability.classify(role: "AXGroup", capabilities: [cap(selected, .apiDisabled, false)]) == .permissionDenied, "preserve denied permission")
        expect(FocusEditability.classify(role: "AXGroup", capabilities: [cap(selected, .failure, false)]) == .otherAXError(AXError.failure.rawValue), "preserve unclassified AX error")
        expect(FocusEditability.classify(role: "AXGroup", capabilities: [cap(selected, .success, true)]) == nil, "text-specific writability supports a custom editor")
        expect(FocusEditability.classify(role: "AXGroup", capabilities: [cap(selected, .success, false), cap(value, .success, true)]) == .notEditable, "generic value cannot override non-writable selected text")
        expect(FocusEditability.classify(role: "AXGroup", capabilities: [cap(selected, .attributeUnsupported, false)]) == .notEditable, "conclusive text-attribute unsupported is non-input")
        expect(FocusEditability.classify(role: "AXGroup", capabilities: [cap(selected, .notImplemented, false)]) == .notImplemented, "unimplemented AX request is not proof that the field is non-editable")
        expect(FocusEditability.classify(role: "AXGroup", capabilities: []) == .unsupported, "missing metadata is not conclusive non-input")
        for role in [kAXTextFieldRole as String, kAXTextAreaRole as String, kAXComboBoxRole as String] {
            expect(FocusEditability.classify(role: role, capabilities: []) == nil, "standard text role is recognized after secure-subrole check")
        }
        print("Focus editability tests passed (\(checks) checks; no live AX)")
    }
}
