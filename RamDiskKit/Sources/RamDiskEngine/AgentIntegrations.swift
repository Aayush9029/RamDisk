import Foundation
import RamDiskCore

public enum IntegrationError: LocalizedError, Equatable {
    case unreadable(String)
    case notInstalled(String)
    case changed(String)
    case conflict(String)

    public var errorDescription: String? {
        switch self {
        case .unreadable(let path): "RamDisk cannot read \(path) as JSON. Add the MCP server by hand."
        case .notInstalled(let name): "\(name) is not installed on this Mac."
        case .changed(let path): "\(path) changed. Try connecting again."
        case .conflict(let path): "Another server uses the name ramdisk in \(path). Rename that entry before connecting."
        }
    }
}

/// Adds and removes the RamDisk MCP server in the configuration of each coding agent.
public struct AgentIntegrations: Sendable {
    let home: URL
    let command: String

    public init(home: URL = FileManager.default.homeDirectoryForCurrentUser, command: String) {
        self.home = home
        self.command = command
    }

    var changeDates: [URL: Date] {
        var dates: [URL: Date] = [:]
        let files = claudeFiles() + [codexFile, t3Settings, antigravityFile] + [openCodeFile()].compactMap { $0 }
        for file in files {
            dates[file] = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
        }
        for folder in [".t3", ".codex", ".gemini/antigravity", ".gemini/antigravity-cli", ".gemini/antigravity-ide"] where exists(folder) {
            dates[home.appendingPathComponent(folder)] = .distantPast
        }
        return dates
    }

    public func statuses() -> [AgentStatus] {
        let t3Installed = exists(".t3")
        let direct = t3Server != nil
        let t3 = AgentStatus(
            kind: .t3Code,
            isInstalled: t3Installed,
            isConnected: direct,
            detail: direct ? "Shared across local providers" : t3Installed ? "Paste the setup request into a T3 Code thread." : "Not installed"
        )
        return [claudeStatus(), codexStatus(), antigravityStatus(), t3, openCodeStatus()]
    }

    private var t3Settings: URL { home.appendingPathComponent(".t3/userdata/settings.json") }

    private var t3Server: [String: Any]? {
        guard let servers = readJSON(t3Settings)?["mcpServers"] as? [String: Any],
              let server = servers[RamDiskConstants.mcpServerName] as? [String: Any],
              server["enabled"] as? Bool != false,
              let transport = server["transport"] as? [String: Any],
              transport["type"] as? String == "stdio",
              transport["command"] as? String == command,
              transport["args"] as? [String] == ["mcp"] else { return nil }
        return transport
    }

    var handlesT3TaskLogs: Bool {
        (t3Server?["env"] as? [[String: Any]])?.contains {
            $0["name"] as? String == "RAMDISK_T3_TASK_LOGS" && $0["value"] as? String == "1"
        } == true
    }

    public func setConnected(_ kind: AgentKind, _ connected: Bool) throws {
        switch kind {
        case .claudeCode:
            let files = claudeFiles()
            guard !files.isEmpty else { throw IntegrationError.notInstalled(kind.displayName) }
            for file in files {
                try updateServer(file, connected: connected, kind: kind)
            }
        case .antigravity:
            guard antigravityStatus().isInstalled else { throw IntegrationError.notInstalled(kind.displayName) }
            try updateServer(antigravityFile, connected: connected, kind: kind)
        case .codex:
            guard exists(".codex") else { throw IntegrationError.notInstalled(kind.displayName) }
            let file = codexFile
            let original = try readExisting(file)
            let text = try original.map { data in
                guard let text = String(data: data, encoding: .utf8) else { throw CocoaError(.fileReadInapplicableStringEncoding) }
                return text
            } ?? ""
            let existing = CodexConfig.registration(in: text, command: command)
            guard existing != .other else { throw IntegrationError.conflict(file.path) }
            guard existing != .absent || connected else { return }
            let updated = connected ? CodexConfig.adding(to: text, command: command) : CodexConfig.removing(from: text)
            if updated != text {
                try write(Data(updated.utf8), to: file, replacing: original)
            }
        case .openCode:
            guard let file = openCodeFile() else { throw IntegrationError.notInstalled(kind.displayName) }
            try updateJSON(file) { root in
                guard root["mcp"] == nil || root["mcp"] is [String: Any] else { throw IntegrationError.unreadable(file.path) }
                var servers = root["mcp"] as? [String: Any] ?? [:]
                let name = RamDiskConstants.mcpServerName
                var entry = servers[name] as? [String: Any] ?? [:]
                guard servers[name] == nil || entry["command"] as? [String] == [command, "mcp"] else {
                    throw IntegrationError.conflict(file.path)
                }
                entry["type"] = "local"
                entry["command"] = [command, "mcp"]
                entry["enabled"] = true
                servers[name] = connected ? entry : nil
                root["mcp"] = servers
            }
        case .t3Code:
            break
        }
    }

    private func updateServer(_ file: URL, connected: Bool, kind: AgentKind) throws {
        try updateJSON(file) { root in
            guard root["mcpServers"] == nil || root["mcpServers"] is [String: Any] else {
                throw IntegrationError.unreadable(file.path)
            }
            var servers = root["mcpServers"] as? [String: Any] ?? [:]
            let name = RamDiskConstants.mcpServerName
            var entry = servers[name] as? [String: Any] ?? [:]
            guard servers[name] == nil || entry["command"] as? String == command else {
                throw IntegrationError.conflict(file.path)
            }
            if connected {
                entry["command"] = command
                entry["args"] = ["mcp"]
                if kind == .claudeCode {
                    entry["type"] = "stdio"
                } else {
                    var environment = entry["env"] as? [String: String] ?? [:]
                    environment["RAMDISK_CLIENT"] = kind.folderName
                    environment["RAMDISK_ANTIGRAVITY_TASK_LOGS"] = "1"
                    entry["env"] = environment
                    entry["disabled"] = nil
                }
                servers[name] = entry
            } else {
                servers[name] = nil
            }
            root["mcpServers"] = servers
        }
    }

    private var antigravityFile: URL { home.appendingPathComponent(".gemini/config/mcp_config.json") }

    private var antigravityServer: [String: Any]? {
        let servers = readJSON(antigravityFile)?["mcpServers"] as? [String: Any]
        guard let server = servers?[RamDiskConstants.mcpServerName] as? [String: Any],
              server["command"] as? String == command, server["args"] as? [String] == ["mcp"],
              server["disabled"] as? Bool != true else { return nil }
        return server
    }

    var taskLogSources: Set<UsageCategory> {
        var sources: Set<UsageCategory> = []
        if handlesT3TaskLogs { sources.insert(.t3Code) }
        let environment = antigravityServer?["env"] as? [String: String]
        if environment?["RAMDISK_ANTIGRAVITY_TASK_LOGS"] == "1" { sources.insert(.antigravity) }
        return sources
    }

    private func antigravityStatus() -> AgentStatus {
        let installed = exists(".gemini/antigravity") || exists(".gemini/antigravity-cli")
            || exists(".gemini/antigravity-ide") || FileManager.default.fileExists(atPath: antigravityFile.path)
        let server = antigravityServer
        let managesLogs = (server?["env"] as? [String: String])?["RAMDISK_ANTIGRAVITY_TASK_LOGS"] == "1"
        let detail = server == nil || managesLogs ? "Temporary files and new task logs" : "Temporary files"
        return AgentStatus(kind: .antigravity, isInstalled: installed, isConnected: server != nil,
                           detail: installed ? detail : "Not installed")
    }

    // MARK: - Claude Code

    private func claudeFiles() -> [URL] {
        var files = [home.appendingPathComponent(".claude.json")]
        let profiles = home.appendingPathComponent(".claude-profiles")
        let names = (try? FileManager.default.contentsOfDirectory(atPath: profiles.path)) ?? []
        files += names.sorted().map { profiles.appendingPathComponent($0).appendingPathComponent(".claude.json") }
        return files.filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    private func claudeStatus() -> AgentStatus {
        let files = claudeFiles()
        let connected = files.filter { file in
            let servers = readJSON(file)?["mcpServers"] as? [String: Any]
            let server = servers?[RamDiskConstants.mcpServerName] as? [String: Any]
            return server?["command"] as? String == command && server?["args"] as? [String] == ["mcp"]
        }
        let detail: String = if files.isEmpty {
            "Not installed"
        } else if files.count == 1 {
            "~/.claude.json"
        } else {
            "\(connected.count) of \(files.count) profiles"
        }
        return AgentStatus(
            kind: .claudeCode,
            isInstalled: !files.isEmpty,
            isConnected: !files.isEmpty && connected.count == files.count,
            detail: detail
        )
    }

    // MARK: - Codex

    private var codexFile: URL { home.appendingPathComponent(".codex/config.toml") }

    private func codexStatus() -> AgentStatus {
        let installed = exists(".codex")
        let text = (try? String(contentsOf: codexFile, encoding: .utf8)) ?? ""
        return AgentStatus(
            kind: .codex,
            isInstalled: installed,
            isConnected: installed && CodexConfig.contains(text, command: command),
            detail: installed ? "~/.codex/config.toml" : "Not installed"
        )
    }

    // MARK: - OpenCode

    private func openCodeFile() -> URL? {
        let folder = home.appendingPathComponent(".config/opencode")
        guard FileManager.default.fileExists(atPath: folder.path) else { return nil }
        let json = folder.appendingPathComponent("opencode.json")
        let jsonc = folder.appendingPathComponent("opencode.jsonc")
        if !FileManager.default.fileExists(atPath: json.path), FileManager.default.fileExists(atPath: jsonc.path) {
            return jsonc
        }
        return json
    }

    private func openCodeStatus() -> AgentStatus {
        guard let file = openCodeFile() else {
            return AgentStatus(kind: .openCode, isInstalled: false, isConnected: false, detail: "Not installed")
        }
        let servers = readJSON(file)?["mcp"] as? [String: Any]
        let entry = servers?[RamDiskConstants.mcpServerName] as? [String: Any]
        return AgentStatus(
            kind: .openCode,
            isInstalled: true,
            isConnected: entry?["command"] as? [String] == [command, "mcp"] && entry?["enabled"] as? Bool != false,
            detail: "~/.config/opencode/\(file.lastPathComponent)"
        )
    }

    // MARK: - Files

    private func exists(_ relative: String) -> Bool {
        FileManager.default.fileExists(atPath: home.appendingPathComponent(relative).path)
    }

    private func readJSON(_ url: URL) -> [String: Any]? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    private func readExisting(_ url: URL) throws -> Data? {
        do { return try Data(contentsOf: url) }
        catch CocoaError.fileReadNoSuchFile { return nil }
    }

    private func updateJSON(_ url: URL, _ mutate: (inout [String: Any]) throws -> Void) throws {
        var root: [String: Any] = [:]
        let original = try readExisting(url)
        if let data = original, !data.isEmpty {
            guard let parsed = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
                throw IntegrationError.unreadable(url.path)
            }
            root = parsed
        }
        try mutate(&root)
        let data = try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .withoutEscapingSlashes, .sortedKeys])
        if data != original { try write(data, to: url, replacing: original) }
    }

    /// Writes through a symlink and keeps the file mode. The first change saves a copy of the original file.
    private func write(_ data: Data, to url: URL, replacing original: Data?) throws {
        let manager = FileManager.default
        let target = url.resolvingSymlinksInPath()
        let attributes = try? manager.attributesOfItem(atPath: target.path)
        let backup = target.appendingPathExtension("before-ramdisk")
        if original != nil, !manager.fileExists(atPath: backup.path) {
            try manager.copyItem(at: target, to: backup)
        }
        let parent = target.deletingLastPathComponent()
        try manager.createDirectory(at: parent, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let stage = parent.appendingPathComponent(".ramdisk-\(UUID().uuidString)")
        let mode = attributes?[.posixPermissions] ?? 0o600
        guard manager.createFile(atPath: stage.path, contents: data, attributes: [.posixPermissions: mode]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        defer { try? manager.removeItem(at: stage) }
        guard try readExisting(target) == original else { throw IntegrationError.changed(target.path) }
        guard rename(stage.path, target.path) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    }
}

enum CodexConfig {
    static let header = "[mcp_servers.\(RamDiskConstants.mcpServerName)]"
    enum Registration { case absent, connected, other }

    static func block(command: String) -> String {
        let escaped = command.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        return "\(header)\ncommand = \"\(escaped)\"\nargs = [\"mcp\"]\n"
    }

    static func contains(_ text: String, command: String) -> Bool {
        registration(in: text, command: command) == .connected
    }

    static func registration(in text: String, command: String) -> Registration {
        let lines = text.components(separatedBy: .newlines)
        let expected = block(command: command).split(separator: "\n").map(String.init)
        var inServers = false
        for (index, line) in lines.enumerated() {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.hasPrefix("#") else { continue }
            let key = trimmed.prefix { $0 != "#" }.filter { !$0.isWhitespace && $0 != "\"" && $0 != "'" }
            if key.hasPrefix("[") { inServers = key == "[mcp_servers]" }
            if trimmed == header {
                let fields = lines[index...].dropFirst().prefix { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("[") }
                    .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty && !$0.hasPrefix("#") }
                guard fields.contains(expected[1]), fields.contains(expected[2]),
                      !fields.contains(where: { $0.filter { !$0.isWhitespace }.hasPrefix("enabled=false") }) else { return .other }
                return .connected
            }
            if key == header || key.hasPrefix("[mcp_servers.ramdisk.") || key.hasPrefix("mcp_servers.ramdisk=")
                || key.hasPrefix("mcp_servers.ramdisk.") || (inServers && (key.hasPrefix("ramdisk=") || key.hasPrefix("ramdisk."))) {
                return .other
            }
        }
        return .absent
    }

    static func adding(to text: String, command: String) -> String {
        if contains(text, command: command) { return text }
        var base = removing(from: text)
        if !base.isEmpty, !base.hasSuffix("\n") { base += "\n" }
        if !base.isEmpty { base += "\n" }
        return base + block(command: command)
    }

    static func removing(from text: String) -> String {
        let subtablePrefix = String(header.dropLast()) + "."
        var kept: [Substring] = []
        var isInsideBlock = false
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("[") {
                isInsideBlock = trimmed == header || trimmed.hasPrefix(subtablePrefix)
            }
            if !isInsideBlock { kept.append(line) }
        }
        while kept.count > 1, kept[kept.count - 1].isEmpty, kept[kept.count - 2].isEmpty {
            kept.removeLast()
        }
        return kept.joined(separator: "\n")
    }
}
