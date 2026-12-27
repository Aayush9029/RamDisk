import Darwin
import Foundation
import RamDiskCore

/// The styled screens of the CLI.
struct Dashboard {
    let terminal: Terminal

    func overview(_ status: HelperStatus, workspaces: [Workspace], history: [UInt64] = []) -> [String] {
        let width = terminal.width
        let disk = status.disk
        var lines = [""]

        let state = Self.activity(status.activity) ?? (disk.isMounted ? "mounted" : "not mounted")
        let title = status.configuration.volumeName
        let path = Terminal.fit(disk.mountPath ?? "", max(0, width - title.count - state.count - 4))
        let stateTone: Terminal.Tone = status.activity.isBusy ? .warning : .good
        lines.append(terminal.bold(title) + "  " + terminal.dim(path) + "  "
            + (disk.isMounted || status.activity.isBusy ? terminal.paint(state, stateTone) : terminal.dim(state)))
        lines.append("")

        let usages = UsageCategory.displayOrder.map { disk[$0] }.filter { $0.bytes > 0 }
        let bar = terminal.bar(usages.map { ($0.bytes, .hex($0.category.hexColor)) }, of: disk.capacity, width: width)
        lines += [bar, bar, bar]

        if disk.isMounted {
            let used = ByteFormat.string(disk.used)
            let rest = " of \(ByteFormat.string(disk.capacity))  \(Self.percent(disk.used, of: disk.capacity))"
            let free = "\(ByteFormat.string(disk.free)) free"
            lines.append(terminal.bold(used) + rest + Terminal.fitRight(free, width - used.count - rest.count))
            lines.append("")
            for usage in usages {
                let count = usage.category == .system ? "" : "\(usage.itemCount) \(usage.itemCount == 1 ? "item" : "items")"
                lines.append(terminal.paint("⣿", .hex(usage.category.hexColor)) + " "
                    + Terminal.fit(usage.category.displayName, 12)
                    + Terminal.fitRight(ByteFormat.string(usage.bytes), 9)
                    + terminal.dim(Terminal.fitRight(Self.percent(usage.bytes, of: disk.capacity), 6)
                        + (count.isEmpty ? "" : "   " + count)))
            }
        } else {
            lines.append(terminal.dim(status.configuration.keepContents && status.hasSnapshot
                ? "Your files are on the SSD and return at the next mount."
                : "The next disk is \(ByteFormat.whole(status.configuration.sizeBytes))."))
        }

        if history.count > 1 {
            let recent = Array(history.suffix(width - 12))
            lines += ["", terminal.bold("Disk use") + "    "
                + terminal.paint(Terminal.sparkline(recent), .hex(0x3D8BFF)),
                terminal.dim("            peak \(ByteFormat.string(recent.max() ?? 0))")]
        }

        let memory = status.memory
        let tone: Terminal.Tone = switch memory.pressure {
        case .normal: .good
        case .warning: .warning
        case .critical: .bad
        }
        lines += ["", terminal.bold("Mac memory") + "  "
            + terminal.bar([(memory.used, tone)], of: memory.total, width: width - 12)]
        var detail = "\(ByteFormat.string(memory.used)) of \(ByteFormat.string(memory.total)), \(memory.pressure.rawValue) pressure"
        if disk.isMounted { detail += ", disk holds \(ByteFormat.string(disk.memoryHeld))" }
        lines.append(terminal.dim("            " + detail))

        if !workspaces.isEmpty {
            lines += ["", terminal.bold("Workspaces") + terminal.dim("  \(workspaces.count)")]
            lines += table(workspaces.sorted { ($0.bytes ?? 0) > ($1.bytes ?? 0) }.prefix(6))
            if workspaces.count > 6 { lines.append(terminal.dim("\(workspaces.count - 6) more: ramdisk workspaces")) }
        }

        if let error = status.lastError {
            lines += ["", terminal.paint("! ", .bad) + error]
        }
        if !disk.isMounted {
            if !status.activity.isBusy { lines += ["", hint("Create the disk.", "ramdisk mount")] }
        } else {
            let suggestion = Suggestion.make(status: status, clearing: nil)
            switch suggestion.action {
            case .clear(let category):
                lines += ["", hint(suggestion.text, "ramdisk clear \(category.relativePath ?? "")")]
            case .reclaim:
                lines += ["", hint(suggestion.text, "ramdisk reclaim")]
            case nil:
                break
            }
        }
        return (lines + [""]).map { $0.isEmpty ? "" : "  " + $0 }
    }

    func table(_ workspaces: some Sequence<Workspace>) -> [String] {
        workspaces.map { workspace in
            let kind = AgentKind.allCases.first { $0.folderName == workspace.owner }
            let owner = Terminal.fit(Self.displayName(workspace.owner), 12)
            let isOnRAM = workspace.onRAM == true
            let age = workspace.sessionEnded == true ? "ended" : Self.age(workspace.modified)
            return terminal.paint("⣿", .hex((kind?.category ?? .other).hexColor)) + " "
                + Terminal.fit(workspace.name, max(8, terminal.width - 40)) + " " + terminal.dim(owner)
                + Terminal.fitRight(ByteFormat.string(workspace.bytes ?? 0), 9) + "  "
                + (isOnRAM ? "RAM" : terminal.paint("SSD", .warning)) + terminal.dim(Terminal.fitRight(age, 8))
        }
    }

    func settings(_ configuration: DiskConfiguration) -> [String] {
        Setting.allCases.map { setting in
            let value = setting.text(in: configuration)
            let isOff = value == "off"
            let dot = isOff ? terminal.dim("○") : terminal.paint("●", .good)
                        return "  \(dot) \(Terminal.fit(setting.rawValue, 16))" + (isOff ? terminal.dim(value) : terminal.bold(value))
        } + ["", "  " + terminal.dim("Change one: ramdisk config size 8GB")]
    }

    func agents(_ agents: [AgentStatus]) -> [String] {
        agents.map { agent in
            let dot = agent.isConnected ? terminal.paint("●", .good) : terminal.dim("○")
            let state = agent.isConnected ? "connected" : agent.isInstalled ? "not connected" : "not installed"
            let action = !agent.isConnected && agent.isInstalled && agent.kind != .t3Code
                ? "  ramdisk agents connect \(agent.kind.folderName)" : ""
            return "  \(dot) \(Terminal.fit(agent.kind.displayName, 14))" + (agent.isConnected ? state : terminal.dim(state + action))
        }
    }

    func events(_ lines: [String]) -> [String] {
        let format = Date.VerbatimFormatStyle(
            format: "\(month: .abbreviated) \(day: .twoDigits) \(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)):\(minute: .twoDigits)",
            locale: Locale(identifier: "en_US_POSIX"), timeZone: .current, calendar: Calendar(identifier: .gregorian)
        )
        return lines.compactMap { line in
            guard let event = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                  let kind = event["event"] as? String else { return nil }
            let time = (event["time"] as? String).flatMap { try? Date($0, strategy: .iso8601) }
            let stamp = terminal.dim(Terminal.fit(time.map { $0.formatted(format) } ?? "", 15))
            guard let name = event["name"] as? String else {
                return "  \(stamp)\(terminal.paint("!", .warning)) \(kind)  \(event["reason"] as? String ?? "")"
            }
            let isNew = kind == "create"
            let bytes = (event[isNew ? "expectedBytes" : "bytes"] as? NSNumber)?.uint64Value ?? 0
            let place = event["onRAM"] as? Bool == false ? terminal.paint("SSD", .warning) : "RAM"
            let mark = isNew ? terminal.paint("+", .good) : terminal.dim("−")
            return "  \(stamp)\(mark) \(Terminal.fit(name, max(8, terminal.width - 47))) "
                + terminal.dim(Terminal.fit(Self.displayName(event["owner"] as? String ?? ""), 12))
                + Terminal.fitRight(ByteFormat.string(bytes), 9) + "  " + place
        }
    }

    private func hint(_ text: String, _ command: String) -> String {
        terminal.paint("→", .hex(0x3D8BFF)) + " \(text)  " + terminal.bold(command)
    }

    private static func displayName(_ owner: String) -> String {
        AgentKind.allCases.first { $0.folderName == owner }?.displayName ?? owner
    }

    static func percent(_ part: UInt64, of whole: UInt64) -> String {
        guard whole > 0, part > 0 else { return "0%" }
        let value = Double(part) / Double(whole) * 100
        return value < 1 ? "<1%" : "\(Int(value.rounded()))%"
    }

    static func age(_ date: Date) -> String {
        let idle = max(0, Int(Date().timeIntervalSince(date)))
        return idle < 60 ? "now" : idle < 3600 ? "\(idle / 60) min" : idle < 172_800 ? "\(idle / 3600) h" : "\(idle / 86400) d"
    }

    private static func activity(_ activity: Activity) -> String? {
        switch activity {
        case .idle: nil
        case .creating: "creating"
        case .ejecting: "ejecting"
        case .scanning: "scanning"
        case .clearing(let category, _): "clearing \(category.displayName.lowercased())"
        case .savingSnapshot: "saving"
        case .restoringSnapshot: "restoring"
        }
    }

    /// Redraws the overview on the alternate screen until the user presses q or Control-C.
    static func watch(helper: any HelperBackend, workspaces load: () async -> [Workspace]) async throws -> Never {
        var status = try await helper.status()
        var workspaces = await load()
        var history = [status.disk.used]
        var problem: String?
        let screen = Screen()
        for tick in 1... {
            let terminal = Terminal.detect() ?? Terminal()
            var lines = Dashboard(terminal: terminal).overview(status, workspaces: workspaces, history: history)
            if let problem { lines.append("  " + terminal.paint("! ", .bad) + problem) }
            screen.draw(lines, footer: "  " + terminal.dim("q to quit"), rows: terminal.rows)
            try await Task.sleep(for: .seconds(1))
            do {
                status = try await helper.status()
                problem = nil
            } catch {
                problem = error.localizedDescription
            }
            if tick.isMultiple(of: 5) { workspaces = await load() }
            history = (history + [status.disk.used]).suffix(120)
        }
        fatalError("unreachable")
    }
}

/// Holds the alternate screen and unbuffered input. Every exit restores the terminal.
private final class Screen {
    private var sources: [any DispatchSourceProtocol] = []

    init() {
        var original = termios()
        let isInteractive = tcgetattr(STDIN_FILENO, &original) == 0
        let saved = original
        let leave: @Sendable () -> Void = {
            if isInteractive {
                var mode = saved
                tcsetattr(STDIN_FILENO, TCSANOW, &mode)
            }
            Self.write("\u{1B}[?25h\u{1B}[?1049l")
            exit(0)
        }
        for number in [SIGINT, SIGTERM, SIGHUP] {
            signal(number, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: number, queue: .main)
            source.setEventHandler(handler: leave)
            source.resume()
            sources.append(source)
        }
        if isInteractive {
            var raw = original
            raw.c_lflag &= ~tcflag_t(ICANON | ECHO)
            tcsetattr(STDIN_FILENO, TCSANOW, &raw)
            let source = DispatchSource.makeReadSource(fileDescriptor: STDIN_FILENO, queue: .main)
            source.setEventHandler {
                var key: UInt8 = 0
                if read(STDIN_FILENO, &key, 1) <= 0 || key == UInt8(ascii: "q") { leave() }
            }
            source.resume()
            sources.append(source)
        }
        Self.write("\u{1B}[?1049h\u{1B}[?25l")
    }

    func draw(_ lines: [String], footer: String, rows: Int) {
        let visible = lines.prefix(max(1, rows - 1)) + [footer]
        Self.write("\u{1B}[H" + visible.joined(separator: "\u{1B}[K\r\n") + "\u{1B}[K\u{1B}[J")
    }

    private static func write(_ text: String) {
        FileHandle.standardOutput.write(Data(text.utf8))
    }
}
