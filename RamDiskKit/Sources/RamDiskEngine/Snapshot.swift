import Darwin
import Foundation

struct Snapshot {
    struct Failure: LocalizedError {
        var errorDescription: String?
        init(_ reason: String) { errorDescription = reason }
    }

    struct FilesChanged: LocalizedError {
        var errorDescription: String? { "Files changed during the backup. Pause writes and try again." }
    }

    let url: URL

    var exists: Bool {
        var info = stat()
        return lstat(url.path, &info) == 0 || errno != ENOENT
    }

    func save(from root: String) throws {
        let replacing = exists
        if replacing {
            guard PrivateDirectory.isDirectory(url.path) else { throw Failure("Check the backup at \(url.path).") }
            if try matches(root, url.path) { return }
        }
        let stage = url.deletingLastPathComponent().appendingPathComponent(".copy-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: stage, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: stage) }
        let options = replacing ? ["--link-dest=\(url.path)"] : []
        try sync(root, stage.path, options: options)
        try Workspaces.copyReservations(from: root, to: stage.path)
        guard try matches(root, stage.path) else { throw FilesChanged() }
        let flag = replacing ? RENAME_SWAP : RENAME_EXCL
        guard renamex_np(stage.path, url.path, UInt32(flag)) == 0 else {
            throw Failure("Could not publish the backup. \(String(cString: strerror(errno)))")
        }
    }

    func restore(to root: String) throws {
        guard PrivateDirectory.isDirectory(url.path) else { throw Failure("Cannot read the backup at \(url.path).") }
        try sync(url.path, root, options: [])
        try Workspaces.copyReservations(from: url.path, to: root)
        guard try matches(url.path, root) else { throw Failure("Could not verify the restored files.") }
    }

    private func matches(_ source: String, _ destination: String) throws -> Bool {
        try sync(source, destination, options: ["--dry-run", "--itemize-changes", "--delete"])
            .split(separator: "\n").allSatisfy { $0.hasPrefix("skipping non-regular file") }
            && Workspaces.reservations(root: source, relative: true) == Workspaces.reservations(root: destination, relative: true)
    }

    @discardableResult
    private func sync(_ source: String, _ destination: String, options: [String]) throws -> String {
        let excludes = DiskManager.reservedNames.sorted().map { "--exclude=/\($0)" }
        // A noowners APFS volume can report a different group for a hard-linked backup file.
        // An agent can leave a socket or a pipe in its workspace. rsync cannot copy them, and a backup does not need them.
        let result = Shell.run("/usr/bin/rsync", ["-acx", "--no-group", "--no-specials", "--no-devices"] + options + excludes + [source + "/", destination + "/"])
        guard result.succeeded else { throw Failure("File copy failed. \(result.message)") }
        return result.output
    }
}
