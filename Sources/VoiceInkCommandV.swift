// Extracted from VoiceInk (Beingpax/VoiceInk), CursorPaster.pasteFromClipboard.
// Upstream commit: 5c95ff971687f71655a26b0c531833ac4414011b
// Source: https://github.com/Beingpax/VoiceInk/blob/5c95ff971687f71655a26b0c531833ac4414011b/VoiceInk/Infrastructure/SystemIntegration/Paste/CursorPaster.swift#L299-L335
// License: GNU General Public License v3; local copy: ThirdParty/VoiceInk/LICENSE.
// Upstream LICENSE:
// https://github.com/Beingpax/VoiceInk/blob/5c95ff971687f71655a26b0c531833ac4414011b/LICENSE
// Local adaptation: isolate event preparation, inject the event factory, fail
// on source allocation, and clear autorepeat. PasteKeySender owns permission,
// scheduling, cancellation/key releases and .cgSessionEventTap posting instead
// of upstream's .cghidEventTap. No clipboard or application dependencies.
import CoreGraphics

struct VoiceInkCommandV {
    typealias EventFactory = (CGEventSource, CGKeyCode, Bool) -> CGEvent?
    let source: CGEventSource
    let events: [CGEvent]
    static let makeEvent: EventFactory = { source, key, down in
        CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: down)
    }

    init?(makeEvent: EventFactory = VoiceInkCommandV.makeEvent) {
        guard let source = CGEventSource(stateID: .privateState) else { return nil }

        guard let cmdDown = makeEvent(source, 0x37, true),
            let vDown = makeEvent(source, 0x09, true),
            let vUp = makeEvent(source, 0x09, false),
            let cmdUp = makeEvent(source, 0x37, false)
        else { return nil }

        cmdDown.flags = .maskCommand
        vDown.flags = .maskCommand
        vUp.flags = .maskCommand
        cmdUp.flags = []

        self.source = source
        self.events = [cmdDown, vDown, vUp, cmdUp]
        for event in events { event.setIntegerValueField(.keyboardEventAutorepeat, value: 0) }
    }
}
