import Darwin
import Foundation
import RamDiskCore
import Synchronization

/// The styled screens of the CLI.
struct Dashboard {
    let terminal: Terminal

    func overview(_ status: HelperStatus, workspaces: [Workspace], history: [UInt64] = [], isLive: Bool = false) -> [String] {
        let width = terminal.width
        let disk = status.disk
        var lines = [""]

        let state = Self.activity(status.activity) ?? (disk.isMounted ? "mounted" : "ejected")
        let title = status.configuration.volumeName
        let path = Terminal.fit(disk.mountPath ?? "", max(0, width - title.count - state.count - 6))
        let badge = status.activity.isBusy ? terminal.paint("● " + state, .warning)
            : disk.isMounted ? terminal.paint("● " + state, .good) : terminal.dim("○ " + state)
        lines += [terminal.bold(title) + "  " + terminal.dim(path) + "  " + badge, ""]

        let filesUsed = Self.visibleUse(disk)
        let usages = UsageCategory.displayOrder.map { disk[$0] }
            .filter { $0.bytes > 0 && ($0.category != .system || Self.showsOverhead(disk)) }
        let color = { (category: UsageCategory) in Terminal.Tone.hex(category == .system ? 0x8A92A0 : category.hexColor) }
        let bar = terminal.bar(usages.map { ($0.bytes, color($0.category)) }, of: disk.capacity, width: width)
        lines += [bar, bar, bar]

        if disk.isMounted, usages.isEmpty {
            lines.append(terminal.bold("Empty") + terminal.dim(Terminal.fitRight("\(ByteFormat.string(disk.free)) free", width - 5)))
        } else if disk.isMounted {
            let used = ByteFormat.string(filesUsed)
            let share = " used, \(Self.percent(filesUsed, of: disk.capacity))"
            let free = "\(ByteFormat.string(disk.free)) free of \(ByteFormat.string(disk.capacity))"
            lines += [terminal.bold(used) + terminal.dim(share + Terminal.fitRight(free, width - used.count - share.count)), ""]
            let largest = usages.map(\.bytes).max() ?? 0
            let meter = width - 34
            for usage in usages.sorted(by: { $0.bytes > $1.bytes }) {
                let filled = Terminal.cells([usage.bytes], of: largest, width: meter)[0]
                let count = usage.category == .system ? "" : "\(usage.itemCount) \(usage.itemCount == 1 ? "item" : "items")"
                lines.append(Terminal.fit(usage.category == .system ? "Overhead" : usage.category.displayName, 13)
                    + terminal.paint(String(repeating: "━", count: filled), color(usage.category))
                    + String(repeating: " ", count: meter - filled)
                    + Terminal.fitRight(ByteFormat.string(usage.bytes), 9)
                    + terminal.dim(Terminal.fitRight(count, 12)))
            }
        } else {
            lines.append(terminal.dim(status.configuration.keepContents && status.hasSnapshot
                ? "Your files are on the SSD and return at the next mount."
                : "The next disk is \(ByteFormat.whole(status.configuration.sizeBytes))."))
        }

        if history.contains(where: { $0 > 0 }) {
            let peak = "peak \(ByteFormat.string(history.suffix((width - 13) * 2).max() ?? 0))"
            let labels = [terminal.bold(Terminal.fit("Disk use", 13)), terminal.dim(Terminal.fit(peak, 13)), String(repeating: " ", count: 13)]
            lines.append("")
            lines += zip(labels, Terminal.graph(history, width: width - 13, height: 3)).map { $0 + terminal.paint($1, .hex(0x3D8BFF)) }
        }

        let memory = status.memory
        let tone: Terminal.Tone = switch memory.pressure {
        case .normal: .good
        case .warning: .warning
        case .critical: .bad
        }
        lines += ["", terminal.bold(Terminal.fit("Mac memory", 13))
            + terminal.bar([(memory.used, tone)], of: memory.total, width: width - 34)
            + terminal.dim(Terminal.fitRight("\(ByteFormat.string(memory.used)) of \(ByteFormat.string(memory.total))", 21))]
        if memory.pressure != .normal {
            lines.append(String(repeating: " ", count: 13) + terminal.paint("Memory pressure is \(memory.pressure == .critical ? "critical" : "high").", tone))
        }

        if !workspaces.isEmpty {
            lines += ["", terminal.bold("Workspaces") + terminal.dim("  \(workspaces.count)")]
            lines += table(workspaces.sorted { ($0.bytes ?? 0) > ($1.bytes ?? 0) }.prefix(6))
            if workspaces.count > 6 { lines.append(terminal.dim("\(workspaces.count - 6) more: ramdisk workspaces")) }
        }

        if let error = status.lastError {
            lines += ["", terminal.paint("! ", .bad) + error]
        }
        if isLive { return (lines + [""]).map { $0.isEmpty ? "" : "  " + $0 } }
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
                lines += ["", terminal.dim(usages.isEmpty
                    ? "Agents put temporary files here. Make a folder yourself: ramdisk workspace"
                    : "Live view: ramdisk -w")]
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
                + Terminal.fit(Self.shortName(workspace.name), max(8, terminal.width - 40)) + " " + terminal.dim(owner)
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
            return "  \(stamp)\(mark) \(Terminal.fit(Self.shortName(name), max(8, terminal.width - 47))) "
                + terminal.dim(Terminal.fit(Self.displayName(event["owner"] as? String ?? ""), 12))
                + Terminal.fitRight(ByteFormat.string(bytes), 9) + "  " + place
        }
    }

    private func hint(_ text: String, _ command: String) -> String {
        terminal.paint("→", .hex(0x3D8BFF)) + " \(text)  " + terminal.bold(command)
    }

    /// Leaves out the random suffix that keeps folder names unique.
    static func shortName(_ name: String) -> String {
        name.replacing(/-[0-9a-f]{12}$/, with: "")
    }

    private static func displayName(_ owner: String) -> String {
        AgentKind.allCases.first { $0.folderName == owner }?.displayName ?? owner
    }

    /// The `system` category is the used space that no file accounts for, mostly the fixed cost of APFS.
    /// It appears only when it is large enough to explain missing space.
    static func showsOverhead(_ disk: DiskState) -> Bool {
        disk[.system].bytes >= max(64 << 20, disk.capacity / 20)
    }

    static func visibleUse(_ disk: DiskState) -> UInt64 {
        let hidden = showsOverhead(disk) ? 0 : disk[.system].bytes
        return disk.used > hidden ? disk.used - hidden : 0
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

    enum Prompt: Equatable { case clear, eject }

    enum KeyResult: Equatable {
        case none
        case ask(Prompt)
        case run(String, HelperCommand)
    }

    /// Every command that deletes files needs a second key.
    static func handle(_ key: Character, prompt: Prompt?, status: HelperStatus) -> KeyResult {
        switch (prompt, key) {
        case (.clear, "b"): .run("Clearing builds", .clear(.builds))
        case (.clear, "c"): .run("Clearing caches", .clear(.caches))
        case (.clear, "t"): .run("Clearing tmp", .clear(.temp))
        case (.eject, "y"): .run("Ejecting", .eject(force: false))
        case (nil, "m") where !status.disk.isMounted: .run("Creating the disk", .createDisk)
        case (nil, "c") where status.disk.isMounted: .ask(.clear)
        case (nil, "e") where status.disk.isMounted: .ask(.eject)
        case (nil, "o") where status.disk.isMounted: .run("Opening Finder", .reveal(nil))
        default: .none
        }
    }

    private func footer(_ prompt: Prompt?, running: String?, problem: String?, status: HelperStatus) -> String {
        func keys(_ items: [(String, String)]) -> String {
            items.map { terminal.bold($0) + " " + terminal.dim($1) }.joined(separator: "   ")
        }
        if let running { return terminal.paint("● ", .warning) + running }
        let disk = status.disk
        switch prompt {
        case .clear:
            return "Delete everything in  " + keys([
                ("b", "builds \(ByteFormat.string(disk[.builds].bytes))"), ("c", "caches \(ByteFormat.string(disk[.caches].bytes))"),
                ("t", "tmp \(ByteFormat.string(disk[.temp].bytes))"), ("esc", "cancel"),
            ])
        case .eject:
            return (status.configuration.keepContents ? "Save the files and eject?  " : terminal.paint("Eject and delete every file?  ", .bad))
                + keys([("y", "eject"), ("esc", "cancel")])
        case nil:
            if let problem { return terminal.paint("! ", .bad) + problem }
            return keys((disk.isMounted ? [("c", "clear"), ("e", "eject"), ("o", "open")] : [("m", "mount")]) + [("q", "quit")])
        }
    }

    /// Redraws the overview on the alternate screen until the user presses q or Control-C.
    static func watch(helper: any HelperBackend, workspaces load: () async -> [Workspace]) async throws -> Never {
        var status = try await helper.status()
        var workspaces = await load()
        var history = [visibleUse(status.disk)]
        var prompt: Prompt?
        var connectionProblem: String?
        let job = Job()
        let screen = Screen()
        var lastFrame = ""
        for tick in 1... {
            for key in screen.takeKeys() {
                let state = job.state
                guard state.running == nil else { continue }
                job.clearProblem()
                let result = handle(key, prompt: prompt, status: status)
                prompt = nil
                switch result {
                case .none: break
                case .ask(let next): prompt = next
                case .run(let label, let command): job.start(label) { try await helper.run(command) }
                }
            }
            let terminal = Terminal.detect() ?? Terminal()
            let dashboard = Dashboard(terminal: terminal)
            let state = job.state
            let footer = dashboard.footer(prompt, running: state.running, problem: connectionProblem ?? state.problem, status: status)
            let frame = Screen.frame(dashboard.overview(status, workspaces: workspaces, history: history, isLive: true),
                                     footer: "  " + footer, rows: terminal.rows)
            if frame != lastFrame { screen.draw(frame) }
            lastFrame = frame

            try await Task.sleep(for: .milliseconds(100))
            guard tick.isMultiple(of: 10) else { continue }
            do {
                status = try await helper.status()
                connectionProblem = nil
            } catch {
                connectionProblem = error.localizedDescription
            }
            if tick.isMultiple(of: 50) { workspaces = await load() }
            history = (history + [visibleUse(status.disk)]).suffix(200)
        }
        fatalError("unreachable")
    }
}

/// One helper command that runs while the screen keeps its updates.
private final class Job: Sendable {
    struct State { var running: String?, problem: String? }
    private let storage = Mutex(State())
    var state: State { storage.withLock { $0 } }

    func clearProblem() { storage.withLock { $0.problem = nil } }

    func start(_ label: String, _ operation: @escaping @Sendable () async throws -> Void) {
        storage.withLock { $0 = State(running: label) }
        Task {
            var problem: String?
            do { try await operation() } catch { problem = error.localizedDescription }
            storage.withLock { $0 = State(problem: problem) }
        }
    }
}

/// Holds the alternate screen and unbuffered input. Every exit restores the terminal.
private final class Screen {
    private var sources: [any DispatchSourceProtocol] = []
    private let keys = Mutex<[Character]>([])

    func takeKeys() -> [Character] {
        keys.withLock { pending in
            defer { pending = [] }
            return pending
        }
    }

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
            source.setEventHandler { [weak self] in
                var bytes = [UInt8](repeating: 0, count: 64)
                let count = read(STDIN_FILENO, &bytes, bytes.count)
                if count <= 0 || bytes[0] == UInt8(ascii: "q") { leave() }
                // One key per read. An arrow key or a paste arrives as several bytes and counts as Escape.
                let key = count == 1 ? Character(Unicode.Scalar(bytes[0])) : "\u{1B}"
                self?.keys.withLock { $0.append(key) }
            }
            source.resume()
            sources.append(source)
        }
        Self.write("\u{1B}[?1049h\u{1B}[?25l")
    }

    static func frame(_ lines: [String], footer: String, rows: Int) -> String {
        (lines.prefix(max(1, rows - 1)) + [footer]).joined(separator: "\u{1B}[K\r\n")
    }

    func draw(_ frame: String) {
        Self.write("\u{1B}[H" + frame + "\u{1B}[K\u{1B}[J")
    }

    private static func write(_ text: String) {
        FileHandle.standardOutput.write(Data(text.utf8))
    }
}
