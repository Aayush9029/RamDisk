import Foundation
import RamDiskCore

struct UsageError: LocalizedError, Equatable {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

/// A `DiskConfiguration` field as the CLI names it. `text(in:)` prints a value that `apply` accepts.
enum Setting: String, CaseIterable {
    case size
    case name
    case mountAtLogin = "mount-at-login"
    case keepContents = "keep-contents"
    case retention
    case diskAlert = "disk-alert"
    case memoryAlerts = "memory-alerts"

    static let maximumRetentionHours = 8760

    init(argument: String) throws {
        let aliases: [String: Setting] = ["mount": .mountAtLogin, "keep": .keepContents, "alert": .diskAlert]
        guard let setting = Setting(rawValue: argument) ?? aliases[argument] else {
            let keys = Self.allCases.map(\.rawValue).joined(separator: ", ")
            throw UsageError("There is no setting “\(argument)”. The settings are \(keys).")
        }
        self = setting
    }

    var help: String {
        switch self {
        case .size: "Size of the next disk, such as 8GB or 512MB"
        case .name: "Volume name of the next disk"
        case .mountAtLogin: "on or off: mount the disk when the app opens after a restart"
        case .keepContents: "on or off: save the files to the SSD and restore them at mount"
        case .retention: "Hours or days before an idle workspace is removed, such as 24h or 7d, or off"
        case .diskAlert: "Percent full that sends a notification, 1 to 99, or off"
        case .memoryAlerts: "on or off: notify when memory pressure is high"
        }
    }

    func text(in configuration: DiskConfiguration) -> String {
        switch self {
        case .size: Self.sizeText(configuration.sizeBytes)
        case .name: configuration.volumeName
        case .mountAtLogin: configuration.mountAtLogin ? "on" : "off"
        case .keepContents: configuration.keepContents ? "on" : "off"
        case .retention: configuration.workspaceRetentionHours == 0 ? "off" : "\(configuration.workspaceRetentionHours)h"
        case .diskAlert: configuration.diskAlertPercent == 0 ? "off" : "\(configuration.diskAlertPercent)%"
        case .memoryAlerts: configuration.memoryAlerts ? "on" : "off"
        }
    }

    /// The helper clamps an invalid value. The CLI rejects it, so the user never gets a value they did not ask for.
    func apply(
        _ text: String,
        to configuration: inout DiskConfiguration,
        physicalMemory: UInt64 = ProcessInfo.processInfo.physicalMemory
    ) throws {
        switch self {
        case .size:
            guard let bytes = Self.bytes(text) else {
                throw UsageError("size needs a number and a unit, such as 8GB or 512MB.")
            }
            guard bytes == DiskConfiguration.clampedSize(bytes, physicalMemory: physicalMemory) else {
                let range = "\(Self.sizeText(DiskConfiguration.minimumSize)) to \(Self.sizeText(physicalMemory))"
                throw UsageError("size must be from \(range).")
            }
            configuration.sizeBytes = bytes
        case .name:
            guard !text.isEmpty, text == DiskConfiguration.sanitizedName(text) else {
                throw UsageError("name can have up to 27 letters, digits, spaces, hyphens and underscores.")
            }
            configuration.volumeName = text
        case .mountAtLogin:
            configuration.mountAtLogin = try toggle(text)
        case .keepContents:
            configuration.keepContents = try toggle(text)
        case .retention:
            configuration.workspaceRetentionHours = try Self.hours(text)
        case .diskAlert:
            let number = text.hasSuffix("%") ? String(text.dropLast()) : text
            if text == "off" {
                configuration.diskAlertPercent = 0
                return
            }
            guard let percent = Int(number), (1...99).contains(percent) else {
                throw UsageError("disk-alert must be a whole percent from 1 to 99, or off.")
            }
            configuration.diskAlertPercent = percent
        case .memoryAlerts:
            configuration.memoryAlerts = try toggle(text)
        }
    }

    /// What the user must know after a change to a disk that stays mounted.
    func note(for configuration: DiskConfiguration, isMounted: Bool) -> String? {
        switch self {
        case .size, .name:
            isMounted ? "The mounted disk does not change yet. “ramdisk reclaim” makes a new disk with the same files." : nil
        case .keepContents where !configuration.keepContents:
            "The next eject deletes the files on the RAM disk."
        default:
            nil
        }
    }

    private func toggle(_ text: String) throws -> Bool {
        switch text {
        case "on", "true", "yes": return true
        case "off", "false", "no": return false
        default: throw UsageError("\(rawValue) is on or off.")
        }
    }

    private static func hours(_ text: String) throws -> Int {
        if text == "off" { return 0 }
        let unit = text.hasSuffix("d") ? 24 : 1
        let number = text.hasSuffix("d") || text.hasSuffix("h") ? String(text.dropLast()) : text
        guard let value = Int(number), (1...(maximumRetentionHours / unit)).contains(value) else {
            throw UsageError("retention must be from 1h to 365d, or off.")
        }
        return value * unit
    }

    /// Binary units, like the rest of the app. Rounds down to a whole megabyte.
    static func bytes(_ text: String) -> UInt64? {
        let text = text.lowercased()
        guard let match = text.wholeMatch(of: /([0-9]+(?:\.[0-9]+)?) ?(b|m|mb|mib|g|gb|gib)/) else { return nil }
        if match.2 == "b" { return UInt64(match.1) }
        let megabytes = match.2.hasPrefix("g") ? 1024.0 : 1
        guard let value = Double(match.1), value * megabytes < Double(1 << 40) else { return nil }
        return UInt64(value * megabytes) << 20
    }

    private static func sizeText(_ bytes: UInt64) -> String {
        if bytes.isMultiple(of: 1 << 30) { return "\(bytes >> 30)GB" }
        if bytes.isMultiple(of: 1 << 20) { return "\(bytes >> 20)MB" }
        return "\(bytes)B"
    }
}
