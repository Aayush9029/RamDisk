import Foundation
import RamDiskCore

public protocol HelperBackend: Sendable {
    func status() async throws -> HelperStatus
    func run(_ command: HelperCommand) async throws
    func workspace(_ request: WorkspaceRequest) async throws -> String
}

extension HelperConnection: HelperBackend {}

public enum MountError: LocalizedError {
    case timedOut

    public var errorDescription: String? {
        "The RAM disk did not mount. Open the RamDisk app and create the disk."
    }
}

extension HelperBackend {
    func route(_ request: WorkspaceRequest, fallbackSupport: URL? = nil) async throws -> String {
        do {
            return try await workspace(request)
        } catch let error as HelperConnectionError where error.isUnreachable {
            do {
                return try WorkspaceAllocator.onDisk(request, support: fallbackSupport)
            } catch WorkspaceError.outsideWorkspaces {
                throw error
            }
        }
    }

    /// Mounts the disk when it is not mounted, and returns the mount path.
    public func mount() async throws -> String {
        if let path = try await status().disk.mountPath { return path }
        try await run(.createDisk)
        for _ in 0..<40 {
            if let path = try await status().disk.mountPath { return path }
            try await Task.sleep(for: .milliseconds(250))
        }
        throw MountError.timedOut
    }
}

/// A Model Context Protocol server on stdio: one JSON-RPC message for each line.
public struct MCPServer: Sendable {
    static let instructions = """
    Use ramdisk_create_workspace for disposable agent scratch such as bounded command logs, temporary files, \
    and reproducible caches. Give a realistic expectedBytes for the peak size: a high estimate sends other work to disk. \
    Use one workspace for each task, and use the returned absolute path. \
    A new workspace falls back to the normal disk when RAM is unavailable or low. A file already open cannot spill. \
    Keep source, clones, worktrees, databases, credentials, transcripts, deliverables and large or unbounded builds \
    on normal storage. Never move an existing directory or set a global temporary directory. Bound noisy command output \
    by bytes before it enters a task log. Pipe long output to "$HOME/Library/Application Support/RamDisk/bin/ramdisk" \
    capture to spill it to disk mid-stream. Remove only your own workspace with ramdisk_remove_workspace after use. \
    RamDisk deletes a workspace that stays idle after its session ends, so move each file that you must keep. \
    Never mount or eject the disk.
    """

    let backend: any HelperBackend
    let environment: [String: String]
    let fallbackSupport: URL?
    private let owner = OwnerBox()
    private static let appVersion: String = {
        guard let executable = Bundle.main.executableURL?.resolvingSymlinksInPath() else { return "development" }
        let app = executable.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        return Bundle(url: app)?.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "development"
    }()

    public init(
        backend: any HelperBackend,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        fallbackSupport: URL? = nil
    ) {
        self.backend = backend
        self.environment = environment
        self.fallbackSupport = fallbackSupport
    }

    public func run() async {
        while let line = readLine(strippingNewline: true) {
            guard let data = line.data(using: .utf8),
                  let message = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                  let response = await handle(message),
                  let output = try? JSONSerialization.data(withJSONObject: response, options: [.withoutEscapingSlashes])
            else { continue }
            FileHandle.standardOutput.write(output + Data("\n".utf8))
        }
    }

    func handle(_ message: [String: Any]) async -> [String: Any]? {
        guard let method = message["method"] as? String else { return nil }
        guard let id = message["id"] else { return nil }
        let parameters = message["params"] as? [String: Any] ?? [:]

        switch method {
        case "initialize":
            let client = (parameters["clientInfo"] as? [String: Any])?["name"] as? String
            owner.set(Self.ownerFolder(clientName: client, environment: environment))
            return result(id, [
                "protocolVersion": parameters["protocolVersion"] as? String ?? "2025-06-18",
                "capabilities": ["tools": [String: Any]()],
                "serverInfo": ["name": RamDiskConstants.mcpServerName, "title": "RamDisk", "version": Self.appVersion],
                "instructions": Self.instructions,
            ])
        case "ping":
            return result(id, [:])
        case "tools/list":
            return result(id, ["tools": Self.tools])
        case "tools/call":
            let name = parameters["name"] as? String ?? ""
            let arguments = parameters["arguments"] as? [String: Any] ?? [:]
            do {
                let text = try await call(name, arguments)
                return result(id, ["content": [["type": "text", "text": text]], "isError": false])
            } catch let error as UnknownTool {
                return failure(id, code: -32602, message: "Unknown tool: \(error.name)")
            } catch {
                return result(id, ["content": [["type": "text", "text": error.localizedDescription]], "isError": true])
            }
        default:
            return failure(id, code: -32601, message: "Method not found: \(method)")
        }
    }

    // MARK: - Tools

    private struct UnknownTool: Error {
        var name: String
    }

    private static var tools: [[String: Any]] { [
        tool("ramdisk_status", "Reports the RAM disk mount path, capacity, free space, and the memory pressure of the Mac."),
        tool(
            "ramdisk_create_workspace",
            "Returns a private absolute path for disposable outputs, using disk if RAM cannot safely fit the request.",
            properties: [
                "name": ["type": "string", "description": "A short label for this task."],
                "expectedBytes": ["type": "integer", "minimum": 1, "description": "Peak space needed in bytes. Defaults to 256 MiB."],
            ]
        ),
        tool("ramdisk_list_workspaces", "Lists RAM and overflow workspaces with their size, newest first."),
        tool(
            "ramdisk_remove_workspace",
            "Deletes one agent workspace and its contents from RAM or disk.",
            properties: ["path": ["type": "string", "description": "The absolute path that ramdisk_create_workspace returned."]],
            required: ["path"]
        ),
    ] }

    private static func tool(_ name: String, _ description: String, properties: [String: Any] = [:], required: [String] = []) -> [String: Any] {
        [
            "name": name,
            "description": description,
            "inputSchema": ["type": "object", "properties": properties, "required": required] as [String: Any],
        ]
    }

    private func call(_ name: String, _ arguments: [String: Any]) async throws -> String {
        switch name {
        case "ramdisk_status":
            let status = try await backend.status()
            return Self.json([
                "mounted": status.disk.isMounted,
                "path": status.disk.mountPath as Any? ?? NSNull(),
                "capacityBytes": status.disk.capacity,
                "freeBytes": status.disk.free,
                "free": ByteFormat.string(status.disk.free),
                "availableForWorkspaces": status.workspaceBudget ?? 0,
                "taskLogRoutingEnabled": status.taskLogRoutingEnabled ?? false,
                "taskLogSources": status.taskLogSources ?? [],
                "taskLogVolumes": status.taskLogVolumes ?? 0,
                "memoryPressure": status.memory.pressure.rawValue,
            ])
        case "ramdisk_create_workspace":
            var bytes: UInt64?
            if let value = arguments["expectedBytes"] {
                guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
                      let size = UInt64(number.stringValue), size > 0 else { throw WorkspaceError.invalidSize }
                bytes = size
            }
            return try await backend.route(.create(owner: owner.get(), name: arguments["name"] as? String, expectedBytes: bytes,
                                                   session: getpid(), thread: environment["T3CODE_THREAD_ID"]),
                                             fallbackSupport: fallbackSupport)
        case "ramdisk_list_workspaces":
            return try await backend.route(.list, fallbackSupport: fallbackSupport)
        case "ramdisk_remove_workspace":
            return try await backend.route(.remove(path: arguments["path"] as? String ?? ""), fallbackSupport: fallbackSupport)
        default:
            throw UnknownTool(name: name)
        }
    }

    /// T3 Code runs other agents, so its thread variable wins over the client name.
    static func ownerFolder(clientName: String?, environment: [String: String]) -> String {
        if environment["T3CODE_THREAD_ID"] != nil || environment["RAMDISK_CLIENT"] == "t3code" { return AgentKind.t3Code.folderName }
        if let owner = environment["RAMDISK_CLIENT"], AgentKind.allCases.contains(where: { $0.folderName == owner }) { return owner }
        let name = (clientName ?? "").lowercased()
        if name.contains("claude") { return AgentKind.claudeCode.folderName }
        if name.contains("codex") { return AgentKind.codex.folderName }
        if name.contains("antigravity") || name == "agy" { return AgentKind.antigravity.folderName }
        if name.contains("opencode") { return AgentKind.openCode.folderName }
        if name.contains("t3") { return AgentKind.t3Code.folderName }
        if environment["CLAUDECODE"] == "1" || environment["CLAUDE_CODE_SESSION_ID"] != nil { return AgentKind.claudeCode.folderName }
        if environment["CODEX_THREAD_ID"] != nil { return AgentKind.codex.folderName }
        return "other"
    }

    // MARK: - JSON-RPC

    private func result(_ id: Any, _ value: [String: Any]) -> [String: Any] {
        ["jsonrpc": "2.0", "id": id, "result": value]
    }

    private func failure(_ id: Any, code: Int, message: String) -> [String: Any] {
        ["jsonrpc": "2.0", "id": id, "error": ["code": code, "message": message] as [String: Any]]
    }

    private static func json(_ value: Any) -> String {
        let data = (try? JSONSerialization.data(withJSONObject: value, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])) ?? Data()
        return String(decoding: data, as: UTF8.self)
    }
}

private final class OwnerBox: @unchecked Sendable {
    private let lock = NSLock()
    private var owner = "other"

    func set(_ new: String) { lock.withLock { owner = new } }
    func get() -> String { lock.withLock { owner } }
}
