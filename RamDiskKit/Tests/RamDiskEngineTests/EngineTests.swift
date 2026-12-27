import Foundation
import RamDiskCore
import Synchronization
import Testing

@testable import RamDiskEngine

private func temporaryFolder() throws -> URL {
    let url = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
        .appendingPathComponent("ramdisk-tests-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

private func write(_ bytes: Int, to url: URL) throws {
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data(repeating: 7, count: bytes).write(to: url)
}

@Suite struct CodexConfigTests {
    let command = "/Users/me/Library/Application Support/RamDisk/bin/ramdisk"

    @Test func addKeepsOtherServersAndRemoveRestoresTheFile() {
        let original = """
        model = "gpt"

        [mcp_servers.xcode]
        command = "xcrun"
        """
        let added = CodexConfig.adding(to: original, command: command)
        #expect(added.hasPrefix(original))
        #expect(CodexConfig.contains(added, command: command))
        #expect(CodexConfig.adding(to: added, command: command) == added)
        #expect(CodexConfig.removing(from: added).trimmingCharacters(in: .newlines) == original)
    }

    @Test func removeDropsSubtablesAndKeepsLaterTables() {
        let text = """
        [mcp_servers.ramdisk]
        command = "/old/path"
        args = ["mcp"]

        [mcp_servers.ramdisk.env]
        A = "1"

        [mcp_servers.ramdisk_other]
        command = "keep"
        """
        let removed = CodexConfig.removing(from: text)
        #expect(!removed.contains("/old/path"))
        #expect(!removed.contains("A = \"1\""))
        #expect(removed.contains("[mcp_servers.ramdisk_other]\ncommand = \"keep\""))
    }

    @Test func addReplacesAStaleCommand() {
        let stale = CodexConfig.block(command: "/old/path")
        let updated = CodexConfig.adding(to: stale, command: command)
        #expect(!updated.contains("/old/path"))
        #expect(CodexConfig.contains(updated, command: command))
    }
}

@Suite struct AgentIntegrationTests {
    @Test func runningClientsAndNewHelpersCanExchangeStatusAcrossAnUpgrade() throws {
        var previous = HelperStatus()
        previous.disk.categories.removeAll { $0.category == .antigravity }
        previous.agents = [.init(kind: .codex, isInstalled: true, isConnected: true, detail: "")]
        previous.workspaceBudget = 512 << 20
        let encoder = JSONEncoder()
        let decoder = JSONDecoder()
        #expect(try decoder.decode(HelperStatusReply.self, from: encoder.encode(previous)).status == previous)

        var current = previous
        current.disk[.antigravity] = CategoryUsage(category: .antigravity, bytes: 4096, itemCount: 1)
        current.agents.append(.init(kind: .antigravity, isInstalled: true, isConnected: true, detail: ""))
        current.activity = .clearing(category: .antigravity, path: "tasks")
        let response = try encoder.encode(HelperStatusReply(current))
        previous.activity = .clearing(category: .other, path: "tasks")
        #expect(try decoder.decode(HelperStatus.self, from: response) == previous)
        #expect(try decoder.decode(HelperStatusReply.self, from: response).status == current)
    }

    @Test func connectingCodexLeavesOtherServersWithTheSameNameAlone() throws {
        let home = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: home) }
        let file = home.appendingPathComponent(".codex/config.toml")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let integrations = AgentIntegrations(home: home, command: "/bin/ramdisk")
        for original in [
            "[mcp_servers.ramdisk]\ncommand = \"another-tool\"\n",
            "[mcp_servers.\"ramdisk\"]\nurl = \"https://example.com\"\n",
            CodexConfig.block(command: "/bin/ramdisk") + "enabled = false\n"
        ] {
            try Data(original.utf8).write(to: file)
            #expect(integrations.statuses().first { $0.kind == .codex }?.isConnected == false)
            #expect(throws: IntegrationError.conflict(file.path)) { try integrations.setConnected(.codex, true) }
            #expect(try String(contentsOf: file, encoding: .utf8) == original)
        }
    }

    @Test func claudeConnectsEachProfileAndKeepsOtherServers() throws {
        let home = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: home) }
        let main = home.appendingPathComponent(".claude.json")
        let profile = home.appendingPathComponent(".claude-profiles/work/.claude.json")
        try Data(#"{"numStartups": 4, "mcpServers": {"figma": {"command": "figma"}}}"#.utf8).write(to: main)
        try FileManager.default.createDirectory(at: profile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: profile)

        let integrations = AgentIntegrations(home: home, command: "/bin/ramdisk")
        #expect(integrations.statuses().first { $0.kind == .claudeCode }?.isConnected == false)

        try integrations.setConnected(.claudeCode, true)
        let claude = try #require(integrations.statuses().first { $0.kind == .claudeCode })
        #expect(claude.isConnected)
        #expect(claude.detail == "2 of 2 profiles")

        let root = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: main)) as? [String: Any])
        let servers = try #require(root["mcpServers"] as? [String: Any])
        #expect(root["numStartups"] as? Int == 4)
        #expect(servers["figma"] != nil)
        #expect((servers["ramdisk"] as? [String: Any])?["args"] as? [String] == ["mcp"])

        try integrations.setConnected(.claudeCode, false)
        let after = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: main)) as? [String: Any])
        #expect((after["mcpServers"] as? [String: Any])?.keys.sorted() == ["figma"])
    }

    @Test func t3NeedsItsOwnEnabledServerForSharedRouting() throws {
        let home = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: home) }
        for folder in [".t3/userdata", ".codex"] {
            try FileManager.default.createDirectory(at: home.appendingPathComponent(folder), withIntermediateDirectories: true)
        }
        let integrations = AgentIntegrations(home: home, command: "/bin/ramdisk")
        #expect(integrations.statuses().first { $0.kind == .t3Code }?.isConnected == false)
        try integrations.setConnected(.codex, true)
        #expect(integrations.statuses().first { $0.kind == .t3Code }?.isConnected == false)
        let settings = home.appendingPathComponent(".t3/userdata/settings.json")
        let registered = #"{"mcpServers":{"ramdisk":{"enabled":true,"transport":{"type":"stdio","command":"/bin/ramdisk","args":["mcp"],"env":[{"name":"RAMDISK_T3_TASK_LOGS","value":"1"}]}}}}"#
        try Data(registered.utf8).write(to: settings)
        #expect(integrations.statuses().first { $0.kind == .t3Code }?.isConnected == true)
        #expect(integrations.handlesT3TaskLogs)
        try Data(registered.replacingOccurrences(of: "true", with: "false").utf8).write(to: settings)
        #expect(!integrations.handlesT3TaskLogs)
    }

    @Test func antigravityConnectAndDisconnectPreserveOtherServersAndDisabledState() throws {
        let home = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: home) }
        let file = home.appendingPathComponent(".gemini/config/mcp_config.json")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let original = #"{"mcpServers":{"local":{"command":"tool"},"ramdisk":{"command":"/bin/ramdisk","args":["mcp"],"disabled":true}}}"#
        try Data(original.utf8).write(to: file)
        let integrations = AgentIntegrations(home: home, command: "/bin/ramdisk")
        #expect(integrations.statuses().first { $0.kind == .antigravity }?.isConnected == false)
        try integrations.setConnected(.antigravity, true)
        #expect(integrations.statuses().first { $0.kind == .antigravity }?.isConnected == true)
        try integrations.setConnected(.antigravity, false)
        let saved = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: [String: [String: String]]]
        #expect(saved == ["mcpServers": ["local": ["command": "tool"]]])
        #expect(try String(contentsOf: file.appendingPathExtension("before-ramdisk"), encoding: .utf8) == original)
    }

    @Test func openCodeWritesALocalServerAndRejectsCommentedJSON() throws {
        let home = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: home) }
        let file = home.appendingPathComponent(".config/opencode/opencode.json")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(#"{"mcp": {"proxyman": {"type": "local"}}}"#.utf8).write(to: file)
        let integrations = AgentIntegrations(home: home, command: "/bin/ramdisk")

        try integrations.setConnected(.openCode, true)
        let root = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        let servers = try #require(root["mcp"] as? [String: Any])
        #expect(servers["proxyman"] != nil)
        #expect((servers["ramdisk"] as? [String: Any])?["command"] as? [String] == ["/bin/ramdisk", "mcp"])
        #expect(integrations.statuses().first { $0.kind == .openCode }?.isConnected == true)

        try Data("{ // comment\n}".utf8).write(to: file)
        #expect(throws: IntegrationError.unreadable(file.resolvingSymlinksInPath().path)) {
            try integrations.setConnected(.openCode, true)
        }
    }

    @Test func aMissingAgentReportsNotInstalled() throws {
        let home = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: home) }
        let integrations = AgentIntegrations(home: home, command: "/bin/ramdisk")
        #expect(integrations.statuses().allSatisfy { !$0.isInstalled && !$0.isConnected })
        #expect(throws: IntegrationError.notInstalled("Codex")) {
            try integrations.setConnected(.codex, true)
        }
    }
}

@Suite struct UsageScannerTests {
    @Test func scanSortsItemsIntoCategories() throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        DiskManager.createFolders(root: root.path)
        try write(40_000, to: root.appendingPathComponent("agents/claude/big/a.bin"))
        try write(10_000, to: root.appendingPathComponent("agents/claude/small/a.bin"))
        try write(20_000, to: root.appendingPathComponent("agents/unknown/x/a.bin"))
        try write(20_000, to: root.appendingPathComponent("tmp/file.bin"))
        try write(20_000, to: root.appendingPathComponent("loose.bin"))
        try write(20_000, to: root.appendingPathComponent(".ramdisk"))

        let usage = try #require(UsageScanner.scan(root: root.path))
        let byCategory = Dictionary(uniqueKeysWithValues: usage.map { ($0.category, $0) })

        #expect(byCategory[.claudeCode]?.itemCount == 2)
        #expect(byCategory[.claudeCode]?.largestName == "big")
        #expect((byCategory[.claudeCode]?.bytes ?? 0) >= 50_000)
        #expect(byCategory[.temp]?.itemCount == 1)
        #expect(byCategory[.other]?.itemCount == 2)
        #expect(byCategory[.codex]?.bytes == 0)
    }

    @Test func aCancelledScanReturnsNoResult() throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        try write(100, to: root.appendingPathComponent("tmp/file.bin"))
        #expect(UsageScanner.scan(root: root.path, isCancelled: { true }) == nil)
    }
}

@Suite struct WorkspaceTests {
    @Test func slugKeepsOnlySafeCharacters() {
        #expect(Workspaces.slug("My Repo / feature#12") == "my-repo-feature-12")
        #expect(Workspaces.slug("../..") == "workspace")
        #expect(Workspaces.slug(nil) == "workspace")
    }

    @Test func removeRefusesPathsOutsideAWorkspace() throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let path = try Workspaces.create(root: root.path, owner: "codex", name: "Build Cache")
        #expect(path.hasPrefix(root.path + "/agents/codex/build-cache-"))
        #expect(Workspaces.list(root: root.path).map(\.path) == [path])

        for bad in [root.path, root.path + "/agents/codex", path + "/../../../tmp", "/etc"] {
            #expect(throws: WorkspaceError.self) {
                try Workspaces.remove(root: root.path, path: bad)
            }
        }
        try Workspaces.remove(root: root.path, path: path)
        #expect(Workspaces.list(root: root.path).isEmpty)
    }

    @Test func idleRemovalKeepsRecentWorkspacesAndIsShorterAfterTheSessionEnds() throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let make = { try Workspaces.create(root: root.path, owner: "claude", name: $0) }
        let (old, recent, orphan, live) = (try make("old"), try make("recent"), try make("orphan"), try make("live"))
        var ended = try #require(WorkspaceSession(pid: getpid()))
        ended.started -= 1
        Workspaces.mark(orphan, session: ended)
        Workspaces.mark(live, session: try #require(WorkspaceSession(pid: getpid())))
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -30 * 3600)], ofItemAtPath: old)
        for path in [orphan, live] {
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -8 * 3600)], ofItemAtPath: path)
        }

        #expect(Workspaces.removeIdle(root: root.path, retentionHours: 0).isEmpty)
        #expect(Set(Workspaces.removeIdle(root: root.path, retentionHours: 24).map(\.path)) == [old, orphan])
        #expect(Set(Workspaces.list(root: root.path).map(\.path)) == [recent, live])
    }

    @Test func onlyWorkspacesOfDeletedThreadsWithADeletedRootAreRemoved() throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let ids = ["import:claudeAgent:" + UUID().uuidString.lowercased()] + (1..<5).map { _ in UUID().uuidString.lowercased() }
        let (gone, live, child, recent, justDeleted) = (ids[0], ids[1], ids[2], ids[3], ids[4])
        let database = root.appendingPathComponent("state.sqlite").path
        let row = { (id: String, parent: String, deleted: String) in
            "INSERT INTO orchestration_v2_projection_threads VALUES ('\(id)', \(deleted), '{\"lineage\":{\"rootThreadId\":\"\(parent)\"}}');"
        }
        let old = "'2026-01-01T00:00:00.000Z'"
        let sql = "CREATE TABLE orchestration_v2_projection_threads (thread_id TEXT PRIMARY KEY, deleted_at TEXT, payload_json TEXT);"
            + row(gone, gone, old) + row(live, live, "NULL") + row(child, live, old) + row(recent, recent, old)
            + row(justDeleted, justDeleted, "strftime('%Y-%m-%dT%H:%M:%fZ', 'now')")
        let sqlite = Process()
        sqlite.executableURL = URL(fileURLWithPath: "/usr/bin/sqlite3")
        sqlite.arguments = [database, sql]
        try sqlite.run()
        sqlite.waitUntilExit()

        var paths: [String: String] = [:]
        for id in ids + ["it's", UUID().uuidString.lowercased()] {
            let path = try Workspaces.create(root: root.path, owner: "t3code", name: "job")
            Workspaces.mark(path, thread: id)
            if id != recent {
                try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -3600)], ofItemAtPath: path)
            }
            paths[id] = path
        }

        #expect(Workspaces.removeDeletedThreads(root: root.path, database: root.path + "/missing.sqlite").isEmpty)
        #expect(Workspaces.removeDeletedThreads(root: root.path, database: database).map(\.path) == [paths[gone]])
        #expect(Workspaces.list(root: root.path).count == 6)
    }

    @Test func anIdleWorkspaceReleasesTheUnusedPartOfItsEstimate() throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        var allocator = WorkspaceAllocator(support: root.appendingPathComponent("Support"))
        var disk = DiskState()
        disk.isMounted = true
        disk.mountPath = root.path
        disk.capacity = 1 << 30
        var memory = MemoryStats()
        memory.total = 16 << 30
        let request = WorkspaceRequest.create(owner: "t3code", name: "test", expectedBytes: 600 << 20)
        let first = try allocator.perform(request, disk: disk, memory: memory)
        allocator.rightSize()
        #expect(try allocator.perform(request, disk: disk, memory: memory).contains("/Overflow/"))
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -3600)], ofItemAtPath: first)
        allocator.rightSize()
        #expect(try allocator.perform(request, disk: disk, memory: memory).hasPrefix(root.path + "/agents/"))
    }

    @Test func linkedOwnerCannotRedirectCreatesOrDeletesToSource() throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("source")
        let agents = root.appendingPathComponent("agents")
        let file = source.appendingPathComponent("files-123abc/source.swift")
        try write(100, to: file)
        try FileManager.default.createDirectory(at: agents, withIntermediateDirectories: false)
        let link = agents.appendingPathComponent("codex")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: source)
        #expect(throws: WorkspaceError.self) { try Workspaces.create(root: root.path, owner: "codex", name: nil) }
        #expect(throws: WorkspaceError.self) { try Workspaces.remove(root: root.path, path: link.path + "/files-123abc") }
        #expect(!UsageScanner.items(root: root.path).contains { $0.category == .codex })
        #expect(FileManager.default.fileExists(atPath: file.path))
    }

    @Test func concurrentReservationsAndMemoryPressureSpillUntilSpaceReturns() throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        var allocator = WorkspaceAllocator(support: root.appendingPathComponent("Support"))
        var disk = DiskState()
        disk.isMounted = true
        disk.mountPath = root.path
        disk.capacity = 1 << 30
        var memory = MemoryStats()
        memory.total = 16 << 30
        let request = WorkspaceRequest.create(owner: "t3code", name: "test", expectedBytes: 600 << 20)
        let first = try allocator.perform(request, disk: disk, memory: memory)
        #expect(first.hasPrefix(root.path + "/agents/"))
        allocator = WorkspaceAllocator(support: root.appendingPathComponent("Support"))
        let second = try allocator.perform(request, disk: disk, memory: memory)
        #expect(second.contains("/Overflow/"))
        _ = try allocator.perform(.remove(path: first), disk: disk, memory: memory)
        memory.pressure = .warning
        #expect(try allocator.perform(request, disk: disk, memory: memory).contains("/Overflow/"))
        memory.pressure = .normal
        #expect(try allocator.perform(request, disk: disk, memory: memory).hasPrefix(root.path + "/agents/"))
    }
}

private actor FakeBackend: HelperBackend {
    var root: String?
    let mountRoot: String
    var allocator: WorkspaceAllocator
    var commands: [HelperCommand] = []
    var configuration = DiskConfiguration(sizeBytes: 1 << 30)
    let used: UInt64

    init(mountRoot: String, mounted: Bool, used: UInt64 = 0) {
        self.used = used
        allocator = WorkspaceAllocator(support: URL(fileURLWithPath: mountRoot).appendingPathComponent("Support"))
        self.mountRoot = mountRoot
        root = mounted ? mountRoot : nil
    }

    func status() -> HelperStatus {
        var status = HelperStatus()
        status.configuration = configuration
        status.disk.used = used
        status.disk.isMounted = root != nil
        status.disk.mountPath = root
        status.disk.capacity = 1 << 30
        status.memory.total = 16 << 30
        return status
    }

    func workspace(_ request: WorkspaceRequest) throws -> String {
        let current = status()
        return try allocator.perform(request, disk: current.disk, memory: current.memory)
    }

    func run(_ command: HelperCommand) {
        commands.append(command)
        if command == .createDisk { root = mountRoot }
        if case .setConfiguration(let new) = command { configuration = new }
    }
}

@Suite struct MCPServerTests {
    private func call(_ server: MCPServer, _ method: String, _ parameters: [String: Any] = [:]) async -> [String: Any]? {
        await server.handle(["jsonrpc": "2.0", "id": 1, "method": method, "params": parameters])
    }

    private func text(_ response: [String: Any]?) -> String? {
        let result = response?["result"] as? [String: Any]
        return (result?["content"] as? [[String: Any]])?.first?["text"] as? String
    }

    @Test func createWorkspaceDoesNotMountAnEjectedDisk() async throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let backend = FakeBackend(mountRoot: root.path, mounted: false)
        let server = MCPServer(backend: backend, environment: [:])

        let created = await call(server, "tools/call", ["name": "ramdisk_create_workspace", "arguments": ["name": "api tests"]])
        let path = try #require(text(created))
        #expect(path.hasPrefix(root.path + "/Support/Overflow/agents/other/"))
        try write(1024, to: URL(fileURLWithPath: path).appendingPathComponent("scratch"))
        _ = await call(server, "tools/call", ["name": "ramdisk_remove_workspace", "arguments": ["path": path]])
        #expect(!FileManager.default.fileExists(atPath: path))
        #expect(await backend.commands.isEmpty)
    }

    @Test func createWorkspaceUsesTheClientFolder() async throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let backend = FakeBackend(mountRoot: root.path, mounted: true)
        let server = MCPServer(backend: backend, environment: [:])

        let hello = await call(server, "initialize", ["protocolVersion": "2025-03-26", "clientInfo": ["name": "codex-mcp-client"]])
        #expect((hello?["result"] as? [String: Any])?["protocolVersion"] as? String == "2025-03-26")

        let created = await call(server, "tools/call", ["name": "ramdisk_create_workspace", "arguments": ["name": "api tests"]])
        let path = try #require(text(created))
        #expect(path.hasPrefix(root.path + "/agents/codex/api-tests-"))
        #expect(FileManager.default.fileExists(atPath: path))

        let removed = await call(server, "tools/call", ["name": "ramdisk_remove_workspace", "arguments": ["path": path]])
        #expect((removed?["result"] as? [String: Any])?["isError"] as? Bool == false)
        #expect(!FileManager.default.fileExists(atPath: path))
    }

    @Test func aT3ThreadOwnsTheWorkspaceForAnyClient() {
        #expect(MCPServer.ownerFolder(clientName: "claude-code", environment: ["T3CODE_THREAD_ID": "x"]) == "t3code")
        #expect(MCPServer.ownerFolder(clientName: "claude-code", environment: [:]) == "claude")
        #expect(MCPServer.ownerFolder(clientName: "opencode", environment: [:]) == "opencode")
        #expect(MCPServer.ownerFolder(clientName: "cursor", environment: [:]) == "other")
        #expect(MCPServer.ownerFolder(clientName: "generic", environment: ["RAMDISK_CLIENT": "antigravity"]) == "antigravity")
        #expect(MCPServer.ownerFolder(clientName: nil, environment: ["CODEX_THREAD_ID": "x"]) == "codex")
        #expect(MCPServer.ownerFolder(clientName: nil, environment: ["CLAUDECODE": "1"]) == "claude")
    }

    @Test func protocolErrorsAndNotifications() async throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let server = MCPServer(backend: FakeBackend(mountRoot: root.path, mounted: true), environment: [:])

        #expect(await server.handle(["jsonrpc": "2.0", "method": "notifications/initialized"]) == nil)
        let unknownMethod = await call(server, "resources/list")
        #expect((unknownMethod?["error"] as? [String: Any])?["code"] as? Int == -32601)
        let unknownTool = await call(server, "tools/call", ["name": "nope"])
        #expect((unknownTool?["error"] as? [String: Any])?["code"] as? Int == -32602)
        let outside = await call(server, "tools/call", ["name": "ramdisk_remove_workspace", "arguments": ["path": "/etc"]])
        #expect((outside?["result"] as? [String: Any])?["isError"] as? Bool == true)
        let tools = await call(server, "tools/list")
        #expect(((tools?["result"] as? [String: Any])?["tools"] as? [[String: Any]])?.count == 4)
    }
}

@Suite struct SnapshotTests {
    @Test func taskFilesCreatedDuringEjectSurviveAlongsideUncontestedLogs() throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let snapshot = Snapshot(url: root.appendingPathComponent("Saved"))
        let path = root.appendingPathComponent("tasks")
        try write(10, to: snapshot.url.appendingPathComponent("task-1.log"))
        try write(20, to: snapshot.url.appendingPathComponent("task-2.log"))
        try write(30, to: path.appendingPathComponent("task-2.log"))
        #expect(throws: Snapshot.Failure.self) { try TaskLogCache.publish(snapshot, at: path.path) }
        #expect(try Data(contentsOf: path.appendingPathComponent("task-1.log")).count == 10)
        #expect(try Data(contentsOf: path.appendingPathComponent("task-2.log")).count == 30)
        #expect(try Data(contentsOf: snapshot.url.appendingPathComponent("task-2.log")).count == 20)
    }

    @Test func restoredWorkspacesStillReserveTheirPeakSize() throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let original = root.appendingPathComponent("Original")
        let restored = root.appendingPathComponent("Restored")
        for folder in [original, restored] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        }
        _ = try Workspaces.create(root: original.path, owner: "t3code", name: "agent", expectedBytes: 600 << 20)
        let snapshot = Snapshot(url: root.appendingPathComponent("Snapshot"))
        try snapshot.save(from: original.path)
        try snapshot.restore(to: restored.path)
        var disk = DiskState()
        disk.isMounted = true
        disk.capacity = 1 << 30
        disk.mountPath = restored.path
        var memory = MemoryStats()
        memory.total = 16 << 30
        var allocator = WorkspaceAllocator(support: root)
        let path = try allocator.perform(.create(owner: "t3code", name: "next", expectedBytes: 400 << 20),
                                         disk: disk, memory: memory)
        #expect(path.hasPrefix(root.path + "/Overflow/"))
    }

    @Test func aSocketOrPipeInAWorkspaceDoesNotBlockTheBackup() throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let disk = root.appendingPathComponent("Disk")
        try write(10, to: disk.appendingPathComponent("agents/t3code/job-123abc/output.log"))
        #expect(mkfifo(disk.appendingPathComponent("agents/t3code/job-123abc/player.pipe").path, 0o600) == 0)
        let snapshot = Snapshot(url: root.appendingPathComponent("Snapshot"))
        try snapshot.save(from: disk.path)
        try snapshot.save(from: disk.path)
        let restored = root.appendingPathComponent("Restored")
        try FileManager.default.createDirectory(at: restored, withIntermediateDirectories: false)
        try snapshot.restore(to: restored.path)
        #expect(try Data(contentsOf: restored.appendingPathComponent("agents/t3code/job-123abc/output.log")).count == 10)
    }

    @Test func failedSaveKeepsLastVerifiedCopyIncludingSameSizeRewrites() throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let disk = root.appendingPathComponent("Volume")
        let file = disk.appendingPathComponent("agents/t3code/log/output")
        try write(6, to: file)
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: file.path)
        let snapshot = Snapshot(url: root.appendingPathComponent("Snapshot"))
        try snapshot.save(from: disk.path)
        let latest = Data("latest".utf8)
        try latest.write(to: file)
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: file.path)
        try snapshot.save(from: disk.path)
        try FileManager.default.removeItem(at: disk)
        #expect(throws: Snapshot.Failure.self) { try snapshot.save(from: disk.path) }
        try FileManager.default.createDirectory(at: disk, withIntermediateDirectories: false)
        try snapshot.restore(to: disk.path)
        #expect(try Data(contentsOf: file) == latest)
    }
}

@Suite struct ConfigurationTests {
    @Test func sizeStaysInsidePhysicalMemory() {
        let memory: UInt64 = 16 << 30
        #expect(DiskConfiguration.clampedSize(64 << 30, physicalMemory: memory) == memory)
        #expect(DiskConfiguration.clampedSize(1, physicalMemory: memory) == DiskConfiguration.minimumSize)
    }

    @Test func nameCannotEscapeTheVolumesFolder() {
        #expect(DiskConfiguration.sanitizedName("../../etc") == "etc")
        #expect(DiskConfiguration.sanitizedName("  ") == "RamDisk")
        #expect(DiskConfiguration.sanitizedName("Scratch Disk") == "Scratch Disk")
    }
}

@Suite struct BackingProcessTests {
    @Test func findsTheProcessOfTheRamDiskAndSkipsOtherImages() {
        let info = """
        framework       : 671.140.2
        ================================================
        image-path      : /Library/Developer/CoreSimulator/Images/A.dmg
        process ID      : 411
        /dev/disk5s1\t41504653-0000-11AA-AA11-00306543ECAC\t/Volumes/RamDisk Other
        ================================================
        image-path      : ram://25165824
        mounting user   : me
        process ID      : 18511
        framework name  : DiskImages
        /dev/disk17\t\t
        /dev/disk18s1\t41504653-0000-11AA-AA11-00306543ECAC\t/Volumes/RamDisk
        ================================================
        image-path      : ram://2048
        process ID      : 999
        /dev/disk21s1\t41504653-0000-11AA-AA11-00306543ECAC\t/Volumes/Scratch
        """
        #expect(DiskManager.backingProcess(mountPath: "/Volumes/RamDisk", hdiutilInfo: info) == 18511)
        #expect(DiskManager.backingProcess(mountPath: "/Volumes/Scratch", hdiutilInfo: info) == 999)
        #expect(DiskManager.backingProcess(mountPath: "/Volumes/Missing", hdiutilInfo: info) == nil)
    }
}

@Suite struct SuggestionTests {
    private func status(_ change: (inout HelperStatus) -> Void) -> HelperStatus {
        var status = HelperStatus()
        status.disk.isMounted = true
        status.disk.capacity = 12 << 30
        change(&status)
        return status
    }

    @Test func smallCleanupStaysOutOfThePanelUntilSpaceIsTight() {
        var sample = status {
            $0.disk[.temp].bytes = 50 << 20
            $0.disk.used = 1 << 30
        }
        #expect(Suggestion.forPanel(status: sample, clearing: nil).action == nil)
        sample.disk.used = 11 << 30
        #expect(Suggestion.forPanel(status: sample, clearing: nil).action == .clear(.temp))
    }

    @Test func smallCleanupDoesNotHideReclaimableMemory() {
        let sample = status {
            $0.disk[.temp].bytes = 50 << 20
            $0.disk.used = 1 << 30
            $0.disk.memoryHeld = 3 << 30
        }
        #expect(Suggestion.forPanel(status: sample, clearing: nil).action == .reclaim)
    }

    @Test func theLargestRebuildableCategoryWins() {
        let suggestion = Suggestion.make(status: status {
            $0.disk[.temp].bytes = 200 << 20
            $0.disk[.caches].bytes = 900 << 20
            $0.disk[.claudeCode].bytes = 4 << 30
        }, clearing: nil)
        #expect(suggestion.action == .clear(.caches))
        #expect(suggestion.actionTitle == "Clear")
        #expect(suggestion.text.hasPrefix("Caches use 900 MB."))
    }

    @Test func smallCategoriesAndAgentWorkspacesAreNotSuggested() {
        let suggestion = Suggestion.make(status: status {
            $0.disk[.temp].bytes = 4 << 20
            $0.disk[.codex].bytes = 6 << 30
            $0.disk.used = 6 << 30
            $0.disk.memoryHeld = 6 << 30
        }, clearing: nil)
        #expect(suggestion.action == nil)
        #expect(suggestion.tone == .done)
    }

    @Test func heldMemoryOfDeletedFilesOffersAReclaim() {
        let idle = status {
            $0.disk.used = 1 << 30
            $0.disk.memoryHeld = 5 << 30
        }
        #expect(Suggestion.make(status: idle, clearing: nil).action == .reclaim)

        var pressured = idle
        pressured.memory.pressure = .warning
        pressured.disk[.caches].bytes = 900 << 20
        let suggestion = Suggestion.make(status: pressured, clearing: nil)
        #expect(suggestion.tone == .warning)
        #expect(suggestion.action == .reclaim)
    }

    @Test func aClearInProgressKeepsItsCategory() {
        let suggestion = Suggestion.make(status: status { $0.disk[.builds].bytes = 3 << 30 }, clearing: .temp)
        #expect(suggestion.action == .clear(.temp))
        #expect(suggestion.text == "Clearing temporary.")
    }
}

private final class SilentXPCListener: NSObject, NSXPCListenerDelegate, HelperXPCProtocol, @unchecked Sendable {
    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection newConnection: NSXPCConnection) -> Bool {
        newConnection.exportedInterface = NSXPCInterface(with: HelperXPCProtocol.self)
        newConnection.exportedObject = self
        newConnection.resume()
        return true
    }

    func status(reply: @escaping @Sendable (Data) -> Void) {}
    func run(_ command: Data, reply: @escaping @Sendable (String?) -> Void) {}
    func workspace(_ request: Data, reply: @escaping @Sendable (String?, String?) -> Void) {}
}

private struct TimeoutXPCBackend: HelperBackend {
    let connection: HelperConnection
    let timeout: TimeInterval

    func status() async throws -> HelperStatus {
        try await connection.status(timeout: timeout)
    }

    func run(_ command: HelperCommand) async throws {
        try await connection.run(command, timeout: timeout)
    }

    func workspace(_ request: WorkspaceRequest) async throws -> String {
        try await connection.workspace(request, timeout: timeout)
    }
}

@Suite struct HangAndTimeoutTests {
    private static func makeHangingScript(at url: URL, marker: URL) throws {
        let script = """
        #!/bin/sh
        sleep 30 &
        echo "$$ $!" > "\(marker.path)"
        wait
        """
        try Data(script.utf8).write(to: url)
        #expect(chmod(url.path, 0o755) == 0)
    }

    private static func waitForMarker(_ url: URL) async throws -> [pid_t] {
        for _ in 0..<40 {
            if let text = try? String(contentsOf: url, encoding: .utf8) {
                let pids = text.split(whereSeparator: \.isWhitespace).compactMap { pid_t($0) }
                if pids.count == 2 { return pids }
            }
            try await Task.sleep(for: .milliseconds(50))
        }
        Issue.record("Timed out waiting for hanging script marker at \(url.path)")
        return []
    }

    private static func isDead(_ pid: pid_t) async -> Bool {
        for _ in 0..<40 {
            if kill(pid, 0) != 0 && errno == ESRCH { return true }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return kill(pid, 0) != 0 && errno == ESRCH
    }

    @Test func hangingSnapshotDoesNotBlockWorkspaceRequestsAndCancelsCleanly() async throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let home = root.appendingPathComponent("home")
        let support = root.appendingPathComponent("support")
        let disk = root.appendingPathComponent("disk")
        for directory in [home, support, disk] {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        let marker = root.appendingPathComponent("pids.txt")
        let hangScript = root.appendingPathComponent("hang-rsync.sh")
        try Self.makeHangingScript(at: hangScript, marker: marker)

        let diskPath = disk.path
        let currentPID = getpid()
        let core = HelperCore(
            binaryPath: "/usr/bin/true",
            home: home,
            support: support,
            rsyncPath: hangScript.path,
            snapshotSyncTimeout: 30,
            snapshotVerifyTimeout: 30,
            diskLookup: { name in
                MountedDisk(path: diskPath, device: "/dev/disk99s1", capacity: 1 << 30, used: 0)
            },
            backingProcessLookup: { _ in currentPID }
        )
        await core.start()
        let started = await core.startBackgroundSnapshot()
        #expect(started)

        let pids = try await Self.waitForMarker(marker)
        #expect(pids.count == 2)

        let clock = ContinuousClock()
        let start = clock.now
        let created = try await core.workspace(.create(owner: "t3code", name: "live", expectedBytes: 1_000_000))
        let elapsed = start.duration(to: clock.now)
        #expect(elapsed < .seconds(2))
        #expect(created.hasPrefix(diskPath + "/agents/t3code/live-"))
        #expect(FileManager.default.fileExists(atPath: created))
        #expect(core.box.read().disk.isMounted)

        _ = try await core.workspace(.remove(path: created))
        #expect(!FileManager.default.fileExists(atPath: created))

        let cancelStart = clock.now
        core.cancelActiveSnapshot()
        await core.waitForActiveSnapshot()
        #expect(cancelStart.duration(to: clock.now) < .seconds(2))
        for pid in pids {
            #expect(await Self.isDead(pid))
        }
    }

    @Test func snapshotTimeoutKillsProcessGroupAndShellDrainsConcurrentStreams() async throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let disk = root.appendingPathComponent("Disk")
        try write(16, to: disk.appendingPathComponent("agents/t3code/job-123abc/output.log"))
        let snapshotURL = root.appendingPathComponent("Snapshot")
        try Snapshot(url: snapshotURL).save(from: disk.path)

        let marker = root.appendingPathComponent("timeout-pids.txt")
        let hangScript = root.appendingPathComponent("hang-rsync.sh")
        try Self.makeHangingScript(at: hangScript, marker: marker)

        let timedSnapshot = Snapshot(
            url: snapshotURL,
            rsyncPath: hangScript.path,
            syncTimeout: 0.4,
            verifyTimeout: 0.4
        )
        let clock = ContinuousClock()
        let start = clock.now
        #expect(throws: Snapshot.TimedOut.self) {
            try timedSnapshot.save(from: disk.path)
        }
        #expect(start.duration(to: clock.now) < .seconds(3))

        let pids = try await Self.waitForMarker(marker)
        #expect(pids.count == 2)
        for pid in pids {
            #expect(await Self.isDead(pid))
        }

        let restored = root.appendingPathComponent("Restored")
        try FileManager.default.createDirectory(at: restored, withIntermediateDirectories: false)
        try Snapshot(url: snapshotURL).restore(to: restored.path)
        #expect(try Data(contentsOf: restored.appendingPathComponent("agents/t3code/job-123abc/output.log")).count == 16)

        let streamResult = Shell.run("/usr/bin/perl", ["-e", "print STDOUT 'a' x 300000; print STDERR 'b' x 300000"], timeout: 5)
        #expect(streamResult.succeeded)
        #expect(streamResult.output.count == 300_000)
        #expect(streamResult.error.count == 300_000)
    }

    @Test func xpcTimeoutFailsFastAndMCPFallsBackToDisk() async throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let support = root.appendingPathComponent("Support")

        let delegate = SilentXPCListener()
        let listener = NSXPCListener.anonymous()
        listener.delegate = delegate
        listener.resume()
        defer { listener.invalidate() }

        let connection = HelperConnection(endpoint: listener.endpoint)
        defer { connection.invalidate() }

        let clock = ContinuousClock()
        let statusStart = clock.now
        do {
            _ = try await connection.status(timeout: 0.3)
            Issue.record("Expected status(timeout:) to fail against a silent XPC listener")
        } catch let error as HelperConnectionError {
            #expect(error.isUnreachable)
        }
        #expect(statusStart.duration(to: clock.now) < .seconds(2))

        let server = MCPServer(
            backend: TimeoutXPCBackend(connection: connection, timeout: 0.3),
            environment: [:],
            fallbackSupport: support
        )
        let createStart = clock.now
        let created = await server.handle([
            "jsonrpc": "2.0",
            "id": 1,
            "method": "tools/call",
            "params": ["name": "ramdisk_create_workspace", "arguments": ["name": "smoke"]],
        ])
        #expect(createStart.duration(to: clock.now) < .seconds(2))
        let result = try #require(created?["result"] as? [String: Any])
        #expect(result["isError"] as? Bool == false)
        let path = try #require((result["content"] as? [[String: Any]])?.first?["text"] as? String)
        #expect(path.hasPrefix(support.path + "/Overflow/agents/other/smoke-"))
        #expect(FileManager.default.fileExists(atPath: path))

        let removeRAM = await server.handle([
            "jsonrpc": "2.0",
            "id": 2,
            "method": "tools/call",
            "params": ["name": "ramdisk_remove_workspace", "arguments": ["path": "/Volumes/RamDisk/agents/t3code/fake-123456"]],
        ])
        let removeResult = try #require(removeRAM?["result"] as? [String: Any])
        #expect(removeResult["isError"] as? Bool == true)
        let removeMessage = try #require((removeResult["content"] as? [[String: Any]])?.first?["text"] as? String)
        #expect(removeMessage.contains("does not respond"))
    }
}

@Suite struct TemporaryFolderTests {
    @Test func editsFollowTheDiskInBothDirections() throws {
        let support = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: support) }
        let folder = TemporaryFolder(support: support)
        let snapshot = Snapshot(url: support.appendingPathComponent("Snapshot"))
        let disk = support.appendingPathComponent("Mounted")
        try write(42, to: disk.appendingPathComponent("tmp/file"))
        try folder.redirect(to: disk.path)
        let file = folder.link.appendingPathComponent("file")
        #expect(try Data(contentsOf: file).count == 42)
        try snapshot.save(from: disk.path)
        try folder.redirect(to: snapshot.url.path)
        try FileManager.default.removeItem(at: disk)
        try Data([1, 2, 3]).write(to: file)
        try FileManager.default.createDirectory(at: disk, withIntermediateDirectories: false)
        try snapshot.restore(to: disk.path)
        try folder.redirect(to: disk.path)
        #expect(try Data(contentsOf: file) == Data([1, 2, 3]))
        try folder.redirect(to: nil)
        #expect(FileManager.default.fileExists(atPath: disk.path + "/tmp/file"))
    }

    @Test func existingDataIsNeverReplacedByALink() throws {
        let support = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: support) }
        let folder = TemporaryFolder(support: support)
        try write(12, to: folder.link)
        try write(1, to: support.appendingPathComponent("tmp/file"))
        #expect(throws: Snapshot.Failure.self) { try folder.redirect(to: support.path) }
        #expect(try Data(contentsOf: folder.link).count == 12)
    }
}

private final class CapturedOutput: Sendable {
    private let lines = Mutex<[String]>([])
    var text: String { lines.withLock { $0.joined(separator: "\n") } }
    func add(_ line: String) { lines.withLock { $0.append(line) } }
}

@Suite struct CommandLineTests {
    private func run(
        _ arguments: [String], _ backend: any HelperBackend, terminal: Terminal? = nil, confirm: (@Sendable (String) -> Bool)? = nil
    ) async -> (code: Int32, output: String, errors: String) {
        let output = CapturedOutput(), errors = CapturedOutput()
        let code = await RamDiskCommandLine.run(
            arguments[0], Array(arguments.dropFirst()), helper: backend,
            support: FileManager.default.temporaryDirectory.appendingPathComponent("ramdisk-tests-unused"),
            terminal: terminal, confirm: confirm, output: { output.add($0) }, errors: { errors.add($0) }
        )
        return (code, output.text, errors.text)
    }

    @Test func eachPrintedSettingIsAcceptedAsInput() throws {
        let configuration = DiskConfiguration(volumeName: "Scratch 2", sizeBytes: 1536 << 20, mountAtLogin: false, keepContents: false,
                                              diskAlertPercent: 0, memoryAlerts: false, workspaceRetentionHours: 168)
        var copy = DiskConfiguration(sizeBytes: 1 << 30)
        for setting in Setting.allCases {
            try setting.apply(setting.text(in: configuration), to: &copy, physicalMemory: 16 << 30)
        }
        #expect(copy == configuration)
    }

    @Test(arguments: [
        ("size", "8"), ("size", "1MB"), ("size", "64GB"), ("size", "-1GB"), ("name", "../escape"), ("name", ""),
        ("keep-contents", "maybe"), ("disk-alert", "100"), ("disk-alert", "0%"), ("retention", "0h"), ("retention", "-1"), ("retention", "400d"),
    ])
    func invalidValuesAreRejectedAndNotClamped(key: String, value: String) throws {
        let original = DiskConfiguration(sizeBytes: 1 << 30)
        var configuration = original
        let setting = try Setting(argument: key)
        #expect(throws: UsageError.self) { try setting.apply(value, to: &configuration, physicalMemory: 16 << 30) }
        #expect(configuration == original)
    }

    @Test func configSetChangesOneFieldAndNeverRemountsTheDisk() async throws {
        let backend = FakeBackend(mountRoot: "/Volumes/Fake", mounted: true, used: 600 << 20)
        var expected = await backend.configuration
        expected.workspaceRetentionHours = 48

        #expect(await run(["config", "set", "retention", "2d"], backend).output == "retention = 48h")
        #expect(await backend.commands == [.setConfiguration(expected)])

        let shrink = await run(["config", "set", "size", "512MB"], backend)
        #expect(shrink.code == 1)
        #expect(await backend.commands.count == 1)

        let json = await run(["config", "--json"], backend).output
        #expect(try JSONDecoder().decode(DiskConfiguration.self, from: Data(json.utf8)) == expected)
    }

    @Test(arguments: [
        ["eject", "--forec"], ["eject", "--force", "--force"], ["eject", "now"], ["clear"], ["clear", "tmp"], ["clear", "agents", "--yes"],
        ["config", "set", "size"], ["config", "delete"], ["reclaim", "--dry-run"], ["unknown"],
    ])
    func incorrectArgumentsNeverReachTheHelper(arguments: [String]) async {
        let backend = FakeBackend(mountRoot: "/Volumes/Fake", mounted: true)
        let result = await run(arguments, backend)
        #expect(result.code == 64)
        #expect(result.output.isEmpty && !result.errors.isEmpty)
        #expect(await backend.commands.isEmpty)
    }

    @Test func helpForADestructiveCommandDoesNotRunIt() async {
        let backend = FakeBackend(mountRoot: "/Volumes/Fake", mounted: true)
        for arguments in [["eject", "--help"], ["help", "eject"], ["reclaim", "-h"]] {
            let result = await run(arguments, backend)
            #expect(result.code == 0 && result.output.hasPrefix("usage: ramdisk"))
        }
        #expect(await backend.commands.isEmpty)
    }

    @Test func clearOnATerminalDeletesOnlyAfterAYes() async {
        let backend = FakeBackend(mountRoot: "/Volumes/Fake", mounted: true)
        #expect(await run(["clear", "tmp"], backend, terminal: Terminal()) { _ in false }.code == 1)
        #expect(await backend.commands.isEmpty)
        #expect(await run(["clear", "tmp"], backend, terminal: Terminal()) { _ in true }.code == 0)
        #expect(await backend.commands == [.clear(.temp)])
    }

    @Test func shortFormsMatchTheLongForms() async {
        let backend = FakeBackend(mountRoot: "/Volumes/Fake", mounted: true)
        #expect(await run(["config", "retention", "2d"], backend).output == "retention = 48h")
        #expect(await run(["config", "retention"], backend).output == run(["config", "get", "retention"], backend).output)
        #expect(await run(["agents", "connect", "codex"], backend).code == 0)
        #expect(await backend.commands.last == .setAgentConnected(.codex, true))
        #expect(await run(["--json"], backend).output == run(["status", "--json"], backend).output)
    }

    @Test func theBarShowsSmallPartsAndNeverOverflows() {
        #expect(Terminal.cells([1, 0, 500], of: 1000, width: 40) == [1, 0, 20])
        #expect(Terminal.cells([1, 1, 1, 997, 400], of: 1000, width: 10).reduce(0, +) == 10)
        #expect(Terminal.cells([5], of: 0, width: 10) == [0])
        #expect(Terminal.graph([0, 50, 100], width: 2, height: 1) == ["\u{2800}⣼"])
    }

    @Test func liveKeysDeleteOnlyAfterASecondKey() {
        var status = HelperStatus()
        status.disk.isMounted = true
        #expect(Dashboard.handle("c", prompt: nil, status: status) == .ask(.clear))
        #expect(Dashboard.handle("e", prompt: nil, status: status) == .ask(.eject))
        #expect(Dashboard.handle("t", prompt: nil, status: status) == .none)
        #expect(Dashboard.handle("\u{1B}", prompt: .eject, status: status) == .none)
        #expect(Dashboard.handle("t", prompt: .clear, status: status) == .run("Clearing tmp", .clear(.temp)))
    }

    @Test func fileSystemCostShowsOnlyWhenItExplainsMissingSpace() {
        var status = HelperStatus()
        status.disk.isMounted = true
        status.disk.capacity = 6 << 30
        let screen = { Dashboard(terminal: Terminal()).overview(status, workspaces: []).joined(separator: "\n") }

        status.disk.used = 21 << 20
        status.disk[.system].bytes = 21 << 20
        #expect(screen().contains("Empty") && !screen().contains("21 MB"))

        status.disk.used = 1 << 30
        status.disk[.system].bytes = 1 << 30
        #expect(screen().contains("Overhead") && screen().contains("1.0 GB used"))
    }

    @Test func aTypingErrorSuggestsTheCommand() {
        #expect(RamDiskCommandLine.closest(to: "staus") == "status")
        #expect(RamDiskCommandLine.closest(to: "frobnicate") == nil)
    }

    @Test func anUnreachableHelperHasItsOwnExitCode() async {
        struct Unreachable: HelperBackend {
            func status() async throws -> HelperStatus { throw HelperConnectionError.unreachable("") }
            func run(_ command: HelperCommand) async throws { throw HelperConnectionError.unreachable("") }
            func workspace(_ request: WorkspaceRequest) async throws -> String { throw HelperConnectionError.unreachable("") }
        }
        #expect(await run(["status", "--json"], Unreachable()).code == 69)
    }
}
