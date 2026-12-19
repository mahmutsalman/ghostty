import Foundation

/// Custom fork: a small file that must survive the power going out (his ask 2026-12-17: "sometimes
/// my computer gets shut down … I don't want to lose anything").
///
/// `Data.write(options: .atomic)` swaps the file in one step, but does not wait for the bytes to
/// reach the disk: a power cut a moment later can leave the NEW name on EMPTY contents. So:
/// - the bytes are forced to the disk BEFORE the swap (`F_FULLFSYNC`), and
/// - the version before this one stays next to it as `<name>.previous`, read when the main file
///   is missing or damaged.
enum DurableFile {
    static func previousURL(of url: URL) -> URL { url.appendingPathExtension("previous") }

    static func exists(_ url: URL) -> Bool {
        FileManager.default.fileExists(atPath: url.path)
            || FileManager.default.fileExists(atPath: previousURL(of: url).path)
    }

    static func write(_ data: Data, to url: URL) throws {
        let files = FileManager.default
        try files.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)

        let temporary = url.appendingPathExtension("writing")
        try data.write(to: temporary)
        let handle = try FileHandle(forWritingTo: temporary)
        let synced = fcntl(handle.fileDescriptor, F_FULLFSYNC) == 0 || fsync(handle.fileDescriptor) == 0
        let syncError = errno
        try handle.close()
        guard synced else { throw POSIXError(POSIXErrorCode(rawValue: syncError) ?? .EIO) }

        // A second name for the current file, so there is no moment with neither on disk.
        if files.fileExists(atPath: url.path) {
            let previous = previousURL(of: url)
            unlink(previous.path)
            link(url.path, previous.path)
        }
        guard rename(temporary.path, url.path) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }

    /// The newest version that decodes. A damaged main file is moved to `<name>.damaged`, so the next
    /// write cannot make it the `.previous` copy.
    static func read<T>(_ url: URL, decode: (Data) throws -> T) -> (value: T, usedPrevious: Bool)? {
        if let data = try? Data(contentsOf: url) {
            if let value = try? decode(data) { return (value, false) }
            let damaged = url.appendingPathExtension("damaged")
            unlink(damaged.path)
            rename(url.path, damaged.path)
        }
        guard let data = try? Data(contentsOf: previousURL(of: url)), let value = try? decode(data) else { return nil }
        return (value, true)
    }
}
