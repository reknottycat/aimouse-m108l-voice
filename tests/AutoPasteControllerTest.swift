import Foundation
import ApplicationServices

final class PasteTestReader: FocusReading {
    var pending: [(FocusReadResult) -> Void] = []
    func read(for pid: pid_t?, completion: @escaping (FocusReadResult) -> Void) { pending.append(completion) }
    func resolve(_ result: FocusReadResult) { pending.removeFirst()(result) }
}
final class PasteRig {
    let reader = PasteTestReader()
    let session = FocusSession(pid: 42)
    let fieldA = NSString(string: "synthetic-field-a")
    var frontPID: pid_t? = 42
    var clipboardCount = 10
    var trusted = true
    var secureInput = false
    var tasks: [(TimeInterval, () -> Void)] = []
    var keyRequests = 0
    var deferVerification = false
    var deferredVerifier: (() -> Void)?
    var safety: (() -> Bool)?
    var keyCompletion: ((PasteKeyResult) -> Void)?
    var outcomes: [AutoPasteController.Outcome] = []
    lazy var controller = AutoPasteController(reader: reader, frontmostPID: { self.frontPID }, clipboardChangeCount: { self.clipboardCount },
        isTrusted: { self.trusted }, isSecureInput: { self.secureInput }, ownPID: 99,
        schedule: { self.tasks.append(($0, $1)) }, sendPaste: { safe, verify, completion in
            self.safety = safe
            let action = {
                verify { success in
                    if success { self.keyRequests += 1; self.keyCompletion = completion }
                    else { completion(.cancelled) }
                }
            }
            if self.deferVerification { self.deferredVerifier = action } else { action() }
        })
    init() { session.observe(.focused(fieldA)) }
    func start(session: FocusSession? = nil) { controller.paste(session: session ?? self.session, expectedClipboardChangeCount: 10) { self.outcomes.append($0) } }
    func settle() { tasks.removeFirst().1() }
    func verify() { reader.resolve(.focused(fieldA)) }
}
@main struct AutoPasteControllerTest {
    static var checks = 0
    static func expect(_ value: @autoclosure () -> Bool, _ message: String) {
        checks += 1; if !value() { fputs("FAIL: \(message)\n", stderr); exit(1) }
    }
    static func main() {
        do {
            let r = PasteRig(); r.start()
            expect(r.tasks.count == 1 && r.tasks[0].0 == 0.15 && r.reader.pending.isEmpty, "wait for clipboard before final AX verification")
            r.settle(); expect(r.reader.pending.count == 1 && r.keyRequests == 0, "no keys before final focus response")
            r.verify(); expect(r.keyRequests == 1 && r.safety?() == true, "verified original field allows one chord")
            r.keyCompletion?(.posted); r.keyCompletion?(.posted)
            expect(r.outcomes == [.posted], "complete once; posting is not proof of target acceptance")
        }
        do {
            let r = PasteRig(); r.frontPID = 43; r.start()
            expect(r.outcomes == [.applicationChanged] && r.tasks.isEmpty, "a different app cancels before any work")
        }
        do {
            let r = PasteRig(); r.start(); r.frontPID = 43; r.settle()
            expect(r.outcomes == [.applicationChanged] && r.reader.pending.isEmpty, "do not read or paste into app switched during settle")
        }
        do {
            let r = PasteRig(); r.start(); r.settle(); r.frontPID = 43; r.verify()
            expect(r.outcomes == [.applicationChanged] && r.keyRequests == 0, "async AX return must not race app switch")
        }
        do {
            let r = PasteRig(); r.start(); r.settle(); r.reader.resolve(.focused(NSString(string: "synthetic-field-b")))
            expect(r.outcomes == [.fieldChanged] && r.keyRequests == 0, "another field in the same app must not receive text")
        }
        do {
            let r = PasteRig(); r.start(); r.clipboardCount = 11; r.settle()
            expect(r.outcomes == [.clipboardChanged] && r.reader.pending.isEmpty, "protect user copy during settle")
        }
        do {
            let r = PasteRig(); r.start(); r.settle(); r.clipboardCount = 11; r.verify()
            expect(r.outcomes == [.clipboardChanged] && r.keyRequests == 0, "protect user copy during final AX IPC")
        }
        do {
            let r = PasteRig(); r.start(); r.settle(); r.verify(); r.clipboardCount = 11
            expect(r.safety?() == false, "protect clipboard again immediately before V-down")
            r.keyCompletion?(.cancelled)
            expect(r.outcomes == [.clipboardChanged] && r.keyRequests == 1, "report real cancellation cause without retrying")
        }
        do {
            let r = PasteRig(); r.start(); r.settle(); r.verify(); r.frontPID = 43
            expect(r.safety?() == false, "recheck app immediately before each key")
            r.keyCompletion?(.cancelled)
            expect(r.outcomes == [.applicationChanged], "do not activate original app to force insertion")
        }
        do {
            let r = PasteRig(); r.trusted = false; r.start()
            expect(r.outcomes == [.permissionMissing] && r.tasks.isEmpty, "report denied permission separately")
        }
        do {
            let r = PasteRig(); r.start(); r.settle(); r.reader.resolve(.unavailable(.cannotComplete))
            expect(r.outcomes == [.focusUnavailable] && r.keyRequests == 0 && r.session.blockReason == nil, "unknown final focus must stay clipboard-only, not be labelled changed")
        }
        do {
            let r = PasteRig(); r.start(); r.settle(); r.reader.resolve(.unavailable(.notEditable))
            expect(r.outcomes == [.notEditable] && r.keyRequests == 0, "no paste into a non-input control")
        }
        do {
            let r = PasteRig(); r.start(); r.settle(); r.reader.resolve(.unavailable(.secureField))
            expect(r.outcomes == [.secureField] && r.keyRequests == 0, "no paste into a password field")
        }
        do {
            let r = PasteRig(); r.start(); r.session.cancel(); r.settle()
            expect(r.outcomes == [.cancelled] && r.keyRequests == 0, "stop action invalidates a scheduled paste")
        }
        do {
            let r = PasteRig(); r.start(session: FocusSession(pid: nil))
            expect(r.outcomes == [.missingTarget], "never guess a missing target")
        }
        do {
            let r = PasteRig(); let own = FocusSession(pid: 99); own.observe(.focused(r.fieldA)); r.start(session: own)
            expect(r.outcomes == [.ownApplication], "do not paste into dictation app menus or alerts")
        }
        do {
            let r = PasteRig(); r.start(); r.settle(); r.verify(); r.keyCompletion?(.modifiersHeld)
            expect(r.outcomes == [.modifiersHeld] && r.keyRequests == 1, "held modifiers do not cause automatic repeated paste")
        }
        do {
            let r = PasteRig(); r.start(); r.settle(); r.verify(); r.keyCompletion?(.unavailable)
            expect(r.outcomes == [.eventUnavailable] && r.keyRequests == 1, "event setup failure remains distinguishable")
        }
        do {
            let r = PasteRig(); r.deferVerification = true
            r.start(); r.settle()
            expect(r.reader.pending.isEmpty && r.keyRequests == 0, "final field query belongs after the sender's last queued wait, before Command-down")
            r.deferredVerifier?()
            r.reader.resolve(.focused(NSString(string: "synthetic-field-b")))
            expect(r.outcomes == [.fieldChanged] && r.keyRequests == 0, "REGRESSION: same-app field switch during queued sender work must be freshly detected before any down-pair")
        }
        for failure: FocusReadFailure in [.noValue, .unsupported, .notImplemented] {
            for knownField in [false, true] {
                let r = PasteRig(); let session = knownField ? r.session : FocusSession(pid: 42)
                session.observe(.unavailable(failure)); r.start(session: session)
                expect(r.tasks.count == 1, "AX metadata absence alone must not cancel an authorized stable-app paste")
                r.settle(); r.reader.resolve(.unavailable(failure))
                expect(r.keyRequests == 1 && r.safety?() == true, "fresh metadata absence permits the standard Command-V path")
                r.keyCompletion?(.posted)
                expect(r.outcomes == [.posted], "unknown field uses one normal paste without retry")
            }
        }
        for failure: FocusReadFailure in [.permissionDenied, .cannotComplete, .invalidElement, .notEditable, .secureField, .missingTarget, .otherAXError(-25200)] {
            for knownField in [false, true] {
                let r = PasteRig(); let session = knownField ? r.session : FocusSession(pid: 42)
                session.observe(.unavailable(failure)); r.start(session: session)
                expect(r.tasks.isEmpty && r.keyRequests == 0 && r.outcomes.count == 1 && r.outcomes != [.posted], "other AX failures and known unsafe controls stay blocked even with a cached field")
            }
        }
        for knownField in [false, true] {
            for phase in 0...2 {
                let r = PasteRig(); let session = knownField ? r.session : FocusSession(pid: 42)
                if !knownField { session.observe(.unavailable(.noValue)) }
                if phase == 0 { r.secureInput = true }
                r.start(session: session)
                if phase > 0 {
                    r.settle()
                    if phase == 1 { r.secureInput = true }
                    r.reader.resolve(knownField ? .focused(r.fieldA) : .unavailable(.noValue))
                    if phase == 2 {
                        r.secureInput = true
                        expect(r.safety?() == false, "global secure input cancels immediately before keys")
                        r.keyCompletion?(.cancelled)
                    }
                }
                expect(r.outcomes == [.secureField], "global secure input blocks both known and unknown focus at every boundary")
            }
        }
        for unsafe in ["permission", "app-return", "clipboard", "non-input", "password", "timeout", "invalid"] {
            let r = PasteRig(); let session = FocusSession(pid: 42)
            session.observe(.unavailable(.noValue)); r.start(session: session); r.settle()
            var fresh = FocusReadResult.unavailable(.noValue)
            switch unsafe {
            case "permission": r.trusted = false
            case "app-return": session.observeFrontmost(43); session.observeFrontmost(42)
            case "clipboard": r.clipboardCount += 1
            case "non-input": fresh = .unavailable(.notEditable)
            case "password": fresh = .unavailable(.secureField)
            case "timeout": fresh = .unavailable(.cannotComplete)
            default: fresh = .unavailable(.invalidElement)
            }
            r.reader.resolve(fresh)
            expect(r.keyRequests == 0 && r.outcomes.count == 1 && r.outcomes != [.posted], "unknown focus must preserve every final safety gate: \(unsafe)")
        }
        do {
            let r = PasteRig(); r.session.observe(.unavailable(.noValue)); r.start(); r.settle()
            r.reader.resolve(.focused(NSString(string: "different-field")))
            expect(r.keyRequests == 0 && r.outcomes == [.fieldChanged], "known original field still compares against fresh AX after metadata absence")
        }
        do {
            let r = PasteRig(); let session = FocusSession(pid: 42)
            r.start(session: session)
            expect(r.outcomes == [.focusUnavailable] && r.tasks.isEmpty, "an unread session is not evidence of an allowed AX absence")
        }
        print("Auto-paste controller tests passed (\(checks) checks; no clipboard reads/writes or live key posting)")
    }
}
