import Foundation
import RamDiskCore

public enum RamDiskCommandLine {
    static let usage = """
    ramdisk: control the RamDisk app from a terminal.

      ramdisk status [--json]     Show the disk and memory state
      ramdisk mount               Create and mount the RAM disk
      ramdisk eject [--force]     Eject the RAM disk
      ramdisk reclaim             Make a new disk with the same files, to return memory to macOS
      ramdisk path                Print the mount path
      ramdisk workspace [name] [--bytes estimate]
                                  Print a scratch path, falling back to disk when needed
      ramdisk capture [name] [--bytes limit]
                                  Stream stdin to a log, spill to disk and print the final path
      ramdisk remove <path>       Remove an agent workspace from RAM or disk
      ramdisk workspaces          List the workspaces with their size, age and location
      ramdisk log [count]         Show the latest workspace events
      ramdisk connect <agent>     Connect claude, codex, antigravity or opencode
      ramdisk disconnect <agent>  Remove the RamDisk MCP server from an agent
      ramdisk mcp                 Run the MCP server on stdio
    """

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

    private static func run(_ command: String, _ arguments: [String]) async -> Int32 {
        let helper = HelperConnection()
        do {
            switch command {
            case "mcp":
                await MCPServer(backend: helper).run()
            case "status":
                let status = try await helper.status()
                if arguments.contains("--json") {
                    let encoder = JSONEncoder()
                    encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
                    print(String(decoding: try encoder.encode(status), as: UTF8.self))
                } else {
                    print(summary(status))
                }
            case "mount":
                print(try await helper.mount())
            case "eject":
                try await helper.run(.eject(force: arguments.contains("--force")))
            case "reclaim":
                try await helper.run(.reclaimMemory)
            case "path":
                guard let path = try await helper.status().disk.mountPath else {
                    throw DiskError.notMounted
                }
                print(path)
            case "workspace", "capture":
                var options = arguments
                var bytes: UInt64?
                if let index = options.firstIndex(of: "--bytes") {
                    guard index + 1 < options.count, let value = UInt64(options[index + 1]), value > 0 else {
                        throw WorkspaceError.invalidSize
                    }
                    bytes = value
                    options.removeSubrange(index...(index + 1))
                }
                guard options.count <= 1, options.first?.hasPrefix("-") != true, options.first != "help" else {
                    print(usage)
                    return 64
                }
                let owner = MCPServer.ownerFolder(clientName: nil, environment: ProcessInfo.processInfo.environment)
                if command == "capture" {
                    var capture = try await OutputCapture(helper: helper, owner: owner, name: options.first,
                                                          limit: bytes ?? WorkspaceAllocator.defaultRequest)
                    print(try await capture.capture(from: .standardInput))
                } else {
                    print(try await helper.route(.create(owner: owner, name: options.first, expectedBytes: bytes,
                                                         thread: ProcessInfo.processInfo.environment["T3CODE_THREAD_ID"])))
                }
            case "workspaces":
                let decoder = JSONDecoder()
                decoder.dateDecodingStrategy = .iso8601
                let list = try decoder.decode([Workspace].self, from: Data(try await helper.route(.list).utf8))
                print(list.isEmpty ? "No workspaces." : list.map(line).joined(separator: "\n"))
            case "log":
                let support = FileManager.default.homeDirectoryForCurrentUser
                    .appendingPathComponent("Library/Application Support/\(RamDiskConstants.supportFolderName)")
                print(EventLog(support: support).recent(arguments.first.flatMap(Int.init) ?? 40).joined(separator: "\n"))
            case "remove":
                guard arguments.count == 1, let path = arguments.first else { print(usage); return 64 }
                print(try await helper.route(.remove(path: path)))
            case "connect", "disconnect":
                guard let kind = AgentKind.allCases.first(where: { $0.folderName == arguments.first }), kind != .t3Code else {
                    print(usage)
                    return 64
                }
                try await helper.run(.setAgentConnected(kind, command == "connect"))
            default:
                print(usage)
                return command == "help" || command == "--help" ? 0 : 64
            }
            return 0
        } catch {
            FileHandle.standardError.write(Data("ramdisk: \(error.localizedDescription)\n".utf8))
            return 1
        }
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
