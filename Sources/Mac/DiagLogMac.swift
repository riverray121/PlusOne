import Foundation

// Append-only diagnostic log for PlusOne for Mac at
// ~/Library/Containers/com.riverray.PlusOneMac/Data/Library/Logs/plusone.log,
// capped by rolling over to plusone.1.log.
enum DiagLogMac {
    private static let maxBytes = 2 * 1024 * 1024
    private static let queue = DispatchQueue(label: "com.riverray.plusone.mac.log")

    static func log(_ message: String) {
        let line = "\(ISO8601DateFormatter().string(from: Date())) \(message)\n"
        queue.async {
            let fileManager = FileManager.default
            guard let directory = fileManager.urls(for: .libraryDirectory, in: .userDomainMask).first?
                .appendingPathComponent("Logs", isDirectory: true) else { return }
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
                try? handle.write(contentsOf: Data(line.utf8))
            } else {
                try? Data(line.utf8).write(to: file)
            }
        }
    }
}
