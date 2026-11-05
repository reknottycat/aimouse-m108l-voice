import Foundation

// Deliberately has no speech, clipboard, window-title or input-value field.
final class InputDiagnostics {
    enum Event: String { case focusRead = "focus_read", captureFinished = "capture_finished", pasteResult = "paste_result", permissionCheck = "permission_check" }
    private let queue = DispatchQueue(label: "local.mousevoice.input-diagnostics", qos: .utility)
    let url: URL
    private let maximumBytes: UInt64
    init(url: URL, maximumBytes: UInt64 = 65_536) { self.url = url; self.maximumBytes = maximumBytes }
    func record(_ event: Event, session: FocusSession? = nil, reason: String? = nil, axError: Int32? = nil) {
        var record: [String: Any] = ["time": Date().timeIntervalSince1970, "event": event.rawValue]
        if let session { record["session"] = session.id.uuidString; if let pid = session.pid { record["targetPID"] = Int(pid) } }
        if let reason {
            let safe = reason.utf8.count <= 64 && reason.utf8.allSatisfy { (97...122).contains($0) || (48...57).contains($0) || $0 == 95 }
            record["reason"] = safe ? reason : "redacted"
        }
        if let axError { record["axError"] = Int(axError) }
        guard var data = try? JSONSerialization.data(withJSONObject: record, options: [.sortedKeys]) else { return }
        data.append(10)
        let line = data
        queue.async {
            let fm = FileManager.default
            do {
                try fm.createDirectory(at: self.url.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                let size = (try? fm.attributesOfItem(atPath: self.url.path)[.size] as? UInt64) ?? 0
                if size + UInt64(line.count) > self.maximumBytes {
                    let previous = self.url.appendingPathExtension("1")
                    try? fm.removeItem(at: previous)
                    if fm.fileExists(atPath: self.url.path) { try fm.moveItem(at: self.url, to: previous) }
                }
                if !fm.fileExists(atPath: self.url.path) {
                    guard fm.createFile(atPath: self.url.path, contents: nil, attributes: [.posixPermissions: 0o600]) else { return }
                }
                try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: self.url.path)
                let handle = try FileHandle(forWritingTo: self.url)
                defer { try? handle.close() }
                try handle.seekToEnd(); try handle.write(contentsOf: line)
            } catch { /* A diagnostic write must never break input. */ }
        }
    }
    func flush() { queue.sync {} }
}
