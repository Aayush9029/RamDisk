import Darwin
import Foundation

struct Snapshot: Sendable {
    struct Failure: LocalizedError {
        var errorDescription: String?
        init(_ reason: String) { errorDescription = reason }
    }

    struct FilesChanged: LocalizedError {
        var errorDescription: String? { "Files changed during the backup. Pause writes and try again." }
    }

    struct Cancelled: LocalizedError {
        var errorDescription: String? { "The backup was cancelled." }
    }

    struct TimedOut: LocalizedError {
        var errorDescription: String? { "The backup timed out." }
    }

    static let defaultTimeout: TimeInterval = 120
    static let matchTimeout: TimeInterval = 60

    let url: URL
    var rsyncPath: String = "/usr/bin/rsync"
    var syncTimeout: TimeInterval = Snapshot.defaultTimeout
    var verifyTimeout: TimeInterval = Snapshot.matchTimeout

    var exists: Bool {
        var info = stat()
        return lstat(url.path, &info) == 0 || errno != ENOENT
    }

    func save(from root: String, cancellation: CancellationToken? = nil) throws {
        if cancellation?.isCancelled == true { throw Cancelled() }
        let replacing = exists
        if replacing {
            guard PrivateDirectory.isDirectory(url.path) else { throw Failure("Check the backup at \(url.path).") }
            if try matches(root, url.path, cancellation: cancellation) { return }
        }
        let stage = url.deletingLastPathComponent().appendingPathComponent(".copy-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: stage, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: stage) }
        let options = replacing ? ["--link-dest=\(url.path)"] : []
        try sync(root, stage.path, options: options, timeout: syncTimeout, cancellation: cancellation)
        try Workspaces.copyReservations(from: root, to: stage.path)
        guard try matches(root, stage.path, cancellation: cancellation) else { throw FilesChanged() }
        if cancellation?.isCancelled == true { throw Cancelled() }
        let flag = replacing ? RENAME_SWAP : RENAME_EXCL
        guard renamex_np(stage.path, url.path, UInt32(flag)) == 0 else {
            throw Failure("Could not publish the backup. \(String(cString: strerror(errno)))")
        }
    }

    func restore(to root: String, cancellation: CancellationToken? = nil) throws {
        if cancellation?.isCancelled == true { throw Cancelled() }
        guard PrivateDirectory.isDirectory(url.path) else { throw Failure("Cannot read the backup at \(url.path).") }
        try sync(url.path, root, options: [], timeout: syncTimeout, cancellation: cancellation)
        try Workspaces.copyReservations(from: url.path, to: root)
        guard try matches(url.path, root, cancellation: cancellation) else { throw Failure("Could not verify the restored files.") }
    }

    private func matches(_ source: String, _ destination: String, cancellation: CancellationToken?) throws -> Bool {
        try sync(source, destination, options: ["--dry-run", "--itemize-changes", "--delete"], timeout: verifyTimeout, cancellation: cancellation)
            .split(separator: "\n").allSatisfy { $0.hasPrefix("skipping non-regular file") }
            && Workspaces.reservations(root: source, relative: true) == Workspaces.reservations(root: destination, relative: true)
    }

    @discardableResult
    private func sync(
        _ source: String,
        _ destination: String,
        options: [String],
        timeout: TimeInterval? = nil,
        cancellation: CancellationToken? = nil
    ) throws -> String {
        let effectiveTimeout = timeout ?? syncTimeout
        let excludes = DiskManager.reservedNames.sorted().map { "--exclude=/\($0)" }
        let timeoutOption = "--timeout=\(max(1, Int(ceil(effectiveTimeout))))"
        // A noowners APFS volume can report a different group for a hard-linked backup file.
        // An agent can leave a socket or a pipe in its workspace. rsync cannot copy them, and a backup does not need them.
        let result = Shell.run(
            rsyncPath,
            ["-acx", "--no-group", "--no-specials", "--no-devices", timeoutOption] + options + excludes + [source + "/", destination + "/"],
            timeout: effectiveTimeout,
            cancellation: cancellation
        )
        if result.cancelled { throw Cancelled() }
        if result.timedOut { throw TimedOut() }
        guard result.succeeded else { throw Failure("File copy failed. \(result.message)") }
        return result.output
    }
}

/// Clients keep one pathname across mount cycles. Only redirect new opens after
/// the destination has been verified. Never replace a real file or directory.
struct TemporaryFolder {
    let support: URL
    var link: URL { support.appendingPathComponent("Temporary") }

    func redirect(to root: String?) throws {
        let manager = FileManager.default
        let current = try? manager.destinationOfSymbolicLink(atPath: link.path)
        guard let root else {
            if current != nil { try manager.removeItem(at: link) }
            return
        }
        let target = root + "/tmp"
        guard PrivateDirectory.contains(target, under: root) else {
            throw Snapshot.Failure("Check the temporary folder at \(target).")
        }
        if current == target { return }
        let stage = support.appendingPathComponent(".temporary-\(UUID().uuidString)")
        try manager.createSymbolicLink(atPath: stage.path, withDestinationPath: target)
        defer { try? manager.removeItem(at: stage) }
        guard renamex_np(stage.path, link.path, current == nil ? UInt32(RENAME_EXCL) : 0) == 0 else {
            throw Snapshot.Failure("Could not switch the temporary folder at \(link.path).")
        }
    }
}
