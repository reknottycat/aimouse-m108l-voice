import Foundation
import ApplicationServices
import AppKit

// AX is synchronous IPC. All probing and bounded retries stay off the main/HID
// queues. Only role/subrole and editability are inspected, never field contents.
final class FocusReader: FocusReading {
    private let queue = DispatchQueue(label: "local.mousevoice.focus", qos: .userInitiated)
    private let probe: (pid_t) -> FocusReadResult
    private let isTrusted: () -> Bool
    private let retryDelay: TimeInterval
    init(probe: ((pid_t) -> FocusReadResult)? = nil,
         isTrusted: @escaping () -> Bool = { AXIsProcessTrusted() },
         retryDelay: TimeInterval = 0.12) {
        let backend = SystemFocusProbe()
        self.probe = probe ?? backend.read
        self.isTrusted = isTrusted
        self.retryDelay = retryDelay
    }
    func read(for pid: pid_t?, completion: @escaping (FocusReadResult) -> Void) {
        guard let pid else {
            DispatchQueue.main.async { completion(.unavailable(.missingTarget)) }; return
        }
        attempt(pid: pid, remainingRetries: 1, completion: completion)
    }
    private func attempt(pid: pid_t, remainingRetries: Int, completion: @escaping (FocusReadResult) -> Void) {
        queue.async {
            let result = self.isTrusted() ? self.probe(pid) : .unavailable(.permissionDenied)
            if case .unavailable(let failure) = result, failure.retryable, remainingRetries > 0 {
                self.queue.asyncAfter(deadline: .now() + self.retryDelay) {
                    self.attempt(pid: pid, remainingRetries: remainingRetries - 1, completion: completion)
                }
            } else { DispatchQueue.main.async { completion(result) } }
        }
    }
}

private final class SystemFocusProbe {
    private var preparedElectronProcesses: [pid_t: Date] = [:]
    func read(_ pid: pid_t) -> FocusReadResult {
        let app = AXUIElementCreateApplication(pid)
        let deadline = ProcessInfo.processInfo.systemUptime + 1.2
        func configure(_ element: AXUIElement) -> Bool {
            let remaining = deadline - ProcessInfo.processInfo.systemUptime
            return remaining > 0 && AXUIElementSetMessagingTimeout(element, Float(min(0.35, remaining))) == .success
        }
        func copy(_ attribute: CFString, from element: AXUIElement) -> (AXError, CFTypeRef?) {
            guard configure(element) else { return (.cannotComplete, nil) }
            var value: CFTypeRef?
            let error = AXUIElementCopyAttributeValue(element, attribute, &value)
            return (error, value)
        }
        guard configure(app) else { return .unavailable(.cannotComplete) }
        prepareElectronIfNeeded(pid: pid, app: app)
        let (error, value) = copy(kAXFocusedUIElementAttribute as CFString, from: app)
        guard error == .success else { return .unavailable(.from(error)) }
        guard let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return .unavailable(.invalidElement) }
        let element = unsafeBitCast(value, to: AXUIElement.self)
        var actualPID: pid_t = 0
        guard AXUIElementGetPid(element, &actualPID) == .success, actualPID == pid else { return .unavailable(.invalidElement) }
        let (roleError, roleValue) = copy(kAXRoleAttribute as CFString, from: element)
        guard roleError == .success, let role = roleValue as? String else {
            return .unavailable(roleError == .success ? .invalidElement : .from(roleError))
        }
        let (subroleError, subroleValue) = copy(kAXSubroleAttribute as CFString, from: element)
        if let failure = FocusEditability.metadataFailure(role: role, subrole: subroleValue as? String, subroleError: subroleError) {
            return .unavailable(failure)
        }
        if FocusEditability.textRoles.contains(role) { return .focused(element) }
        // Query text-specific writability only, never generic AXValue or text.
        guard configure(element) else { return .unavailable(.cannotComplete) }
        var settable = DarwinBoolean(false)
        let selectedTextError = AXUIElementIsAttributeSettable(element, kAXSelectedTextAttribute as CFString, &settable)
        let capability = FocusAttributeCapability(attribute: kAXSelectedTextAttribute as String, error: selectedTextError, settable: settable.boolValue)
        if let failure = FocusEditability.classify(role: role, capabilities: [capability]) { return .unavailable(failure) }
        return .focused(element)
    }
    private func prepareElectronIfNeeded(pid: pid_t, app: AXUIElement) {
        guard let running = NSRunningApplication(processIdentifier: pid),
              let bundleURL = running.bundleURL, let launchDate = running.launchDate,
              preparedElectronProcesses[pid] != launchDate,
              FileManager.default.fileExists(atPath: bundleURL.appendingPathComponent("Contents/Frameworks/Electron Framework.framework").path) else { return }
        // Electron's documented opt-in, scoped to this target process. Do not
        // enable AXEnhancedUserInterface or modify global accessibility settings.
        let error = AXUIElementSetAttributeValue(app, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        if error == .success || error == .attributeUnsupported || error == .notImplemented {
            if preparedElectronProcesses.count > 64 { preparedElectronProcesses.removeAll() }
            preparedElectronProcesses[pid] = launchDate
        }
    }
}
