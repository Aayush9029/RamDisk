import Darwin
import Foundation
import RamDiskCore

struct OutputCapture {
    private let helper: any HelperBackend
    private let owner: String
    private let name: String?
    private let limit: UInt64
    private var directory: String
    private var file: FileHandle
    private var written: UInt64 = 0
    private var nextCheck: UInt64 = 0

    init(helper: any HelperBackend, owner: String, name: String?, limit: UInt64) async throws {
        self.helper = helper
        self.owner = owner
        self.name = name
        self.limit = limit
        directory = try await helper.route(.create(owner: owner, name: name, expectedBytes: limit))
        file = try Self.openLog(in: directory)
    }

    private static func openLog(in directory: String) throws -> FileHandle {
        let fd = open(directory + "/output.log", O_RDWR | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        return FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    }

    private var inMemory: Bool { directory.hasPrefix("/Volumes/") }

    mutating func capture(from input: FileHandle) async throws -> String {
        defer { try? file.close() }
        do {
            while let data = try input.read(upToCount: 256 << 10), !data.isEmpty {
                if inMemory && written + UInt64(data.count) > limit { try await spill() }
                if written >= nextCheck {
                    nextCheck = written + (8 << 20)
                    var info = statfs()
                    guard fstatfs(file.fileDescriptor, &info) == 0 else { throw POSIXError(.EIO) }
                    let free = UInt64(info.f_bavail) * UInt64(info.f_bsize)
                    if inMemory {
                        let capacity = UInt64(info.f_blocks) * UInt64(info.f_bsize)
                        if free < max(128 << 20, capacity / 5) || MemoryMonitor.read().pressure != .normal {
                            try await spill()
                        }
                    } else if free < DiskConfiguration.gigabyte {
                        throw WorkspaceError.insufficientSpace
                    }
                }
                do {
                    try file.write(contentsOf: data)
                } catch {
                    guard inMemory else { throw error }
                    try await spill()
                    try file.write(contentsOf: data)
                }
                written += UInt64(data.count)
            }
            try file.synchronize()
            return directory + "/output.log"
        } catch {
            throw Snapshot.Failure("\(error.localizedDescription) Check the partial log in \(directory).")
        }
    }

    private mutating func spill() async throws {
        let destination = try WorkspaceAllocator.onDisk(.create(owner: owner, name: name, expectedBytes: max(written, 1)))
        let output = try Self.openLog(in: destination)
        do {
            // A failed write can leave part of the next chunk in the source.
            try file.seek(toOffset: 0)
            var remaining = written
            while remaining > 0 {
                guard let data = try file.read(upToCount: Int(min(remaining, 256 << 10))), !data.isEmpty else {
                    throw POSIXError(.EIO)
                }
                try output.write(contentsOf: data)
                remaining -= UInt64(data.count)
            }
            try output.synchronize()
        } catch {
            try? output.close()
            _ = try? WorkspaceAllocator.onDisk(.remove(path: destination))
            throw error
        }
        try file.close()
        let old = directory
        directory = destination
        file = output
        nextCheck = 0
        _ = try? await helper.route(.remove(path: old))
    }
}
