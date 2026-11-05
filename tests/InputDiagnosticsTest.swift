import Foundation

@main struct InputDiagnosticsTest {
    static func expect(_ value: @autoclosure () -> Bool, _ message: String) {
        if !value() { fputs("FAIL: \(message)\n", stderr); exit(1) }
    }
    static func main() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("mouse-voice-diagnostics-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("events.jsonl")
        let log = InputDiagnostics(url: url, maximumBytes: 512)
        let session = FocusSession(pid: 42)
        log.record(.focusRead, session: session, reason: "ax_cannot_complete", axError: -25204)
        log.record(.pasteResult, reason: "synthetic secret sentence that must not be logged")
        log.flush()
        let data = try String(contentsOf: url, encoding: .utf8)
        expect(data.contains("ax_cannot_complete") && data.contains("redacted"), "retain safe reason codes only")
        expect(!data.contains("secret sentence"), "never accept arbitrary diagnostic text")
        let lines = data.split(separator: "\n")
        for line in lines {
            let row = try JSONSerialization.jsonObject(with: Data(line.utf8)) as! [String: Any]
            expect(Set(row.keys).isSubset(of: ["time", "event", "session", "targetPID", "reason", "axError"]), "only metadata fields are allowed")
        }
        let permissions = try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as! NSNumber
        expect(permissions.intValue & 0o777 == 0o600, "log is owner-only")
        for _ in 0..<30 { log.record(.pasteResult, session: session, reason: "keys_posted") }
        log.flush()
        for path in [url, url.appendingPathExtension("1")] {
            let size = try FileManager.default.attributesOfItem(atPath: path.path)[.size] as! NSNumber
            expect(size.uint64Value <= 512, "bounded log with only one rotated copy")
        }
        print("Input diagnostics tests passed (metadata-only, redaction, 0600 permissions, bounded rotation)")
    }
}
