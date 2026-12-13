import Darwin
import Foundation
import RamDiskCore

struct TaskLogCache {
    private struct Session: Hashable {
        let profile: String
        let id: String

        init?(profile: String, id: String) {
            guard profile.wholeMatch(of: /[a-f0-9]{64}/) != nil, UUID(uuidString: id) != nil else { return nil }
            self.profile = profile
            self.id = id
        }

        var key: String { profile + "-" + id }
    }

    private struct Log {
        let path: String
        let record: URL
        let volume: RAMVolume
        var nextSave: Date
        var checking = false

        var verification: String { record.appendingPathComponent("Check").path }
        var snapshot: Snapshot { Snapshot(url: record.appendingPathComponent("Saved")) }
        var idFile: URL { record.appendingPathComponent("Volume") }
        var mountedPath: String { checking ? verification : path }

        func retireRecord() {
            try? FileManager.default.removeItem(at: idFile)
            rmdir(verification)
            rmdir(record.path)
        }
    }

    private let home: String
    private let storage: URL
    private var logs: [Session: Log] = [:]
    private var seen: Set<Session> = []
    private var started: Date?
    private var nextCheck = Date.distantPast
    private var nextSpill = Date.distantPast
    private var nextIdleCheck = Date.distantPast
    private var providers: String { home + "/.t3/userdata/providers/antigravity" }

    init(home: URL, support: URL) {
        self.home = Self.physicalPath(home)
        storage = URL(fileURLWithPath: Self.physicalPath(support)).appendingPathComponent("TaskLogs")
    }

    private static func physicalPath(_ url: URL) -> String {
        guard let resolved = realpath(url.path, nil) else { return url.path }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    var paths: [String] { logs.values.filter { !$0.checking }.map(\.path) }
    var protectedDevices: [String: String] {
        var devices: [String: String] = [:]
        for log in logs.values { devices[log.volume.device] = log.mountedPath }
        return devices
    }
    var count: Int { logs.count }

    private func generated(_ session: Session) -> String {
        providers + "/\(session.profile)/antigravity-acp/brain/\(session.id)/.system_generated"
    }

    private func children(_ path: String) -> [String] {
        (try? FileManager.default.contentsOfDirectory(atPath: path)) ?? []
    }

    mutating func recover(root: String?) throws {
        guard PrivateDirectory.isDirectory(storage.path) else { return }
        let keys = children(storage.path)
        guard !keys.isEmpty else { return }
        let volumes = try root.map { try RAMVolume.all(root: $0) } ?? []
        let mounted = try root.map { try RAMVolume.mountedDevices(root: $0) } ?? [:]
        var failure: Error?
        for key in keys {
            let record = storage.appendingPathComponent(key)
            guard let session = Session(profile: String(key.prefix(64)), id: String(key.suffix(36))),
                  session.key == key, PrivateDirectory.contains(record.path, under: storage.path) else { continue }
            seen.insert(session)
            let path = generated(session) + "/tasks"
            let idFile = record.appendingPathComponent("Volume")
            let id = try? String(contentsOf: idFile, encoding: .utf8)
            if let volume = volumes.first(where: { $0.uuid == id && $0.name.hasPrefix("RamDiskLogs-") }) {
                logs[session] = Log(path: path, record: record, volume: volume, nextSave: .distantPast,
                                    checking: mounted[path] != volume.device)
            } else if PrivateDirectory.contains(path, under: home) {
                let saved = Snapshot(url: record.appendingPathComponent("Saved"))
                do {
                    if saved.exists { try Self.publish(saved, at: path) }
                    try? FileManager.default.removeItem(at: idFile)
                    rmdir(record.appendingPathComponent("Check").path)
                    rmdir(record.path)
                } catch { failure = error }
            }
        }
        if let failure { throw failure }
    }

    mutating func update(root: String, enabled: Bool, budget: UInt64, shouldSpill: Bool, now: Date = Date()) throws {
        if !enabled || shouldSpill {
            if !enabled { started = nil }
            guard !logs.isEmpty, now >= nextSpill else { return }
            nextSpill = now.addingTimeInterval(30)
            try drain(root: root)
            return
        }
        if started == nil { started = now }
        guard now >= nextCheck else { return }
        nextCheck = now.addingTimeInterval(5)
        var failure: Error?
        let checkIdle = now >= nextIdleCheck
        if checkIdle { nextIdleCheck = now.addingTimeInterval(60) }
        for (session, log) in logs {
            do {
                if checkIdle && (log.checking || Self.isIdle(log.path, now: now)) {
                    try release(session, root: root)
                } else if !log.checking && now >= log.nextSave {
                    logs[session]?.nextSave = now.addingTimeInterval(60)
                    try save(log, root: root)
                    logs[session]?.nextSave = now.addingTimeInterval(600)
                }
            } catch { failure = error }
        }
        if let failure { throw failure }
        guard budget >= WorkspaceAllocator.defaultRequest, logs.count < 8,
              PrivateDirectory.contains(providers, under: home) else { return }
        for profile in children(providers) where profile.wholeMatch(of: /[a-f0-9]{64}/) != nil {
            let brain = providers + "/\(profile)/antigravity-acp/brain"
            guard PrivateDirectory.contains(brain, under: home) else { continue }
            for id in children(brain) {
                guard let session = Session(profile: profile, id: id), !seen.contains(session) else { continue }
                let parent = generated(session)
                guard PrivateDirectory.contains(parent, under: home) else { continue }
                seen.insert(session)
                let attributes = try FileManager.default.attributesOfItem(atPath: parent)
                guard let created = attributes[.creationDate] as? Date, let started, created >= started else { continue }
                let path = parent + "/tasks"
                guard mkdir(path, 0o700) == 0 else { continue }
                try PrivateDirectory.ensure(storage.path)
                let record = storage.appendingPathComponent(session.key)
                guard mkdir(record.path, 0o700) == 0 else { continue }
                guard let volume = try? RAMVolume.addLogVolume(root: root) else {
                    rmdir(record.path)
                    return
                }
                let log = Log(path: path, record: record, volume: volume, nextSave: now.addingTimeInterval(600))
                do {
                    try volume.uuid.write(to: log.idFile, atomically: true, encoding: .utf8)
                    guard PrivateDirectory.contains(path, under: home),
                          try FileManager.default.contentsOfDirectory(atPath: path).isEmpty else {
                        try volume.discardLogVolume(root: root)
                        log.retireRecord()
                        return
                    }
                    try volume.mount(at: path, readOnly: false)
                } catch {
                    if (try? RAMVolume.mountedDevices(root: root)[path]) != volume.device {
                        try? volume.discardLogVolume(root: root)
                        log.retireRecord()
                        return
                    }
                }
                logs[session] = log
                chmod(path, 0o700)
                FileManager.default.createFile(atPath: path + "/.metadata_never_index", contents: nil)
                return
            }
        }
    }

    private static func isIdle(_ path: String, now: Date) -> Bool {
        let root = URL(fileURLWithPath: path)
        let keys: Set<URLResourceKey> = [.contentModificationDateKey]
        guard let files = try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: Array(keys)) else {
            return false
        }
        return ([root] + files).allSatisfy {
            guard let modified = try? $0.resourceValues(forKeys: keys).contentModificationDate else { return false }
            return now.timeIntervalSince(modified) > 1800
        }
    }

    private func save(_ log: Log, root: String) throws {
        guard try RAMVolume.mountedDevices(root: root)[log.mountedPath] == log.volume.device else {
            throw Snapshot.Failure("Cannot verify the RAM volume at \(log.mountedPath).")
        }
        try log.snapshot.save(from: log.mountedPath)
    }

    mutating func drain(root: String) throws {
        var failure: Error?
        for session in Array(logs.keys) {
            do { try release(session, root: root) }
            catch { failure = error }
        }
        if let failure { throw failure }
    }

    private mutating func release(_ session: Session, root: String) throws {
        guard var log = logs[session] else { return }
        if !log.checking {
            do {
                try save(log, root: root)
            } catch is Snapshot.FilesChanged {
                // A changing task log gets a second verification on its read-only volume before removal.
                guard try RAMVolume.mountedDevices(root: root)[log.path] == log.volume.device else { throw DiskError.notMounted }
            }
            try EjectGuard.unmount(log.volume.device, path: log.path)
            log.checking = true
            logs[session] = log
        }
        if try RAMVolume.mountedDevices(root: root)[log.verification] != log.volume.device {
            try PrivateDirectory.ensure(log.verification)
            try log.volume.mount(at: log.verification, readOnly: true)
        }
        try save(log, root: root)
        try EjectGuard.unmount(log.volume.device, path: log.verification)
        try log.volume.discardLogVolume(root: root)
        logs[session] = nil
        guard PrivateDirectory.contains(log.path, under: home) else {
            throw Snapshot.Failure("The task logs are saved at \(log.snapshot.url.path).")
        }
        try Self.publish(log.snapshot, at: log.path)
        log.retireRecord()
    }

    static func publish(_ snapshot: Snapshot, at path: String) throws {
        let failure = Snapshot.Failure("Existing task files were left alone. Saved logs are at \(snapshot.url.path).")
        guard PrivateDirectory.isDirectory(snapshot.url.path) else { throw failure }
        if rename(snapshot.url.path, path) == 0 { return }
        guard errno == ENOTEMPTY || errno == EEXIST else { throw failure }

        // An agent can start a new task between unmount and the final verification.
        let source = open(snapshot.url.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard source >= 0 else { throw failure }
        defer { close(source) }
        let destination = open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard destination >= 0 else { throw failure }
        defer { close(destination) }
        for name in try FileManager.default.contentsOfDirectory(atPath: snapshot.url.path) {
            guard renameatx_np(source, name, destination, name, UInt32(RENAME_EXCL)) == 0 || errno == EEXIST else {
                throw failure
            }
        }
        guard rmdir(snapshot.url.path) == 0 else { throw failure }
    }
}
