import Darwin
import Foundation
import RamDiskCore

public struct Workspace: Codable, Equatable, Sendable {
    public var name: String
    public var path: String
    public var owner: String
    public var modified: Date
    public var bytes: UInt64?
    public var expectedBytes: UInt64?
    public var onRAM: Bool?
    public var sessionEnded: Bool?
    public var thread: String?
}

/// The process that asked for a workspace. The start time guards against a reused process ID.
struct WorkspaceSession: Equatable {
    var pid: Int32
    var started: UInt64

    init?(pid: Int32) {
        guard let started = Self.startTime(of: pid) else { return nil }
        self.pid = pid
        self.started = started
    }

    init?(_ text: String) {
        let parts = text.split(separator: ":")
        guard parts.count == 2, let pid = Int32(parts[0]), let started = UInt64(parts[1]) else { return nil }
        self.pid = pid
        self.started = started
    }

    var text: String { "\(pid):\(started)" }
    var isAlive: Bool { Self.startTime(of: pid) == started }

    private static func startTime(of pid: Int32) -> UInt64? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard pid > 0, proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        return info.pbi_start_tvsec
    }
}

public enum WorkspacePolicy {
    /// A workspace whose session ended goes after this period without changes.
    public static let orphanGrace: TimeInterval = 6 * 3600
    static let activeWindow: TimeInterval = 900
    static let idleHeadroom: UInt64 = 32 << 20

    static func shouldRemove(idle: TimeInterval, sessionEnded: Bool, retentionHours: Int) -> Bool {
        guard retentionHours > 0 else { return false }
        let limit = TimeInterval(retentionHours) * 3600
        return idle > (sessionEnded ? min(orphanGrace, limit) : limit)
    }

    /// `disk.free` already excludes the bytes in use, so a workspace holds only the rest of its estimate.
    static func heldBytes(expected: UInt64, used: UInt64, idle: TimeInterval) -> UInt64 {
        let rest = expected > used ? expected - used : 0
        return idle < activeWindow ? rest : min(rest, max(idleHeadroom, used / 4))
    }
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
    private static let sessionAttribute = "com.optimalapps.RamDisk.session"
    private static let threadAttribute = "com.optimalapps.RamDisk.thread"

    static func mark(_ path: String, session: WorkspaceSession) {
        let value = Array(session.text.utf8)
        setxattr(path, sessionAttribute, value, value.count, 0, XATTR_NOFOLLOW)
    }

    static func session(of path: String) -> WorkspaceSession? {
        text(of: path, sessionAttribute).flatMap(WorkspaceSession.init)
    }

    static func mark(_ path: String, thread: String) {
        guard T3Threads.isThreadID(thread) else { return }
        let value = Array(thread.utf8)
        setxattr(path, threadAttribute, value, value.count, 0, XATTR_NOFOLLOW)
    }

    private static func text(of path: String, _ attribute: String) -> String? {
        var buffer = [UInt8](repeating: 0, count: 128)
        let length = getxattr(path, attribute, &buffer, buffer.count, 0, XATTR_NOFOLLOW)
        return length > 0 ? String(decoding: buffer.prefix(length), as: UTF8.self) : nil
    }

    /// Removes the workspaces of deleted T3 Code threads. A workspace with a recent change stays, because a process can still use it.
    @discardableResult
    static func removeDeletedThreads(root: String, database: String, now: Date = Date()) -> [Workspace] {
        let candidates = list(root: root).filter { $0.thread != nil && now.timeIntervalSince($0.modified) > T3Threads.undoWindow }
        let deleted = T3Threads.deleted(among: Set(candidates.compactMap(\.thread)), database: database)
        return candidates.filter { deleted.contains($0.thread ?? "") && (try? remove(root: root, path: $0.path)) != nil }
    }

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

    public static func list(root: String, onRAM: Bool? = nil) -> [Workspace] {
        let expected = reservations(root: root)
        return paths(root: root).map { path in
            let url = URL(fileURLWithPath: path)
            return Workspace(name: url.lastPathComponent, path: path, owner: url.deletingLastPathComponent().lastPathComponent,
                             modified: lastActivity(of: path), bytes: UsageScanner.size(of: url), expectedBytes: expected[path],
                             onRAM: onRAM, sessionEnded: session(of: path).map { !$0.isAlive },
                             thread: text(of: path, threadAttribute))
        }.sorted { $0.modified > $1.modified }
    }

    public static func remove(root: String, path: String) throws {
        guard isWorkspace(root: root, path: path) else { throw WorkspaceError.outsideWorkspaces(path) }
        try FileManager.default.removeItem(atPath: path)
    }

    /// Removes the workspaces that the policy no longer keeps, and returns them.
    @discardableResult
    public static func removeIdle(root: String, retentionHours: Int, now: Date = Date()) -> [Workspace] {
        list(root: root).filter { workspace in
            WorkspacePolicy.shouldRemove(idle: now.timeIntervalSince(workspace.modified),
                                         sessionEnded: workspace.sessionEnded ?? false, retentionHours: retentionHours)
                && (try? remove(root: root, path: workspace.path)) != nil
        }
    }

    static func lastActivity(of path: String) -> Date {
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
    private var held: [String: UInt64] = [:]
    private var loadedRoot: String?

    init(support: URL) {
        self.support = support
    }

    static func onDisk(_ request: WorkspaceRequest, support: URL? = nil) throws -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let resolvedSupport = support ?? home.appendingPathComponent("Library/Application Support/\(RamDiskConstants.supportFolderName)")
        var allocator = WorkspaceAllocator(support: resolvedSupport)
        return try allocator.perform(request, disk: DiskState(), memory: MemoryStats())
    }

    var overflow: String { support.appendingPathComponent("Overflow").path }

    func root(of path: String, disk: DiskState) -> String? {
        [disk.mountPath, overflow].compactMap { $0 }.first { Workspaces.isWorkspace(root: $0, path: path) }
    }

    /// An idle workspace keeps a small part of its estimate, so one large estimate does not send later work to the SSD.
    mutating func rightSize(now: Date = Date()) {
        held = [:]
        for (path, expected) in reservations {
            let used = UsageScanner.size(of: URL(fileURLWithPath: path)) ?? 0
            held[path] = WorkspacePolicy.heldBytes(expected: expected, used: used,
                                                   idle: now.timeIntervalSince(Workspaces.lastActivity(of: path)))
        }
    }

    static func fallbackReason(disk: DiskState, memory: MemoryStats, budget: UInt64) -> String {
        if !disk.isMounted { return "the RAM disk is not mounted" }
        if memory.pressure != .normal { return "memory pressure" }
        return budget == 0 ? "no free RAM budget" : "the request is larger than the RAM budget"
    }

    mutating func budget(disk: DiskState, memory: MemoryStats, additionalReservation: UInt64 = 0) -> UInt64 {
        if disk.mountPath != loadedRoot {
            loadedRoot = disk.mountPath
            reservations = loadedRoot.map { Workspaces.reservations(root: $0) } ?? [:]
            held = [:]
        }
        guard disk.isMounted, let root = disk.mountPath, memory.pressure == .normal, memory.total > 0 else { return 0 }
        let freeMemory = memory.total - memory.used
        let memoryMargin = min(4 << 30, memory.total / 8)
        let diskMargin = max(128 << 20, disk.capacity / 5)
        guard disk.free > diskMargin, freeMemory > memoryMargin else { return 0 }
        var available = min(disk.free - diskMargin, freeMemory - memoryMargin)
        available -= min(available, additionalReservation)
        reservations = reservations.filter { Workspaces.isWorkspace(root: root, path: $0.key) }
        for (path, size) in reservations { available -= min(available, held[path] ?? size) }
        return available
    }

    mutating func perform(_ request: WorkspaceRequest, disk: DiskState, memory: MemoryStats, additionalReservation: UInt64 = 0) throws -> String {
        let roots = [disk.mountPath, overflow].compactMap { $0 }
        switch request {
        case let .create(owner, name, expectedBytes, _, _):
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
            let folders = roots.flatMap { Workspaces.list(root: $0, onRAM: $0 == disk.mountPath) }.sorted { $0.modified > $1.modified }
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
            held[path] = nil
            return "Removed \(path)"
        }
    }
}
