import Foundation
import ApplicationServices

struct FocusAttributeCapability {
    let attribute: String
    let error: AXError
    let settable: Bool
}
enum FocusEditability {
    static let textRoles = [kAXTextFieldRole as String, kAXTextAreaRole as String, kAXComboBoxRole as String]
    static let nonTextRoles: Set<String> = [
        "AXSlider", "AXButton", "AXCheckBox", "AXRadioButton", "AXPopUpButton", "AXMenuItem", "AXLink", "AXImage",
        "AXScrollBar", "AXWindow", "AXWebArea", "AXToolbar", "AXStaticText", "AXOutline", "AXTable", "AXRow",
        "AXCell", "AXProgressIndicator", "AXTabGroup", "AXApplication", "AXMenu", "AXMenuBar"
    ]
    static func metadataFailure(role: String, subrole: String?, subroleError: AXError) -> FocusReadFailure? {
        if subrole == (kAXSecureTextFieldSubrole as String) { return .secureField }
        // Missing subrole metadata cannot override a positively known non-input.
        if nonTextRoles.contains(role) { return .notEditable }
        if subroleError != .success && subroleError != .attributeUnsupported && subroleError != .noValue {
            return .from(subroleError)
        }
        return nil
    }
    static func classify(role: String, capabilities: [FocusAttributeCapability]) -> FocusReadFailure? {
        if textRoles.contains(role) { return nil }
        if nonTextRoles.contains(role) { return .notEditable }
        // AXValue is writable on sliders and many other non-text controls.
        // Only a text-specific capability can establish a custom input target.
        guard let item = capabilities.first(where: { $0.attribute == (kAXSelectedTextAttribute as String) }) else { return .unsupported }
        switch item.error {
        case .success: return item.settable ? nil : .notEditable
        case .attributeUnsupported: return .notEditable
        default: return .from(item.error)
        }
    }
}
