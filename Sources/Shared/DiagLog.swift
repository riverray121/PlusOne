import Foundation

// Append-only diagnostic log shared by the app and every extension, kept in
// the App Group container at Library/Logs/plusone.log so it can be pulled off
// a device (`devicectl device copy from --domain-type appGroupDataContainer`).
// Each line is "<ISO 8601 time> [<process>] <message>". The file rolls over
// to plusone.1.log past `maxBytes`, so the pair never exceeds twice that.
// Messages carry no frames, tokens or personal data: counts, ids and states
// only.
enum DiagLog {
    private static let maxBytes = 2 * 1024 * 1024
    private static let queue = DispatchQueue(label: "com.riverray.plusone.diaglog")
    private static let formatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()
    private static let process = Bundle.main.bundleURL.deletingPathExtension().lastPathComponent

    private static var directory: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: AppGroup.suite)?
            .appendingPathComponent("Library/Logs", isDirectory: true)
    }

    static func log(_ message: String) {
        let line = "\(formatter.string(from: Date())) [\(process)] \(message)\n"
        queue.async { write(line) }
    }

    // Writes on the caller's thread. For extension callbacks, which can be
    // suspended as soon as they return, before an async write runs.
    static func logNow(_ message: String) {
        let line = "\(formatter.string(from: Date())) [\(process)] \(message)\n"
        queue.sync { write(line) }
    }

    private static func write(_ line: String) {
        guard let directory, let data = line.data(using: .utf8) else { return }
        let fileManager = FileManager.default
        try? fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appendingPathComponent("plusone.log")
        if let size = (try? fileManager.attributesOfItem(atPath: file.path))?[.size] as? Int, size > maxBytes {
            let rolled = directory.appendingPathComponent("plusone.1.log")
            try? fileManager.removeItem(at: rolled)
            try? fileManager.moveItem(at: file, to: rolled)
        }
        if let handle = try? FileHandle(forWritingTo: file) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: data)
        } else {
            try? data.write(to: file)
        }
    }
}

// Whether the phone is locked, as seen from any process. The app writes a
// probe file with complete data protection while unlocked; that file is
// unreadable from about ten seconds after the phone locks until it unlocks.
// Lets the log show whether use counted against a break could have been on
// this phone at all.
enum LockProbe {
    private static var url: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: AppGroup.suite)?
            .appendingPathComponent("Library/LockProbe/probe")
    }

    // Called by the app in the foreground, when the phone is unlocked.
    static func prepare() {
        guard let url, !FileManager.default.fileExists(atPath: url.path) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? Data("unlocked".utf8).write(to: url, options: .completeFileProtection)
    }

    // nil when the probe file does not exist yet.
    static var isLocked: Bool? {
        guard let url, FileManager.default.fileExists(atPath: url.path) else { return nil }
        return (try? Data(contentsOf: url)) == nil
    }
}
