import Foundation
import IOKit.hid

// Only this serial queue touches the manager, timer and inbox. No AX, AppKit,
// file IO or model inference runs in an HID callback; opening remains nonexclusive.
final class MouseHIDInput {
    private let queue = DispatchQueue(label: "local.mousevoice.hid", qos: .userInitiated)
    private let inbox = MouseReportBuffer()
    private var manager: IOHIDManager?
    private var timer: DispatchSourceTimer?
    private let delivery = MouseDeliveryGate()
    private var stopping = false
    let onBatch: (MouseHIDInput, MouseReportBatch, TimeInterval) -> Void

    init(onBatch: @escaping (MouseHIDInput, MouseReportBatch, TimeInterval) -> Void) {
        self.onBatch = onBatch
    }

    func start() -> (error: IOReturn, deviceCount: Int) {
        queue.sync {
            precondition(manager == nil && !stopping)
            let hid = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
            IOHIDManagerSetDeviceMatching(hid, [kIOHIDVendorIDKey: 0x248A, kIOHIDProductIDKey: 0x71AC] as CFDictionary)
            let callback: IOHIDReportCallback = { context, result, _, _, reportID, bytes, length in
                guard result == kIOReturnSuccess, reportID == 0xA5, length == 121, let context else { return }
                let input = Unmanaged<MouseHIDInput>.fromOpaque(context).takeUnretainedValue()
                guard !input.stopping else { return }
                input.inbox.append(Data(bytes: bytes, count: length), at: ProcessInfo.processInfo.systemUptime)
            }
            IOHIDManagerRegisterInputReportCallback(hid, callback, Unmanaged.passUnretained(self).toOpaque())
            let opened = IOHIDManagerOpen(hid, IOOptionBits(kIOHIDOptionsTypeNone))
            guard opened == kIOReturnSuccess else { return (opened, 0) }
            manager = hid
            IOHIDManagerSetDispatchQueue(hid, queue)
            // Retain the callback context until cancellation has drained all HID
            // events, as required by IOHIDManager's dispatch-queue API.
            IOHIDManagerSetCancelHandler(hid) { [self] in manager = nil }
            IOHIDManagerActivate(hid)
            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.schedule(deadline: .now() + .milliseconds(100), repeating: .milliseconds(100), leeway: .milliseconds(15))
            timer.setEventHandler { [weak self] in self?.flush() }
            self.timer = timer
            timer.resume()
            let count = (IOHIDManagerCopyDevices(hid) as? Set<IOHIDDevice>)?.count ?? 0
            return (kIOReturnSuccess, count)
        }
    }

    private func flush() {
        guard !stopping, delivery.shouldDeliver(hasUpdates: inbox.hasUpdates, lastReportTime: inbox.lastReportTime) else { return }
        let now = ProcessInfo.processInfo.systemUptime
        // Quiet tails stop only after main has ACKed a snapshot beyond the
        // 0.8-second idle boundary. A stalled UI still receives a final tick.
        let batch = inbox.drain()
        delivery.begin(at: now)
        DispatchQueue.main.async { [self] in
            onBatch(self, batch, now)
            queue.async { [self] in delivery.acknowledge() }
        }
    }

    func stop() {
        queue.async { [self] in
            guard !stopping else { return }
            stopping = true
            timer?.cancel(); timer = nil; inbox.reset()
            if let hid = manager {
                IOHIDManagerClose(hid, IOOptionBits(kIOHIDOptionsTypeNone))
                IOHIDManagerCancel(hid)
            }
        }
    }
}
