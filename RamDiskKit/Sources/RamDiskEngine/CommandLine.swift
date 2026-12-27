import Foundation
import RamDiskCore

public enum RamDiskCommandLine {
    enum Group: String, CaseIterable {
        case disk = "Disk"
        case folders = "Scratch folders"
        case more = "More"
    }

    struct Command {
        let name: String
        var arguments = ""
        let group: Group
        let summary: String
        var details = ""

        var synopsis: String { arguments.isEmpty ? name : name + " " + arguments }
    }

    private struct Failure: LocalizedError {
        let errorDescription: String?
    }

    static let commands = [
        Command(name: "status", arguments: "[-w] [--json]", group: .disk, summary: "See the disk, live with -w", details: """
            “ramdisk” without a command does the same.
            -w or --watch stays open, with keys to clear, eject, open and mount.
            """),
        Command(name: "mount", group: .disk, summary: "Create the disk"),
        Command(name: "eject", arguments: "[--force]", group: .disk, summary: "Eject the disk", details: """
            Saves the files first when keep-contents is on. When it is off, the files are deleted.
            --force also ejects a disk that is in use, but only when keep-contents is off.
            """),
        Command(name: "clear", arguments: "<folder> [--yes]", group: .disk, summary: "Empty builds, caches or tmp", details: """
            Asks before it deletes. A script must add --yes.
            """),
        Command(name: "config", arguments: "[setting] [value]", group: .disk, summary: "Show or change the settings", details: """
            ramdisk config             Show every setting, or add --json
            ramdisk config size        Print one setting
            ramdisk config size 8GB    Change one setting
            """),
        Command(name: "agents", arguments: "[connect|disconnect <agent>]", group: .disk, summary: "Show or connect the agents", details: """
            The agent is claude, codex, antigravity or opencode.
            """),
        Command(name: "workspace", arguments: "[name] [--bytes size]", group: .folders, summary: "Make a folder and print its path", details: """
            Uses the SSD when the disk is ejected or memory is low.
            """),
        Command(name: "capture", arguments: "[name] [--bytes limit]", group: .folders, summary: "Save piped output to a log", details: """
            Moves the log to the SSD when it outgrows the limit, and prints the final path.
            """),
        Command(name: "remove", arguments: "<path>", group: .folders, summary: "Delete a folder"),
        Command(name: "workspaces", arguments: "[--json]", group: .more, summary: "List every folder"),
        Command(name: "log", arguments: "[count]", group: .more, summary: "Show the latest folder events"),
        Command(name: "reclaim", group: .more, summary: "Return the memory of deleted files to macOS", details: """
            Makes a new disk with the same files. Also applies a changed size or name.
            Close programs that use the disk first.
            """),
        Command(name: "save", group: .more, summary: "Save the files to the SSD now"),
        Command(name: "open", arguments: "[tmp]", group: .more, summary: "Open the disk in Finder"),
        Command(name: "path", group: .more, summary: "Print the mount path"),
        Command(name: "tmp", group: .more, summary: "Print the tmp path that also works after an eject"),
        Command(name: "connect", arguments: "<agent>", group: .more, summary: "Same as agents connect"),
        Command(name: "disconnect", arguments: "<agent>", group: .more, summary: "Same as agents disconnect"),
        Command(name: "mcp", group: .more, summary: "Run the MCP server on stdio"),
        Command(name: "version", group: .more, summary: "Print the app version"),
    ]

    static func usage(all: Bool = false, terminal: Terminal? = nil) -> String {
        let style = terminal ?? Terminal()
        let shown = commands.filter { all || $0.group != .more }
        var lines = [style.bold("ramdisk") + style.dim("  a disk in memory for temporary files")]
        for group in Group.allCases where all || group != .more {
            lines += ["", style.dim(group.rawValue)]
            lines += shown.filter { $0.group == group }.map { "  " + style.bold(Terminal.fit($0.name, 13)) + $0.summary }
        }
        lines += ["", all
            ? "Exit codes: 0 success, 1 failure, 64 incorrect arguments, 69 the helper does not respond."
            : "Options: ramdisk help <command>. The rest: ramdisk help all."]
        return lines.joined(separator: "\n")
    }

    static func closest(to name: String) -> String? {
        func distance(_ first: [Character], _ second: [Character]) -> Int {
            var row = Array(0...second.count)
            for (i, a) in first.enumerated() {
                var diagonal = row[0]
                row[0] = i + 1
                for (j, b) in second.enumerated() {
                    (diagonal, row[j + 1]) = (row[j + 1], min(row[j + 1] + 1, row[j] + 1, diagonal + (a == b ? 0 : 1)))
                }
            }
            return row[second.count]
        }
        let best = commands.map { ($0.name, distance(Array(name), Array($0.name))) }.min { $0.1 < $1.1 }
        return best.flatMap { $0.1 <= min(2, name.count / 2) ? $0.0 : nil }
    }

    static func help(for name: String) -> String? {
        guard let command = commands.first(where: { $0.name == name }) else { return nil }
        var sections = [["usage: ramdisk \(command.synopsis)", "  \(command.summary).", command.details]
            .filter { !$0.isEmpty }.joined(separator: "\n")]
        if name == "config" {
            sections.append("Settings:\n" + Setting.allCases.map {
                "  " + $0.rawValue.padding(toLength: 16, withPad: " ", startingAt: 0) + $0.help
            }.joined(separator: "\n"))
        }
        return sections.joined(separator: "\n\n")
    }

    public static func main() -> Never {
        let arguments = Array(CommandLine.arguments.dropFirst())
        let command = arguments.first ?? "status"

        // launchd starts the helper without arguments and sets this variable to the job label.
        let isLaunchdJob = ProcessInfo.processInfo.environment["XPC_SERVICE_NAME"] == RamDiskConstants.machService
        if command == "agent" || (arguments.isEmpty && isLaunchdJob) {
            runAgent()
        }

        let terminal = Terminal.detect()
        let confirm = terminal != nil && isatty(STDIN_FILENO) == 1 ? ask : nil
        Task {
            let code = await run(command, Array(arguments.dropFirst()), terminal: terminal, confirm: confirm)
            exit(code)
        }
        dispatchMain()
    }

    private static let ask: @Sendable (String) -> Bool = { question in
        FileHandle.standardOutput.write(Data((question + " [y/N] ").utf8))
        return ["y", "yes"].contains(readLine()?.lowercased() ?? "")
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
        terminal: Terminal? = nil,
        confirm: (@Sendable (String) -> Bool)? = nil,
        output: @Sendable (String) -> Void = { print($0) },
        errors: @Sendable (String) -> Void = { FileHandle.standardError.write(Data(($0 + "\n").utf8)) }
    ) async -> Int32 {
        let isStatusOption = ["-w", "--watch", "--json"].contains(command)
        let arguments = isStatusOption ? [command] + arguments : arguments
        let command = isStatusOption ? "status" : command
        do {
            try await perform(command, arguments, helper: helper, support: support, terminal: terminal, confirm: confirm, output: output)
            return 0
        } catch let error as UsageError {
            errors("ramdisk: \(error.message)")
            let guess = closest(to: command).map { "Did you mean “ramdisk \($0)”?" }
            errors(help(for: command) ?? guess ?? "Run “ramdisk help” to see the commands.")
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
        terminal: Terminal?,
        confirm: (@Sendable (String) -> Bool)?,
        output: @Sendable (String) -> Void
    ) async throws {
        let dashboard = terminal.map(Dashboard.init)
        func done(_ text: String) {
            if let terminal { output(terminal.done(text)) }
        }
        if ["help", "--help", "-h"].contains(command) {
            guard let topic = arguments.first else { return output(usage(terminal: terminal)) }
            if arguments == ["all"] { return output(usage(all: true, terminal: terminal)) }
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
            try check(arguments, flags: ["--json", "--watch", "-w"])
            let isLive = arguments.contains("-w") || arguments.contains("--watch")
            guard !isLive || arguments.count == 1 else { throw UsageError("--watch does not take another option.") }
            guard let dashboard else {
                if isLive { throw UsageError("--watch needs a terminal.") }
                let status = try await helper.status()
                return output(try arguments.contains("--json") ? json(status) : summary(status))
            }
            if isLive {
                try await Dashboard.watch(helper: helper) { (try? await workspaces(helper)) ?? [] }
            }
            let status = try await helper.status()
            if arguments.contains("--json") { return output(try json(status)) }
            let list = (try? await workspaces(helper)) ?? []
            output(dashboard.overview(status, workspaces: list).joined(separator: "\n"))
        case "mount":
            try check(arguments)
            let path = try await Terminal.working("Creating the disk", on: terminal) { try await helper.mount() }
            output(terminal?.done("Mounted \(path)") ?? path)
        case "eject":
            try check(arguments, flags: ["--force"])
            let before = try? await helper.status()
            try await Terminal.working("Ejecting", on: terminal) {
                try await helper.run(.eject(force: arguments.contains("--force")))
            }
            done(before?.disk.isMounted == false ? "The disk was not mounted."
                : before?.configuration.keepContents == true ? "Ejected. Your files are on the SSD and return at the next mount."
                : "Ejected.")
        case "reclaim":
            try check(arguments)
            let before = try? await helper.status().disk.memoryHeld
            try await Terminal.working("Making a new disk with the same files", on: terminal) {
                try await helper.run(.reclaimMemory)
            }
            if terminal != nil {
                let after = try? await helper.status().disk.memoryHeld
                if let before, let after, before > after {
                    done("Returned \(ByteFormat.string(before - after)) of memory to macOS.")
                } else {
                    done("Made a new disk with the same files.")
                }
            }
        case "save":
            try check(arguments)
            guard try await helper.status().configuration.keepContents else {
                throw Failure(errorDescription: "keep-contents is off, so a saved copy would not be restored.")
            }
            try await Terminal.working("Saving", on: terminal) { try await helper.run(.saveSnapshot) }
            done("Saved to the SSD.")
        case "clear":
            if let freed = try await clear(arguments, helper: helper, terminal: terminal, confirm: confirm) { done(freed) }
        case "config":
            try await config(arguments, helper: helper, dashboard: dashboard, output: output)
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
            if arguments.contains("--json") { return output(try await helper.route(.list)) }
            let list = try await workspaces(helper)
            let rows = dashboard?.table(list).map { "  " + $0 } ?? list.map(line)
            output(list.isEmpty ? "No workspaces." : rows.joined(separator: "\n"))
        case "log":
            try check(arguments, values: 0...1)
            let count = arguments.first.map { Int($0) ?? 0 } ?? 40
            guard count > 0 else { throw UsageError("log needs a positive whole number.") }
            let events = EventLog(support: support).recent(count)
            output((dashboard?.events(events) ?? events).joined(separator: "\n"))
        case "remove":
            try check(arguments, values: 1...1)
            output(try await helper.route(.remove(path: arguments[0])))
        case "agents":
            if let action = arguments.first, ["connect", "disconnect"].contains(action) {
                return try await perform(action, Array(arguments.dropFirst()), helper: helper, support: support,
                                         terminal: terminal, confirm: confirm, output: output)
            }
            try check(arguments)
            if let dashboard { return output(dashboard.agents(try await helper.status().agents).joined(separator: "\n")) }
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
            done("\(kind.displayName) is \(command)ed.")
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

    private static func workspaces(_ helper: any HelperBackend) async throws -> [Workspace] {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode([Workspace].self, from: Data(try await helper.route(.list).utf8))
    }

    /// Returns what to tell a person who watches the terminal.
    private static func clear(
        _ arguments: [String], helper: any HelperBackend, terminal: Terminal?, confirm: (@Sendable (String) -> Bool)?
    ) async throws -> String? {
        try check(arguments, flags: ["--yes"], values: 1...1)
        let categories: [String: UsageCategory] = ["builds": .builds, "caches": .caches, "tmp": .temp]
        guard let name = arguments.first(where: { $0 != "--yes" }), let category = categories[name] else {
            throw UsageError("The folder is builds, caches or tmp.")
        }
        if !arguments.contains("--yes") {
            let disk = try await helper.status().disk
            guard disk.isMounted else { throw DiskError.notMounted }
            let size = ByteFormat.string(disk[category].bytes)
            guard let confirm else { throw UsageError("\(name) holds \(size). Add --yes to delete it.") }
            guard confirm("Delete everything in \(name) (\(size))?") else {
                throw Failure(errorDescription: "Cancelled. Nothing was deleted.")
            }
        }
        try await Terminal.working("Clearing \(name)", on: terminal) { try await helper.run(.clear(category)) }
        return "Cleared \(name)."
    }

    private static func config(
        _ arguments: [String], helper: any HelperBackend, dashboard: Dashboard?, output: @Sendable (String) -> Void
    ) async throws {
        var arguments = arguments
        if let first = arguments.first, !["get", "set", "--json"].contains(first) {
            arguments.insert(arguments.count == 1 ? "get" : "set", at: 0)
        }
        switch arguments.first {
        case nil, "--json":
            try check(arguments, flags: ["--json"])
            let configuration = try await helper.status().configuration
            if arguments.contains("--json") { return output(try json(configuration)) }
            if let dashboard { return output(dashboard.settings(configuration).joined(separator: "\n")) }
            output(Setting.allCases.map {
                $0.rawValue.padding(toLength: 16, withPad: " ", startingAt: 0) + $0.text(in: configuration)
            }.joined(separator: "\n"))
        case "get":
            try check(arguments, values: 2...2)
            let setting = try Setting(argument: arguments[1])
            output(setting.text(in: try await helper.status().configuration))
        case "set":
            guard arguments.count == 3 else { throw UsageError("config needs one setting and one value.") }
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
        let age = idle < 60 ? "0 min" : Dashboard.age(workspace.modified)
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
