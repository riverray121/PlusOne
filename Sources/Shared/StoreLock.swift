import Foundation

// Serializes read-modify-write updates of shared state across the app and
// its extensions. iOS can deliver several monitor callbacks at the same
// moment, as when two breaks start on the same minute; without this, each
// reads the same value and the last write drops the other's change.
enum StoreLock {
    private static let path = FileManager.default
        .containerURL(forSecurityApplicationGroupIdentifier: AppGroup.suite)?
        .appendingPathComponent("Library/store.lock").path

    static func run<T>(_ body: () -> T) -> T {
        guard let path else { return body() }
        let fd = open(path, O_CREAT | O_RDWR, 0o600)
        guard fd >= 0 else { return body() }
        defer { close(fd) }
        flock(fd, LOCK_EX)
        defer { flock(fd, LOCK_UN) }
        return body()
    }
}
