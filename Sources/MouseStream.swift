import Foundation

// State shared by the live HID callback and the deterministic stream tests.
final class MouseStream {
    private(set) var data = Data()
    private(set) var packetCount = 0
    private(set) var lastTime: TimeInterval = 0
    let maxPackets = 4200 // roughly one minute at 16 kHz

    static func isValid(_ bytes: Data) -> Bool {
        guard bytes.count == 121 else { return false }
        let i = bytes.startIndex
        return bytes[i] == 0xa5 && bytes[i + 1] == 0x77 && bytes[i + 2] == 0x41 && bytes[i + 4] <= 88
    }

    @discardableResult
    func append(_ bytes: Data, at time: TimeInterval) -> Bool {
        guard Self.isValid(bytes), packetCount < maxPackets else { return false }
        data.append(bytes)
        packetCount += 1
        lastTime = time
        return true
    }

    func shouldFinish(at time: TimeInterval) -> Bool {
        packetCount > 0 && (time - lastTime >= 0.8 || packetCount >= maxPackets)
    }

    func reset() { data.removeAll(keepingCapacity: false); packetCount = 0; lastTime = 0 }
}
