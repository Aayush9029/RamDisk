import Darwin
import Foundation
import RamDiskCore

public struct Workspace: Codable, Equatable, Sendable {
    public var name: String
    public var path: String
    public var owner: String
    public var modified: Date
}

public enum WorkspaceError: LocalizedError, Equatable {
    case outsideWorkspaces(String)
    case invalidSize
    case insufficientSpace

    public var errorDescription: String? {
        switch self {
        case .outsideWorkspaces(let path): "\(path) is not a RamDisk workspace."
        case .invalidSize: "Expected bytes must be a positive whole number."
        case .insufficientSpace: "There is not enough free space for this workspace on RAM or disk."
        }
    }
}

enum PrivateDirectory {
    static func isDirectory(_ path: String) -> Bool {
        var info = stat()
        return lstat(path, &info) == 0 && (info.st_mode & S_IFMT) == S_IFDIR
    }

    static func ensure(_ path: String) throws {
        guard mkdir(path, 0o700) == 0 || (errno == EEXIST && isDirectory(path)) else {
            throw WorkspaceError.outsideWorkspaces(path)
        }
    }

    static func contains(_ path: String, under root: String) -> Bool {
        guard path.hasPrefix(root + "/"), isDirectory(root) else { return false }
        var current = root
        var info = stat()
        guard lstat(root, &info) == 0 else { return false }
        let device = info.st_dev
        for part in path.dropFirst(root.count + 1).split(separator: "/") {
            guard part != ".", part != ".." else { return false }
            current += "/" + part
            guard lstat(current, &info) == 0, (info.st_mode & S_IFMT) == S_IFDIR, info.st_dev == device else { return false }
        }
        return current == path
    }
}

public enum Workspaces {
    static let owners = Set(AgentKind.allCases.map(\.folderName) + ["other"])
    private static let sizeAttribute = "com.optimalapps.RamDisk.expectedBytes"

    public static func slug(_ name: String?) -> String {
        let source = (name ?? "").lowercased()
        var slug = ""
        for scalar in source.unicodeScalars {
            if CharacterSet.alphanumerics.contains(scalar), scalar.isASCII {
                slug.unicodeScalars.append(scalar)
            } else if !slug.hasSuffix("-"), !slug.isEmpty {
                slug.append("-")
            }
            if slug.count >= 40 { break }
        }
        slug = slug.trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        return slug.isEmpty ? "workspace" : slug
    }

    public static func create(root: String, owner: String, name: String?, expectedBytes: UInt64 = 0) throws -> String {
        guard owners.contains(owner), PrivateDirectory.isDirectory(root) else {
            throw WorkspaceError.outsideWorkspaces(root)
        }
        let parent = "\(root)/agents/\(owner)"
        try PrivateDirectory.ensure(root + "/agents")
        guard PrivateDirectory.contains(root + "/agents", under: root) else { throw WorkspaceError.outsideWorkspaces(parent) }
        try PrivateDirectory.ensure(parent)
        guard PrivateDirectory.contains(parent, under: root) else { throw WorkspaceError.outsideWorkspaces(parent) }
        let suffix = UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(12).lowercased()
        let path = "\(parent)/\(slug(name))-\(suffix)"
        guard mkdir(path, 0o700) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        do {
            if expectedBytes > 0 { try reserve(expectedBytes, at: path) }
        } catch {
            rmdir(path)
            throw error
        }
        return path
    }

    private static func reserve(_ bytes: UInt64, at path: String) throws {
        var size = bytes
        guard setxattr(path, sizeAttribute, &size, MemoryLayout<UInt64>.size, 0, XATTR_NOFOLLOW) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }

    static func copyReservations(from source: String, to destination: String) throws {
        for (suffix, bytes) in reservations(root: source, relative: true) {
            let path = destination + suffix
            guard isWorkspace(root: destination, path: path) else { throw WorkspaceError.outsideWorkspaces(path) }
            try reserve(bytes, at: path)
        }
    }

    static func isWorkspace(root: String, path: String) -> Bool {
        guard path.hasPrefix(root + "/agents/"), !path.utf8.contains(0) else { return false }
        let parts = path.dropFirst((root + "/agents/").count).split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2, owners.contains(String(parts[0])),
              parts[1].wholeMatch(of: /[a-z0-9][a-z0-9-]*-([0-9a-f]{6}|[0-9a-f]{12})/) != nil else { return false }
        return PrivateDirectory.contains(path, under: root)
    }

    private static func paths(root: String) -> [String] {
        var result: [String] = []
        for owner in owners {
            let directory = "\(root)/agents/\(owner)"
            guard PrivateDirectory.contains(directory, under: root) else { continue }
            for name in (try? FileManager.default.contentsOfDirectory(atPath: directory)) ?? [] {
                let path = directory + "/" + name
                guard isWorkspace(root: root, path: path) else { continue }
                result.append(path)
            }
        }
        return result
    }

    static func reservations(root: String, relative: Bool = false) -> [String: UInt64] {
        var result: [String: UInt64] = [:]
        for path in paths(root: root) {
            var size: UInt64 = 0
            let length = MemoryLayout<UInt64>.size
            if getxattr(path, sizeAttribute, &size, length, 0, XATTR_NOFOLLOW) == length {
                result[relative ? String(path.dropFirst(root.count)) : path] = size
            }
        }
        return result
    }

    public static func list(root: String) -> [Workspace] {
        paths(root: root).map { path in
            let url = URL(fileURLWithPath: path)
            return Workspace(name: url.lastPathComponent, path: path, owner: url.deletingLastPathComponent().lastPathComponent,
                             modified: lastActivity(of: path))
        }.sorted { $0.modified > $1.modified }
    }

    public static func remove(root: String, path: String) throws {
        guard isWorkspace(root: root, path: path) else { throw WorkspaceError.outsideWorkspaces(path) }
        try FileManager.default.removeItem(atPath: path)
    }

    @discardableResult
    public static func removeIdle(root: String, olderThan interval: TimeInterval, now: Date = Date()) -> Int {
        var removed = 0
        for workspace in list(root: root) where now.timeIntervalSince(workspace.modified) > interval {
            if (try? remove(root: root, path: workspace.path)) != nil { removed += 1 }
        }
        return removed
    }

    private static func lastActivity(of path: String) -> Date {
        let root = URL(fileURLWithPath: path)
        let keys: Set<URLResourceKey> = [.contentModificationDateKey, .isSymbolicLinkKey]
        var newest = (try? root.resourceValues(forKeys: keys))?.contentModificationDate ?? .distantFuture
        var failed = false
        guard let children = FileManager.default.enumerator(at: root, includingPropertiesForKeys: Array(keys),
                                                           errorHandler: { _, _ in failed = true; return false })
        else { return .distantFuture }
        for case let child as URL in children {
            guard let values = try? child.resourceValues(forKeys: keys) else { return .distantFuture }
            if values.isSymbolicLink == true { continue }
            newest = max(newest, values.contentModificationDate ?? .distantFuture)
        }
        return failed ? .distantFuture : newest
    }
}

struct WorkspaceAllocator {
    static let defaultRequest: UInt64 = 256 << 20
    let support: URL
    private var reservations: [String: UInt64] = [:]
    private var loadedRoot: String?

    init(support: URL) {
        self.support = support
    }

    static func onDisk(_ request: WorkspaceRequest) throws -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let support = home.appendingPathComponent("Library/Application Support/\(RamDiskConstants.supportFolderName)")
        var allocator = WorkspaceAllocator(support: support)
        return try allocator.perform(request, disk: DiskState(), memory: MemoryStats())
    }

    private var overflow: String { support.appendingPathComponent("Overflow").path }

    mutating func budget(disk: DiskState, memory: MemoryStats, additionalReservation: UInt64 = 0) -> UInt64 {
        if disk.mountPath != loadedRoot {
            loadedRoot = disk.mountPath
            reservations = loadedRoot.map { Workspaces.reservations(root: $0) } ?? [:]
        }
        guard disk.isMounted, let root = disk.mountPath, memory.pressure == .normal, memory.total > 0 else { return 0 }
        let freeMemory = memory.total - memory.used
        let memoryMargin = min(4 << 30, memory.total / 8)
        let diskMargin = max(128 << 20, disk.capacity / 5)
        guard disk.free > diskMargin, freeMemory > memoryMargin else { return 0 }
        var available = min(disk.free - diskMargin, freeMemory - memoryMargin)
        available -= min(available, additionalReservation)
        reservations = reservations.filter { Workspaces.isWorkspace(root: root, path: $0.key) }
        for size in reservations.values { available -= min(available, size) }
        return available
    }

    mutating func perform(_ request: WorkspaceRequest, disk: DiskState, memory: MemoryStats, additionalReservation: UInt64 = 0) throws -> String {
        let roots = [disk.mountPath, overflow].compactMap { $0 }
        switch request {
        case let .create(owner, name, expectedBytes):
            let size = expectedBytes ?? Self.defaultRequest
            guard size > 0 else { throw WorkspaceError.invalidSize }
            if let root = disk.mountPath, size <= budget(disk: disk, memory: memory, additionalReservation: additionalReservation),
               let path = try? Workspaces.create(root: root, owner: owner, name: name, expectedBytes: size) {
                reservations[path] = size
                return path
            }
            try PrivateDirectory.ensure(support.path)
            try PrivateDirectory.ensure(overflow)
            let lock = open(overflow, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard lock >= 0 else { throw WorkspaceError.insufficientSpace }
            defer { close(lock) }
            guard flock(lock, LOCK_EX) == 0 else { throw WorkspaceError.insufficientSpace }
            let attributes = try FileManager.default.attributesOfFileSystem(forPath: overflow)
            var free = (attributes[.systemFreeSize] as? NSNumber)?.uint64Value ?? 0
            for reservation in Workspaces.reservations(root: overflow).values { free -= min(free, reservation) }
            guard free > size, free - size >= DiskConfiguration.gigabyte else { throw WorkspaceError.insufficientSpace }
            return try Workspaces.create(root: overflow, owner: owner, name: name, expectedBytes: size)
        case .list:
            let folders = roots.flatMap { Workspaces.list(root: $0) }.sorted { $0.modified > $1.modified }
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            encoder.outputFormatting = [.withoutEscapingSlashes, .sortedKeys]
            return String(decoding: try encoder.encode(folders), as: UTF8.self)
        case .remove(let path):
            guard let root = roots.first(where: { Workspaces.isWorkspace(root: $0, path: path) }) else {
                throw WorkspaceError.outsideWorkspaces(path)
            }
            try Workspaces.remove(root: root, path: path)
            reservations[path] = nil
            return "Removed \(path)"
        }
    }
}
