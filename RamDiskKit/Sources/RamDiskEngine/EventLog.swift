import Foundation

/// A small history of workspace events on the SSD. One rotation keeps it under twice `limit`.
struct EventLog {
    static let limit: UInt64 = 256 << 10
    let url: URL

    init(support: URL) {
        url = support.appendingPathComponent("events.jsonl")
    }

    private var previous: URL { url.deletingPathExtension().appendingPathExtension("1.jsonl") }

    func record(_ event: String, _ fields: [String: Any]) {
        var entry = fields
        entry["event"] = event
        entry["time"] = ISO8601DateFormatter().string(from: Date())
        guard var line = try? JSONSerialization.data(withJSONObject: entry, options: [.sortedKeys, .withoutEscapingSlashes]) else { return }
        line.append(0x0A)
        let size = ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? NSNumber)?.uint64Value ?? 0
        if size > Self.limit {
            try? FileManager.default.removeItem(at: previous)
            try? FileManager.default.moveItem(at: url, to: previous)
        }
        if let handle = try? FileHandle(forWritingTo: url) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: line)
        } else {
            FileManager.default.createFile(atPath: url.path, contents: line, attributes: [.posixPermissions: 0o600])
        }
    }

    func recent(_ count: Int) -> [String] {
        let text = [previous, url].compactMap { try? String(contentsOf: $0, encoding: .utf8) }.joined()
        return text.split(separator: "\n").suffix(count).map(String.init)
    }
}
