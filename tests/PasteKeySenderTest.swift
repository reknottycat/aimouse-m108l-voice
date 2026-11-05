import Foundation
import CoreGraphics

@main struct PasteKeySenderTest {
    private static var failures = 0
    private static var testCount = 0

    private static func expect(
        _ condition: @autoclosure () -> Bool,
        _ message: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        if !condition() {
            failures += 1
            print("FAIL \(file):\(line): \(message)")
        }
    }

    private static func test(_ name: String, _ body: () -> Void) {
        let before = failures
        testCount += 1
        body()
        if failures == before { print("PASS \(name)") }
    }

    private final class Clock {
        private struct Job {
            let time: TimeInterval
            let body: () -> Void
        }
        private var jobs: [Job] = []
        private(set) var now: TimeInterval = 0
        private(set) var delays: [TimeInterval] = []
        var pendingCount: Int { jobs.count }

        func schedule(after delay: TimeInterval, _ body: @escaping () -> Void) {
            expect(Thread.isMainThread, "scheduling must happen on the main thread")
            delays.append(delay)
            jobs.append(Job(time: now + delay, body: body))
        }

        func next() {
            guard !jobs.isEmpty else {
                expect(false, "expected a pending asynchronous step")
                return
            }
            let job = jobs.removeFirst()
            now = job.time
            job.body()
        }

        func elapse(by interval: TimeInterval) {
            expect(jobs.isEmpty, "elapsed verifier time must not skip scheduled key events")
            now += interval
        }

        func drain() {
            var steps = 0
            while !jobs.isEmpty && steps < 20 {
                next()
                steps += 1
            }
            expect(jobs.isEmpty, "sender must not retry or schedule an unbounded wait")
        }
    }

    private struct Key: Equatable {
        let code: Int64
        let down: Bool
        let flags: CGEventFlags
    }

    private static let commandDown = Key(code: 55, down: true, flags: .maskCommand)
    private static let vDown = Key(code: 9, down: true, flags: .maskCommand)
    private static let vUp = Key(code: 9, down: false, flags: .maskCommand)
    private static let commandUp = Key(code: 55, down: false, flags: [])
    private static let chord = [commandDown, vDown, vUp, commandUp]

    private final class Harness {
        let clock = Clock()
        var safe = true
        var permitted = true
        var modifiers: CGEventFlags = []
        var failEventAt: Int?
        var initialDelay: TimeInterval = 0.15
        var verifyImmediately = true
        var afterEmission: (() -> Void)?
        private(set) var verifierCalls = 0
        private(set) var verifierCallbacks: [(Bool) -> Void] = []
        private(set) var verificationTimes: [TimeInterval] = []
        private(set) var verificationKeyCounts: [Int] = []
        private(set) var made: [(CGKeyCode, Bool)] = []
        private(set) var keys: [Key] = []
        private(set) var times: [TimeInterval] = []
        private(set) var results: [PasteKeyResult] = []
        private(set) var completionKeyCounts: [Int] = []
        private(set) var safeChecks: [Int] = []
        private(set) var permissionChecks = 0
        private(set) var modifierChecks = 0

        // Every emitter in this suite is fake: no event ever reaches CGEvent.post.
        lazy var sender = PasteKeySender(
            initialDelay: initialDelay,
            schedule: { [unowned self] delay, body in
                self.clock.schedule(after: delay, body)
            },
            emit: { [unowned self] event in
                expect(Thread.isMainThread, "events must be emitted on the main thread")
                expect(self.made.count >= 4 && self.made.count.isMultiple(of: 4),
                       "all four events must exist before any emission")
                let code = event.getIntegerValueField(.keyboardEventKeycode)
                // CGEvent's keyboard factory emits flagsChanged for modifier
                // keys, not ordinary keyDown/keyUp (see the SDK CGEvent.h).
                if code == 55 {
                    expect(event.type == .flagsChanged, "Command must use native modifier transitions")
                } else {
                    expect(event.type == .keyDown || event.type == .keyUp, "V must use key down/up")
                }
                expect(event.getIntegerValueField(.keyboardEventAutorepeat) == 0,
                       "synthetic paste must not autorepeat")
                let down = event.type == .keyDown ||
                    (event.type == .flagsChanged && event.flags.contains(.maskCommand))
                self.keys.append(Key(code: code, down: down, flags: event.flags))
                self.times.append(self.clock.now)
                self.afterEmission?()
            },
            hasPermission: { [unowned self] in
                expect(Thread.isMainThread, "permission check must run on the main thread")
                self.permissionChecks += 1
                return self.permitted
            },
            physicalModifiers: { [unowned self] in
                expect(Thread.isMainThread, "modifier check must run on the main thread")
                self.modifierChecks += 1
                return self.modifiers
            },
            makeEvent: { [unowned self] source, key, down in
                expect(Thread.isMainThread, "event preparation must run on the main thread")
                self.made.append((key, down))
                if self.failEventAt == self.made.count { return nil }
                let event = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: down)
                // Deliberately dirty factory defaults; the sender must set explicit flags.
                event?.flags = [.maskAlternate, .maskControl, .maskShift]
                event?.setIntegerValueField(.keyboardEventAutorepeat, value: 1)
                return event
            }
        )

        func start() {
            sender.paste(while: { [unowned self] in
                expect(Thread.isMainThread, "safety check must run on the main thread")
                self.safeChecks.append(self.keys.count)
                return self.safe
            }, verifyTarget: { [unowned self] callback in
                expect(Thread.isMainThread, "verification must be initiated on main")
                expect(self.made.count >= 4 && self.made.count.isMultiple(of: 4),
                       "the complete chord must be pre-created before verification")
                self.verifierCalls += 1
                self.verifierCallbacks.append(callback)
                self.verificationTimes.append(self.clock.now)
                self.verificationKeyCounts.append(self.keys.count)
                if self.verifyImmediately { callback(true) }
            }, completion: { [unowned self] result in
                expect(Thread.isMainThread, "completion must run on the main thread")
                self.results.append(result)
                self.completionKeyCounts.append(self.keys.count)
            })
        }

        func resolveVerification(_ valid: Bool, at index: Int = 0) {
            guard verifierCallbacks.indices.contains(index) else {
                expect(false, "expected a pending verifier callback")
                return
            }
            verifierCallbacks[index](valid)
        }

        func expectFinished(_ result: PasteKeyResult, keys expected: [Key]) {
            clock.drain()
            expect(results == [result], "expected exactly one \(result) completion, got \(results)")
            expect(keys == expected, "unexpected key sequence: \(keys)")
            expect(!keys.contains { $0.code == 36 || $0.code == 76 }, "must never emit Enter/Return")
            expect(clock.pendingCount == 0, "a finished request must never retry")
        }
    }

    private static func testDefaultPostingPreservesHardwareState() {
        let clock = Clock()
        var hardwareFlags: CGEventFlags = []
        var taps: [CGEventTapLocation] = []
        var keys: [Int64] = []
        var results: [PasteKeyResult] = []
        // Model the observed OS behavior: events injected at the HID boundary
        // contaminate the HID flags queried by physicalModifiers, even when
        // their CGEventSource is private. No actual events are posted here.
        let sender = PasteKeySender(
            schedule: { clock.schedule(after: $0, $1) },
            postEvent: { event, tap in
                taps.append(tap)
                keys.append(event.getIntegerValueField(.keyboardEventKeycode))
                if tap == .cghidEventTap { hardwareFlags = event.flags }
            },
            hasPermission: { true },
            physicalModifiers: { hardwareFlags }
        )
        sender.paste(while: { true }, completion: { results.append($0) })
        clock.drain()
        expect(results == [.posted], "synthetic Command must not cancel its own paste: \(results)")
        expect(keys == [55, 9, 9, 55], "default posting must emit a balanced full Command-V chord")
        expect(taps.count == 4 && taps.allSatisfy { $0 == .cgSessionEventTap },
               "synthetic keys must enter at session level, never the physical HID boundary")
        expect(hardwareFlags.intersection([.maskCommand, .maskShift, .maskControl, .maskAlternate]).isEmpty,
               "synthetic events must not pollute the hardware-state safety check")
    }

    private static func testIdleConstruction() {
        let h = Harness()
        _ = h.sender
        expect(h.made.isEmpty && h.keys.isEmpty, "construction must not construct/post events")
        expect(h.permissionChecks == 0 && h.modifierChecks == 0,
               "construction must not inspect global input state or request permission")
        expect(h.clock.pendingCount == 0, "construction must not schedule a paste")
    }

    private static func testFullChordAndDelays() {
        let h = Harness()
        h.start()
        expect(h.keys.isEmpty && h.results.isEmpty, "paste must not block or emit synchronously")
        expect(h.clock.delays == [0.15], "default clipboard settle delay must be 150ms")
        for count in [2, 3, 4] {
            h.clock.next()
            expect(h.keys == Array(chord.prefix(count)), "wrong chord order after \(count) events")
            if count < 4 { expect(h.results.isEmpty, "completion must wait for Command-up") }
        }
        h.expectFinished(.posted, keys: chord)
        expect(h.clock.delays == [0.15, 0.02, 0.02], "only key-ups may have asynchronous 20ms gaps")
        for (actual, expected) in zip(h.times, [0.15, 0.15, 0.17, 0.19]) {
            expect(abs(actual - expected) < 0.000_001, "incorrect event posting time")
        }
        expect(h.verifierCalls == 1 && h.verificationTimes == [0.15], "verify after the settle delay")
        expect(h.verificationKeyCounts == [0], "never hold a synthetic key during verification")
        expect(h.safeChecks.suffix(4) == [0, 1, 2, 3], "safety must be checked before every event")
        expect(h.completionKeyCounts == [4], "must finish only after complete chord")
        expect(h.made.map { Int($0.0) } == [55, 9, 9, 55], "must pre-create only Command and V")
        expect(h.made.map { $0.1 } == [true, true, false, false], "wrong event construction order")
    }

    private static func testConfigurableSettleDelay() {
        for delay in [0.0, 0.35] {
            let h = Harness()
            h.initialDelay = delay
            h.start()
            expect(h.clock.delays == [delay], "initialDelay initializer must be honored")
            expect(h.keys.isEmpty, "even zero initial delay must schedule rather than emit inline")
            h.expectFinished(.posted, keys: chord)
            expect(h.times.first == delay, "first event must use the configured settle delay")
        }
    }

    private static func testInitiallyUnsafe() {
        let h = Harness()
        h.safe = false
        h.start()
        h.expectFinished(.cancelled, keys: [])
        expect(h.made.isEmpty && h.clock.delays.isEmpty, "unsafe input must fail closed immediately")
    }

    private static func testCancellationAtEachBoundary() {
        let expected: [[Key]] = [[], chord, chord]
        for steps in 0...2 {
            let h = Harness()
            h.start()
            for _ in 0..<steps { h.clock.next() }
            h.safe = false
            h.clock.next()
            expect(h.results == [.cancelled], "safety loss after \(steps) turns must cancel")
            expect(h.keys == expected[steps], "must release only synthetic keys already down")
            let alreadyPosted = steps == 0 ? 0 : steps + 1
            let time = 0.15 + Double(steps) * 0.02
            for cleanupTime in h.times.dropFirst(alreadyPosted) {
                expect(abs(cleanupTime - time) < 0.000_001, "cleanup must release keys immediately")
            }
            h.expectFinished(.cancelled, keys: expected[steps])
        }
    }

    private static func testUnavailablePermission() {
        let h = Harness()
        h.permitted = false
        h.start()
        h.expectFinished(.unavailable, keys: [])
        expect(h.made.isEmpty && h.clock.delays.isEmpty, "no permission means no event preparation")
    }

    private static func testPermissionRevocation() {
        for steps in 0...2 {
            let h = Harness()
            h.start()
            for _ in 0..<steps { h.clock.next() }
            h.permitted = false
            h.expectFinished(.unavailable, keys: steps == 0 ? [] : chord)
        }
    }

    private static func testPartialEventConstructionFailure() {
        for failureAt in 1...4 {
            let h = Harness()
            h.failEventAt = failureAt
            h.start()
            h.expectFinished(.unavailable, keys: [])
            expect(h.made.count == failureAt, "must stop construction at the failed event")
            expect(h.clock.delays.isEmpty, "construction failure must not queue a partial chord")
        }
    }

    private static func testPhysicalModifiersInitiallyHeld() {
        for flag: CGEventFlags in [.maskShift, .maskAlternate, .maskControl, .maskCommand] {
            let h = Harness()
            h.modifiers = flag
            h.start()
            h.expectFinished(.modifiersHeld, keys: [])
            expect(h.made.isEmpty && h.clock.delays.isEmpty, "held modifiers must cancel without polling")
        }
    }

    private static func testPhysicalModifiersBecomeHeld() {
        for flag: CGEventFlags in [.maskShift, .maskAlternate, .maskControl, .maskCommand] {
            for steps in 0...2 {
                let h = Harness()
                h.start()
                for _ in 0..<steps { h.clock.next() }
                h.modifiers = flag
                h.expectFinished(.modifiersHeld, keys: steps == 0 ? [] : chord)
            }
        }
    }

    private static func testNonChordFlagsDoNotBlockOrLeak() {
        let h = Harness()
        h.modifiers = [.maskAlphaShift, .maskNumericPad, .maskSecondaryFn]
        h.start()
        h.expectFinished(.posted, keys: chord)
    }

    private static func testNoAutomaticRetryAfterPosting() {
        let h = Harness()
        h.start()
        h.expectFinished(.posted, keys: chord)
        h.safe = false
        h.modifiers = .maskShift
        h.clock.drain()
        expect(h.keys == chord && h.results == [.posted], "a posted paste must never retry")
    }

    private static func testOverlappingRequestsDoNotInterleave() {
        let h = Harness()
        h.start()
        var overlappingResults: [PasteKeyResult] = []
        h.sender.paste(while: { true }, completion: { overlappingResults.append($0) })
        expect(overlappingResults == [.cancelled], "reject a concurrent request rather than interleave")
        h.expectFinished(.posted, keys: chord)
        expect(overlappingResults == [.cancelled], "overlapping request must complete once")
    }

    private static func testExplicitSecondRequestIsAllowed() {
        let h = Harness()
        h.start()
        h.clock.drain()
        h.start()
        h.clock.drain()
        expect(h.results == [.posted, .posted], "a completed sender must allow explicit reuse")
        expect(h.keys == chord + chord, "each explicit request must have one complete chord")
    }

    private static func testCompletionMayStartNextRequest() {
        let h = Harness()
        var results: [PasteKeyResult] = []
        h.sender.paste(while: { true }, completion: { result in
            results.append(result)
            h.sender.paste(while: { true }, completion: { results.append($0) })
        })
        h.clock.drain()
        expect(results == [.posted, .posted], "release in-flight state before invoking completion")
        expect(h.keys == chord + chord, "completion-started paste must not overlap the previous chord")
    }

    private static func testBackgroundCallMarshalsToMain() {
        let h = Harness()
        _ = h.sender
        DispatchQueue.global().async { h.start() }
        let deadline = Date(timeIntervalSinceNow: 2)
        while h.clock.pendingCount == 0 && h.results.isEmpty && Date() < deadline {
            _ = RunLoop.current.run(mode: .default, before: Date(timeIntervalSinceNow: 0.001))
        }
        expect(h.clock.pendingCount == 1, "background entry must dispatch its work to main")
        h.expectFinished(.posted, keys: chord)
    }

    private static func testDelayedVerifierAndSameTurnDownPair() {
        let h = Harness()
        h.verifyImmediately = false
        h.start()
        expect(h.verifierCalls == 0, "must not verify until the initial delay has elapsed")
        h.clock.next()
        expect(h.verifierCalls == 1 && h.made.count == 4, "verify only after preparing all events")
        expect(h.keys.isEmpty && h.results.isEmpty, "hold no keys while async AX verification is pending")
        expect(h.clock.pendingCount == 0, "do not poll or schedule key-downs while awaiting verification")
        h.clock.elapse(by: 10)
        expect(h.keys.isEmpty, "even a long AX stall must not leave Command held")
        h.resolveVerification(true)
        expect(h.keys == [commandDown, vDown], "successful callback must emit both downs before returning")
        expect(h.times == [10.15, 10.15], "no intentional event-loop gap between verified down events")
        expect(h.clock.delays == [0.15, 0.02], "only V-up may be scheduled after the down-pair")
        expect(h.results.isEmpty, "completion still waits for key-ups")
        h.expectFinished(.posted, keys: chord)
    }

    private static func testVerifierRejectsChangedField() {
        let h = Harness()
        h.verifyImmediately = false
        h.start()
        h.clock.next()
        // Cached app/session safety remains true; fresh AX detects field B.
        h.resolveVerification(false)
        h.expectFinished(.cancelled, keys: [])
        expect(h.clock.delays == [0.15], "failed verification must not schedule any key events")
        h.resolveVerification(true)
        h.resolveVerification(false)
        h.expectFinished(.cancelled, keys: [])
    }

    private static func testSafetyChangesWhileVerifierPending() {
        let h = Harness()
        h.verifyImmediately = false
        h.start()
        h.clock.next()
        h.safe = false
        h.resolveVerification(true)
        h.expectFinished(.cancelled, keys: [])
    }

    private static func testPermissionChangesWhileVerifierPending() {
        let h = Harness()
        h.verifyImmediately = false
        h.start()
        h.clock.next()
        h.permitted = false
        h.resolveVerification(true)
        h.expectFinished(.unavailable, keys: [])
    }

    private static func testModifiersChangeWhileVerifierPending() {
        for flag: CGEventFlags in [.maskShift, .maskAlternate, .maskControl, .maskCommand] {
            let h = Harness()
            h.verifyImmediately = false
            h.start()
            h.clock.next()
            h.modifiers = flag
            h.resolveVerification(true)
            h.expectFinished(.modifiersHeld, keys: [])
        }
    }

    private static func testSafetyRecheckedBetweenDowns() {
        let h = Harness()
        h.afterEmission = { if h.keys.count == 1 { h.safe = false } }
        h.start()
        h.clock.next()
        expect(h.results == [.cancelled], "recheck safety synchronously before V-down")
        h.expectFinished(.cancelled, keys: [commandDown, commandUp])
        expect(h.clock.delays == [0.15], "cleanup after Command-down must not yield or schedule V")
        h.afterEmission = nil
    }

    private static func testPermissionRecheckedBetweenDowns() {
        let h = Harness()
        h.afterEmission = { if h.keys.count == 1 { h.permitted = false } }
        h.start()
        h.clock.next()
        expect(h.results == [.unavailable], "recheck permission synchronously before V-down")
        h.expectFinished(.unavailable, keys: [commandDown, commandUp])
        h.afterEmission = nil
    }

    private static func testModifiersRecheckedBetweenDowns() {
        for flag: CGEventFlags in [.maskShift, .maskAlternate, .maskControl, .maskCommand] {
            let h = Harness()
            h.afterEmission = { if h.keys.count == 1 { h.modifiers = flag } }
            h.start()
            h.clock.next()
            expect(h.results == [.modifiersHeld], "recheck modifiers synchronously before V-down")
            h.expectFinished(.modifiersHeld, keys: [commandDown, commandUp])
            h.afterEmission = nil
        }
    }

    private static func testDuplicateAndReentrantVerifierCallbacks() {
        let h = Harness()
        h.verifyImmediately = false
        h.start()
        h.clock.next()
        h.afterEmission = { if h.keys.count == 1 { h.resolveVerification(true) } }
        h.resolveVerification(true)
        h.resolveVerification(false)
        h.resolveVerification(true)
        expect(h.keys == [commandDown, vDown], "duplicate/reentrant callbacks must not replay down events")
        expect(h.clock.pendingCount == 1, "only one key-up chain may be queued")
        h.clock.next()
        h.resolveVerification(true)
        h.resolveVerification(false)
        h.expectFinished(.posted, keys: chord)
        h.resolveVerification(true)
        h.expectFinished(.posted, keys: chord)
        h.afterEmission = nil
    }

    private static func testLateCallbackCannotAffectNewAttempt() {
        let h = Harness()
        h.verifyImmediately = false
        h.start()
        h.clock.next()
        h.resolveVerification(true)
        h.clock.drain()
        h.start()
        h.clock.next()
        expect(h.verifierCalls == 2 && h.keys == chord, "second attempt must await its own verifier")
        h.resolveVerification(true, at: 0)
        h.resolveVerification(false, at: 0)
        expect(h.keys == chord && h.results == [.posted], "stale callbacks must not affect another attempt")
        expect(h.clock.pendingCount == 0, "stale callbacks must not queue keys for a new attempt")
        h.resolveVerification(true, at: 1)
        expect(h.keys == chord + [commandDown, vDown], "only the new verifier may start its down-pair")
        h.clock.drain()
        expect(h.results == [.posted, .posted] && h.keys == chord + chord, "two explicit attempts only")
    }

    private static func testBackgroundVerifierCallbackMarshalsToMain() {
        let h = Harness()
        h.verifyImmediately = false
        h.start()
        h.clock.next()
        guard let callback = h.verifierCallbacks.first else {
            expect(false, "expected a verifier callback to dispatch from background")
            return
        }
        DispatchQueue.global().async { callback(true) }
        let deadline = Date(timeIntervalSinceNow: 2)
        while h.keys.isEmpty && h.results.isEmpty && Date() < deadline {
            _ = RunLoop.current.run(mode: .default, before: Date(timeIntervalSinceNow: 0.001))
        }
        expect(h.keys == [commandDown, vDown], "background verification must deliver a main-turn down-pair")
        h.expectFinished(.posted, keys: chord)
    }

    static func main() {
        expect(Thread.isMainThread, "test runner must start on the main thread")
        test("extracted VoiceInk core constructs a complete chord without posting") {
            guard let prepared = VoiceInkCommandV() else { expect(false, "construct upstream chord"); return }
            expect(prepared.events.map { $0.getIntegerValueField(.keyboardEventKeycode) } == [55, 9, 9, 55], "upstream core constructs Command down, V down/up, Command up")
            expect(prepared.events.map { $0.flags } == [.maskCommand, .maskCommand, .maskCommand, []], "upstream core sets explicit Command flags and releases them")
            expect(prepared.events.map { $0.type } == [.flagsChanged, .keyDown, .keyUp, .flagsChanged], "upstream core preserves native key transitions")
        }
        test("default posting cannot mistake synthetic Command for a physical key", testDefaultPostingPreservesHardwareState)
        test("idle construction has no system side effects", testIdleConstruction)
        test("complete Command-V chord, explicit flags, and asynchronous timing", testFullChordAndDelays)
        test("configurable initial delay including zero", testConfigurableSettleDelay)
        test("initially unsafe request", testInitiallyUnsafe)
        test("cancellation at every chord boundary and balanced cleanup", testCancellationAtEachBoundary)
        test("unavailable posting permission", testUnavailablePermission)
        test("permission revocation and balanced cleanup", testPermissionRevocation)
        test("failure constructing any event cannot post a partial chord", testPartialEventConstructionFailure)
        test("each physical chord modifier initially held", testPhysicalModifiersInitiallyHeld)
        test("each physical chord modifier pressed at every boundary", testPhysicalModifiersBecomeHeld)
        test("unrelated physical flags do not leak into synthetic events", testNonChordFlagsDoNotBlockOrLeak)
        test("no automatic retry after posting", testNoAutomaticRetryAfterPosting)
        test("overlapping requests cannot interleave", testOverlappingRequestsDoNotInterleave)
        test("explicit sender reuse", testExplicitSecondRequestIsAllowed)
        test("completion may start another request", testCompletionMayStartNextRequest)
        test("background callers and all callbacks use main thread", testBackgroundCallMarshalsToMain)
        test("delayed verifier holds no keys and returns a same-turn down-pair", testDelayedVerifierAndSameTurnDownPair)
        test("fresh verifier rejects a changed field despite cached safety", testVerifierRejectsChangedField)
        test("cancellation while verifier is pending", testSafetyChangesWhileVerifierPending)
        test("permission loss while verifier is pending", testPermissionChangesWhileVerifierPending)
        test("physical modifiers pressed while verifier is pending", testModifiersChangeWhileVerifierPending)
        test("safety loss between down events cleans up without V", testSafetyRecheckedBetweenDowns)
        test("permission loss between down events cleans up without V", testPermissionRecheckedBetweenDowns)
        test("physical modifiers between down events clean up without V", testModifiersRecheckedBetweenDowns)
        test("duplicate and reentrant verifier callbacks cannot replay chord", testDuplicateAndReentrantVerifierCallbacks)
        test("late verifier callback cannot affect a new attempt", testLateCallbackCannotAffectNewAttempt)
        test("background verifier completion marshals to main", testBackgroundVerifierCallbackMarshalsToMain)
        print("PasteKeySenderTest: \(testCount) tests, \(failures) failures")
        if failures != 0 { exit(1) }
    }
}
