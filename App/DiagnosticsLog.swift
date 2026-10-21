import Foundation

/// Keeps a small log on the phone itself, so a test done away from the computer can still be examined afterwards.
/// It is copied off with `devicectl device copy from … --source Documents/festy-diagnostics.log`.
enum DiagnosticsLog {
    private static let queue = DispatchQueue(label: "festy.diagnostics")
    private static let maxBytes = 600_000
    private static let keepBytes = 300_000

    private static let url: URL = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("festy-diagnostics.log")

    private static let stamp: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    static func write(_ text: String) {
        // Debug builds only: a release build must not mirror mesh lines into the system log.
        #if DEBUG
        NSLog("[Festy] %@", text)
        #endif
        let line = "\(stamp.string(from: Date())) \(text)\n"
        queue.async {
            guard let data = line.data(using: .utf8) else { return }
            if let handle = try? FileHandle(forWritingTo: url) {
                defer { try? handle.close() }
                _ = try? handle.seekToEnd()
                try? handle.write(contentsOf: data)
                if let size = try? handle.offset(), size > UInt64(maxBytes) { trim() }
            } else {
                try? data.write(to: url)
            }
        }
    }

    /// Keeps only the newest part, so the file can't grow without limit.
    private static func trim() {
        guard let all = try? Data(contentsOf: url), all.count > keepBytes else { return }
        try? all.suffix(keepBytes).write(to: url)
    }
}
