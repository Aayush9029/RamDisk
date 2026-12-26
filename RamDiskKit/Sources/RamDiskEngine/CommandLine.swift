import Foundation
import RamDiskCore

public enum RamDiskCommandLine {
    struct Command {
        let name: String
        var arguments = ""
        let summary: String
        var details = ""

        var synopsis: String { arguments.isEmpty ? name : name + " " + arguments }
    }

    private struct Failure: LocalizedError {
        let errorDescription: String?
    }

    static let commands = [
        Command(name: "status", arguments: "[--json]", summary: "Show the disk and memory state"),
        Command(name: "mount", summary: "Create and mount the RAM disk, and print its path"),
        Command(name: "eject", arguments: "[--force]", summary: "Eject the RAM disk", details: """
            Saves the files first when keep-contents is on. When it is off, the files are deleted.
            --force also ejects a disk that is in use, but only when keep-contents is off.
            """),
        Command(name: "reclaim", summary: "Make a new disk with the same files, to return memory to macOS", details: """
            Also applies a changed size or name. Close programs that use the disk first.
            """),
        Command(name: "save", summary: "Save the files to the SSD now"),
        Command(name: "clear", arguments: "<builds|caches|tmp> --yes", summary: "Delete everything in one folder of the disk", details: """
            Without --yes, only shows how much the folder holds.
            """),
        Command(name: "config", arguments: "[--json]", summary: "Show the settings"),
        Command(name: "config get", arguments: "<setting>", summary: "Print one setting"),
        Command(name: "config set", arguments: "<setting> <value>", summary: "Change one setting"),
        Command(name: "path", summary: "Print the mount path"),
        Command(name: "tmp", summary: "Print the temporary path that follows the disk to SSD"),
        Command(name: "open", arguments: "[tmp]", summary: "Open the disk or its temporary folder in Finder"),
        Command(name: "workspace", arguments: "[name] [--bytes estimate]", summary: "Print a scratch path, falling back to disk when needed"),
        Command(name: "capture", arguments: "[name] [--bytes limit]", summary: "Stream stdin to a log, spill to disk and print the final path"),
        Command(name: "remove", arguments: "<path>", summary: "Remove an agent workspace from RAM or disk"),
        Command(name: "workspaces", arguments: "[--json]", summary: "List the workspaces with their size, age and location"),
        Command(name: "log", arguments: "[count]", summary: "Show the latest workspace events"),
        Command(name: "agents", summary: "List the agents and their connections"),
        Command(name: "connect", arguments: "<agent>", summary: "Connect claude, codex, antigravity or opencode"),
        Command(name: "disconnect", arguments: "<agent>", summary: "Remove the RamDisk MCP server from an agent"),
        Command(name: "mcp", summary: "Run the MCP server on stdio"),
        Command(name: "version", summary: "Print the app version"),
        Command(name: "help", arguments: "[command]", summary: "Show this list, or the help for one command"),
    ]

    static var usage: String {
        let lines = commands.map { command in
            let start = "  ramdisk \(command.synopsis)"
            return start.count < 38
                ? start.padding(toLength: 38, withPad: " ", startingAt: 0) + command.summary
                : start + "\n" + String(repeating: " ", count: 38) + command.summary
        }
        return """
        ramdisk: control the RamDisk app from a terminal.

        \(lines.joined(separator: "\n"))

        Exit codes: 0 success, 1 failure, 64 incorrect arguments, 69 the helper does not respond.
        """
    }

    static func help(for name: String) -> String? {
        let matches = commands.filter { $0.name == name || $0.name.hasPrefix(name + " ") }
        guard !matches.isEmpty else { return nil }
        var sections = matches.map { command in
            ["usage: ramdisk \(command.synopsis)", "  \(command.summary).", command.details]
                .filter { !$0.isEmpty }.joined(separator: "\n")
        }
        if name == "config" {
            sections.append("Settings:\n" + Setting.allCases.map {
                "  " + $0.rawValue.padding(toLength: 16, withPad: " ", startingAt: 0) + $0.help
            }.joined(separator: "\n"))
        }
        return sections.joined(separator: "\n\n")
    }

    public static func main() -> Never {
        let arguments = Array(CommandLine.arguments.dropFirst())
        let command = arguments.first ?? "help"

        // launchd starts the helper without arguments and sets this variable to the job label.
        let isLaunchdJob = ProcessInfo.processInfo.environment["XPC_SERVICE_NAME"] == RamDiskConstants.machService
        if command == "agent" || (arguments.isEmpty && isLaunchdJob) {
            runAgent()
        }

        Task {
            let code = await run(command, Array(arguments.dropFirst()))
            exit(code)
        }
        dispatchMain()
    }

    private static func runAgent() -> Never {
        let binary = Bundle.main.executableURL?.resolvingSymlinksInPath().path ?? CommandLine.arguments[0]
        let core = HelperCore(binaryPath: binary)
        let listener = HelperListener(core: core)

        signal(SIGTERM, SIG_IGN)
        let terminate = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        terminate.setEventHandler {
            core.cancelActiveSnapshot()
            DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + .seconds(15)) {
                _exit(0)
            }
            Task {
                await core.shutdown()
                exit(0)
            }
        }
        terminate.resume()

        Task {
            await core.start()
            listener.resume()
        }
        withExtendedLifetime(terminate) {
            dispatchMain()
        }
    }

    static func run(
        _ command: String,
        _ arguments: [String],
        helper: any HelperBackend = HelperConnection(),
        support: URL = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/\(RamDiskConstants.supportFolderName)"),
        output: @Sendable (String) -> Void = { print($0) },
        errors: @Sendable (String) -> Void = { FileHandle.standardError.write(Data(($0 + "\n").utf8)) }
    ) async -> Int32 {
        do {
            try await perform(command, arguments, helper: helper, support: support, output: output)
            return 0
        } catch let error as UsageError {
            errors("ramdisk: \(error.message)")
            errors(help(for: command) ?? "Run “ramdisk help” to see the commands.")
            return 64
        } catch {
            errors("ramdisk: \(error.localizedDescription)")
            return (error as? HelperConnectionError)?.isUnreachable == true ? 69 : 1
        }
    }

    private static func perform(
        _ command: String,
        _ arguments: [String],
        helper: any HelperBackend,
        support: URL,
        output: @Sendable (String) -> Void
    ) async throws {
        if ["help", "--help", "-h"].contains(command) {
            guard let topic = arguments.first else { return output(usage) }
            guard let text = help(for: arguments.joined(separator: " ")) else {
                throw UsageError("There is no command “\(topic)”.")
            }
            return output(text)
        }
        if arguments == ["help"] || arguments.contains("--help") || arguments.contains("-h"), let text = help(for: command) {
            return output(text)
        }

        switch command {
        case "mcp":
            try check(arguments)
            await MCPServer(backend: helper).run()
        case "version", "--version":
            try check(arguments)
            output(MCPServer.appVersion)
        case "status":
            try check(arguments, flags: ["--json"])
            let status = try await helper.status()
            output(try arguments.contains("--json") ? json(status) : summary(status))
        case "mount":
            try check(arguments)
            output(try await helper.mount())
        case "eject":
            try check(arguments, flags: ["--force"])
            try await helper.run(.eject(force: arguments.contains("--force")))
        case "reclaim":
            try check(arguments)
            try await helper.run(.reclaimMemory)
        case "save":
            try check(arguments)
            guard try await helper.status().configuration.keepContents else {
                throw Failure(errorDescription: "keep-contents is off, so a saved copy would not be restored.")
            }
            try await helper.run(.saveSnapshot)
        case "clear":
            try await clear(arguments, helper: helper)
        case "config":
            try await config(arguments, helper: helper, output: output)
        case "tmp":
            try check(arguments)
            let status = try await helper.status()
            let link = TemporaryFolder(support: support).link
            guard status.disk.isMounted || (status.configuration.keepContents && status.hasSnapshot),
                  FileManager.default.fileExists(atPath: link.path) else { throw DiskError.notMounted }
            output(link.path)
        case "path":
            try check(arguments)
            guard let path = try await helper.status().disk.mountPath else { throw DiskError.notMounted }
            output(path)
        case "open":
            guard arguments.isEmpty || arguments == ["tmp"] else { throw UsageError("open accepts only tmp.") }
            try await helper.run(.reveal(arguments.isEmpty ? nil : .temp))
        case "workspace", "capture":
            var options = arguments
            var bytes: UInt64?
            if let index = options.firstIndex(of: "--bytes") {
                guard index + 1 < options.count,
                      let value = UInt64(options[index + 1]) ?? Setting.bytes(options[index + 1]), value > 0 else {
                    throw UsageError("--bytes needs a positive size, such as 67108864 or 64MB.")
                }
                bytes = value
                options.removeSubrange(index...(index + 1))
            }
            try check(options, values: 0...1)
            let environment = ProcessInfo.processInfo.environment
            let owner = MCPServer.ownerFolder(clientName: nil, environment: environment)
            if command == "capture" {
                var capture = try await OutputCapture(helper: helper, owner: owner, name: options.first,
                                                      limit: bytes ?? WorkspaceAllocator.defaultRequest)
                output(try await capture.capture(from: .standardInput))
            } else {
                output(try await helper.route(.create(owner: owner, name: options.first, expectedBytes: bytes,
                                                      thread: environment["T3CODE_THREAD_ID"])))
            }
        case "workspaces":
            try check(arguments, flags: ["--json"])
            let text = try await helper.route(.list)
            if arguments.contains("--json") { return output(text) }
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            let list = try decoder.decode([Workspace].self, from: Data(text.utf8))
            output(list.isEmpty ? "No workspaces." : list.map(line).joined(separator: "\n"))
        case "log":
            try check(arguments, values: 0...1)
            let count = arguments.first.map { Int($0) ?? 0 } ?? 40
            guard count > 0 else { throw UsageError("log needs a positive whole number.") }
            output(EventLog(support: support).recent(count).joined(separator: "\n"))
        case "remove":
            try check(arguments, values: 1...1)
            output(try await helper.route(.remove(path: arguments[0])))
        case "agents":
            try check(arguments)
            output(try await helper.status().agents.map { agent in
                let state = agent.isConnected ? "connected" : agent.isInstalled ? "not connected" : "not installed"
                return agent.kind.folderName.padding(toLength: 14, withPad: " ", startingAt: 0) + state
            }.joined(separator: "\n"))
        case "connect", "disconnect":
            try check(arguments, values: 1...1)
            guard let kind = AgentKind.allCases.first(where: { $0.folderName == arguments[0] }), kind != .t3Code else {
                throw UsageError("The agent is claude, codex, antigravity or opencode.")
            }
            try await helper.run(.setAgentConnected(kind, command == "connect"))
        default:
            throw UsageError("There is no command “\(command)”.")
        }
    }

    /// Rejects unknown arguments, so a typing error never runs a command in its default form.
    private static func check(_ arguments: [String], flags: Set<String> = [], values: ClosedRange<Int> = 0...0) throws {
        if let unknown = arguments.first(where: { $0.hasPrefix("-") && !flags.contains($0) }) {
            throw UsageError("There is no option “\(unknown)”.")
        }
        let options = arguments.filter { $0.hasPrefix("-") }
        guard Set(options).count == options.count else { throw UsageError("An option was given twice.") }
        let count = arguments.count(where: { !$0.hasPrefix("-") })
        guard values.contains(count) else {
            throw UsageError(count > values.upperBound ? "Too many arguments." : "An argument is missing.")
        }
    }

    private static func clear(_ arguments: [String], helper: any HelperBackend) async throws {
        try check(arguments, flags: ["--yes"], values: 1...1)
        let categories: [String: UsageCategory] = ["builds": .builds, "caches": .caches, "tmp": .temp]
        guard let name = arguments.first(where: { $0 != "--yes" }), let category = categories[name] else {
            throw UsageError("The folder is builds, caches or tmp.")
        }
        guard arguments.contains("--yes") else {
            let disk = try await helper.status().disk
            guard disk.isMounted else { throw DiskError.notMounted }
            throw UsageError("\(name) holds \(ByteFormat.string(disk[category].bytes)). Add --yes to delete it.")
        }
        try await helper.run(.clear(category))
    }

    private static func config(_ arguments: [String], helper: any HelperBackend, output: @Sendable (String) -> Void) async throws {
        switch arguments.first {
        case nil, "--json":
            try check(arguments, flags: ["--json"])
            let configuration = try await helper.status().configuration
            if arguments.contains("--json") { return output(try json(configuration)) }
            output(Setting.allCases.map {
                $0.rawValue.padding(toLength: 16, withPad: " ", startingAt: 0) + $0.text(in: configuration)
            }.joined(separator: "\n"))
        case "get":
            try check(arguments, values: 2...2)
            let setting = try Setting(argument: arguments[1])
            output(setting.text(in: try await helper.status().configuration))
        case "set":
            guard arguments.count == 3 else { throw UsageError("config set needs a setting and a value.") }
            let setting = try Setting(argument: arguments[1])
            let status = try await helper.status()
            var configuration = status.configuration
            try setting.apply(arguments[2], to: &configuration)
            let isChanged = configuration != status.configuration
            if isChanged {
                if setting == .size, status.disk.isMounted, configuration.sizeBytes < status.disk.used {
                    let used = ByteFormat.string(status.disk.used)
                    throw Failure(errorDescription: "The disk holds \(used), so its files would not fit. Remove some of them first.")
                }
                try await helper.run(.setConfiguration(configuration))
            }
            let value = setting.text(in: configuration)
            guard try await setting.text(in: helper.status().configuration) == value else {
                throw Failure(errorDescription: "The helper did not keep the new value of \(setting.rawValue).")
            }
            output("\(setting.rawValue) = \(value)")
            if isChanged, let note = setting.note(for: configuration, isMounted: status.disk.isMounted) { output(note) }
        default:
            throw UsageError("config accepts get or set.")
        }
    }

    private static func json(_ value: some Encodable) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return String(decoding: try encoder.encode(value), as: UTF8.self)
    }

    private static func line(_ workspace: Workspace) -> String {
        let idle = max(0, Int(Date().timeIntervalSince(workspace.modified)))
        let age = idle < 3600 ? "\(idle / 60) min" : idle < 172_800 ? "\(idle / 3600) h" : "\(idle / 86400) d"
        let columns = [
            workspace.onRAM == true ? "RAM" : "SSD",
            ByteFormat.string(workspace.bytes ?? 0).padding(toLength: 9, withPad: " ", startingAt: 0),
            ("idle " + age).padding(toLength: 12, withPad: " ", startingAt: 0),
            (workspace.sessionEnded == true ? "session ended" : "").padding(toLength: 13, withPad: " ", startingAt: 0),
            workspace.path,
        ]
        return columns.joined(separator: "  ")
    }

    private static func summary(_ status: HelperStatus) -> String {
        var lines: [String] = []
        if let path = status.disk.mountPath {
            lines.append("\(path)  \(ByteFormat.string(status.disk.used)) of \(ByteFormat.string(status.disk.capacity)) used, holds \(ByteFormat.string(status.disk.memoryHeld)) of memory")
            lines.append("Agent workspace budget  \(ByteFormat.string(status.workspaceBudget ?? 0))")
            if let workspaces = status.workspaces {
                lines.append("Workspaces  \(workspaces.onRAM) on RAM, \(workspaces.onDisk) on the SSD (\(ByteFormat.string(workspaces.diskBytes))), \(workspaces.removedIdle) removed as idle")
            }
            for usage in status.disk.categories where usage.bytes > 0 {
                lines.append("  \(usage.category.displayName.padding(toLength: 14, withPad: " ", startingAt: 0)) \(ByteFormat.string(usage.bytes))")
            }
        } else {
            lines.append("The RAM disk is not mounted.")
        }
        lines.append("Memory  \(ByteFormat.string(status.memory.used)) of \(ByteFormat.string(status.memory.total)) used, pressure \(status.memory.pressure.rawValue)")
        return lines.joined(separator: "\n")
    }
}
