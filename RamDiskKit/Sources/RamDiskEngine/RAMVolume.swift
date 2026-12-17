import Darwin
import Foundation

struct RAMVolume: Sendable {
    let device: String
    let uuid: String
    let name: String

    private static func plist(_ path: String, _ arguments: [String]) throws -> [String: Any] {
        let result = Shell.run(path, arguments)
        guard result.succeeded,
              let value = try PropertyListSerialization.propertyList(from: Data(result.output.utf8), format: nil) as? [String: Any]
        else { throw DiskError.notMounted }
        return value
    }

    static func mountedDevices(root: String) throws -> [String: String] {
        let info = try plist("/usr/bin/hdiutil", ["info", "-plist"])
        guard let images = info["images"] as? [[String: Any]] else { throw DiskError.notMounted }
        for image in images {
            guard let path = image["image-path"] as? String, path.hasPrefix("ram://"),
                  let entities = image["system-entities"] as? [[String: Any]],
                  entities.contains(where: { $0["mount-point"] as? String == root }) else { continue }
            var devices: [String: String] = [:]
            for entity in entities {
                if let path = entity["mount-point"] as? String, let device = entity["dev-entry"] as? String {
                    devices[path] = device
                }
            }
            return devices
        }
        throw DiskError.notMounted
    }

    private static func container(root: String) throws -> String {
        guard let device = try mountedDevices(root: root)[root],
              let match = device.wholeMatch(of: /\/dev\/(disk[0-9]+)s[0-9]+/) else { throw DiskError.notMounted }
        return String(match.1)
    }

    static func all(root: String) throws -> [RAMVolume] {
        let container = try container(root: root)
        let info = try plist("/usr/sbin/diskutil", ["apfs", "list", "-plist", container])
        guard let containers = info["Containers"] as? [[String: Any]],
              let record = containers.first(where: { $0["ContainerReference"] as? String == container }),
              let volumes = record["Volumes"] as? [[String: Any]] else { throw DiskError.notMounted }
        return volumes.compactMap { volume in
            guard let id = volume["DeviceIdentifier"] as? String, id.hasPrefix(container + "s"),
                  let uuid = volume["APFSVolumeUUID"] as? String, UUID(uuidString: uuid) != nil,
                  let name = volume["Name"] as? String else { return nil }
            return RAMVolume(device: "/dev/" + id, uuid: uuid, name: name)
        }
    }

    static func addLogVolume(root: String) throws -> RAMVolume {
        let container = try container(root: root)
        let name = "RamDiskLogs-" + UUID().uuidString.prefix(8)
        let add = Shell.run("/usr/sbin/diskutil", ["apfs", "addVolume", container, "APFS", name, "-nomount"])
        guard add.succeeded, let volume = try all(root: root).first(where: { $0.name == name }) else {
            throw DiskError.formatFailed(add.message)
        }
        return volume
    }

    func mount(at path: String? = nil, readOnly: Bool) throws {
        var arguments = ["mount"]
        if readOnly { arguments.append("readOnly") }
        if let path { arguments += ["nobrowse", "-mountPoint", path] }
        let result = Shell.run("/usr/sbin/diskutil", arguments + [uuid])
        guard result.succeeded else { throw DiskError.attachFailed(result.message) }
    }

    func discardLogVolume(root: String) throws {
        let devices = try Self.mountedDevices(root: root)
        guard !devices.values.contains(device), name.wholeMatch(of: /RamDiskLogs-[0-9A-F]{8}/) != nil,
              try Self.all(root: root).contains(where: { $0.uuid == uuid && $0.name == name && $0.device == device })
        else { throw DiskError.ejectFailed("Could not verify the temporary log volume.") }
        let result = Shell.run("/usr/sbin/diskutil", ["apfs", "deleteVolume", uuid])
        guard result.succeeded else { throw DiskError.ejectFailed(result.message) }
    }

    func finishSaving(root: String, snapshot: Snapshot, cancellation: CancellationToken? = nil) throws {
        guard try Self.mountedDevices(root: root)[root] == device else { throw DiskError.notMounted }
        try EjectGuard.unmount(device, path: root)
        do {
            try mount(readOnly: true)
            guard try Self.mountedDevices(root: root)[root] == device else { throw DiskError.notMounted }
            try snapshot.save(from: root, cancellation: cancellation)
        } catch {
            try? makeWritable(root: root)
            throw error
        }
    }

    func makeWritable(root: String) throws {
        if let mounted = try? Self.mountedDevices(root: root)[root], mounted == device {
            try EjectGuard.unmount(device, path: root)
        }
        try mount(readOnly: false)
    }
}
