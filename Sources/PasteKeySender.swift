import Foundation
import CoreGraphics

enum PasteKeyResult: Equatable {
    /// The complete chord was posted, not proof that the target accepted it.
    case posted
    /// The chord was aborted. If V-down was already posted, paste may have occurred.
    case cancelled
    case unavailable
    case modifiersHeld
}

/// A single, non-retrying Command-V chord. Does not access the clipboard, inspect
/// focused elements, activate an application, or send Return/Enter.
///
/// All dependencies and completion callbacks run on the main thread. An injected
/// scheduler must enqueue each callback once on main, asynchronously after its
/// delay. An injected emitter replaces (never supplements) system event posting.
final class PasteKeySender {
    typealias Scheduler = (TimeInterval, @escaping () -> Void) -> Void
    typealias EventFactory = VoiceInkCommandV.EventFactory

    private final class Attempt {
        let isSafe: () -> Bool
        let completion: (PasteKeyResult) -> Void
        // Keep the private source alive through the final synthetic key release.
        var source: CGEventSource?
        var events: [CGEvent] = []
        var nextIndex = 0
        var awaitingVerification = false
        var commandIsDown = false
        var vIsDown = false

        init(isSafe: @escaping () -> Bool, completion: @escaping (PasteKeyResult) -> Void) {
            self.isSafe = isSafe
            self.completion = completion
        }
    }

    private let initialDelay: TimeInterval
    private let schedule: Scheduler
    private let emit: (CGEvent) -> Void
    private let hasPermission: () -> Bool
    private let physicalModifiers: () -> CGEventFlags
    private let makeEvent: EventFactory
    private var current: Attempt?

    init(
        initialDelay: TimeInterval = 0.15,
        schedule: @escaping Scheduler = { delay, body in
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: body)
        },
        emit: ((CGEvent) -> Void)? = nil,
        postEvent: @escaping (CGEvent, CGEventTapLocation) -> Void = { event, tap in event.post(tap: tap) },
        hasPermission: @escaping () -> Bool = { CGPreflightPostEventAccess() },
        physicalModifiers: @escaping () -> CGEventFlags = {
            CGEventSource.flagsState(.hidSystemState)
        },
        makeEvent: @escaping EventFactory = VoiceInkCommandV.makeEvent
    ) {
        self.initialDelay = initialDelay
        self.schedule = schedule
        // Inject at the session boundary. Posting at the HID boundary feeds our
        // synthetic Command into flagsState(.hidSystemState) on real macOS,
        // so the physical-modifier guard otherwise cancels its own chord.
        self.emit = emit ?? { postEvent($0, .cgSessionEventTap) }
        self.hasPermission = hasPermission
        self.physicalModifiers = physicalModifiers
        self.makeEvent = makeEvent
    }

    /// `verifyTarget` is invoked on main after settling, with no synthetic keys
    /// held. It must initiate nonblocking work and report its result through the
    /// callback (on any thread). Only its first result for this attempt is used.
    /// A successful result posts both key-downs in one main-thread call stack;
    /// this removes intentional yields, not the cross-process focus race itself.
    /// `initialDelay: 0` still schedules verification asynchronously. Concurrent
    /// requests are rejected with `.cancelled`, without interrupting a live chord.
    /// No result should trigger an automatic retry: an aborted chord can already
    /// have posted V-down. Cleanup key-ups are attempted even after safety or
    /// permission is lost; they never introduce a new key-down.
    func paste(
        while isSafe: @escaping () -> Bool,
        verifyTarget: @escaping (@escaping (Bool) -> Void) -> Void = { $0(true) },
        completion: @escaping (PasteKeyResult) -> Void
    ) {
        guard Thread.isMainThread else {
            DispatchQueue.main.async {
                self.paste(while: isSafe, verifyTarget: verifyTarget, completion: completion)
            }
            return
        }
        guard current == nil else {
            completion(.cancelled)
            return
        }

        let attempt = Attempt(isSafe: isSafe, completion: completion)
        current = attempt
        if let reason = refusal(for: attempt) {
            finish(attempt, with: reason)
            return
        }

        // Use a private source AND session-level posting to keep synthetic
        // Command state out of the HID state queried above. Never prepare a
        // chord incrementally: a failed Command-up allocation must emit nothing.
        guard let chord = VoiceInkCommandV(makeEvent: makeEvent) else {
            finish(attempt, with: .unavailable)
            return
        }
        attempt.source = chord.source
        attempt.events = chord.events
        schedule(initialDelay) { self.beginVerification(attempt, verifyTarget: verifyTarget) }
    }

    private func beginVerification(
        _ attempt: Attempt,
        verifyTarget: (@escaping (Bool) -> Void) -> Void
    ) {
        precondition(Thread.isMainThread)
        guard current === attempt else { return }
        if let reason = refusal(for: attempt) {
            finish(attempt, with: reason)
            return
        }
        attempt.awaitingVerification = true
        verifyTarget { valid in
            if Thread.isMainThread {
                self.completeVerification(attempt, valid: valid)
            } else {
                DispatchQueue.main.async {
                    self.completeVerification(attempt, valid: valid)
                }
            }
        }
    }

    private func completeVerification(_ attempt: Attempt, valid: Bool) {
        precondition(Thread.isMainThread)
        guard current === attempt, attempt.awaitingVerification else { return }
        // Consume before running client safety checks or emitting anything, so
        // duplicate and reentrant callbacks cannot introduce another chord.
        attempt.awaitingVerification = false
        guard valid else {
            finish(attempt, with: .cancelled)
            return
        }
        // advance rechecks permission, physical modifiers, and isSafe after AX
        // has returned and immediately before introducing any synthetic key.
        advance(attempt)
    }

    private func refusal(for attempt: Attempt) -> PasteKeyResult? {
        if !hasPermission() { return .unavailable }
        let chordModifiers: CGEventFlags = [.maskShift, .maskAlternate, .maskControl, .maskCommand]
        if !physicalModifiers().intersection(chordModifiers).isEmpty { return .modifiersHeld }
        // The coordinator's session/focus/clipboard check is the final gate,
        // immediately before each event, particularly V-down.
        if !attempt.isSafe() { return .cancelled }
        return nil
    }

    private func advance(_ attempt: Attempt) {
        precondition(Thread.isMainThread)
        guard current === attempt else { return }
        if let reason = refusal(for: attempt) {
            finish(attempt, with: reason)
            return
        }

        let index = attempt.nextIndex
        switch index {
        case 0: attempt.commandIsDown = true
        case 1: attempt.vIsDown = true
        case 2: attempt.vIsDown = false
        default: attempt.commandIsDown = false
        }
        attempt.nextIndex += 1
        emit(attempt.events[index])
        if index == 0 {
            // Do not yield after fresh verification: recheck safety and post
            // V-down in this same main turn, never after another timer fires.
            advance(attempt)
        } else if attempt.nextIndex == 4 {
            finish(attempt, with: .posted)
        } else {
            schedule(0.02) { self.advance(attempt) }
        }
    }

    private func finish(_ attempt: Attempt, with result: PasteKeyResult) {
        precondition(Thread.isMainThread)
        guard current === attempt else { return }
        attempt.awaitingVerification = false
        // Reuse the pre-created key-ups. Do not gate these releases on focus,
        // permission, or physical modifiers: never leave synthetic keys down.
        if attempt.vIsDown {
            attempt.vIsDown = false
            emit(attempt.events[2])
        }
        if attempt.commandIsDown {
            attempt.commandIsDown = false
            emit(attempt.events[3])
        }
        current = nil
        attempt.completion(result)
    }
}
