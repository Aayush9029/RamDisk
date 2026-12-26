import Foundation
import RamDiskCore
import Synchronization

/// Holds the last published status. XPC status calls read it without a wait for the actor, so the UI stays live during a long operation.
final class StatusBox: @unchecked Sendable {
    private let lock = NSLock()
    private var status = HelperStatus()
    private var lastPoll = Date.distantPast
    private var cancelRequested = false

    func set(_ new: HelperStatus) { lock.withLock { status = new } }

    func read() -> HelperStatus {
        lock.withLock {
            lastPoll = Date()
            return status
        }
    }

    var secondsSincePoll: TimeInterval { lock.withLock { Date().timeIntervalSince(lastPoll) } }

    var isCancelRequested: Bool {
        get { lock.withLock { cancelRequested } }
        set { lock.withLock { cancelRequested = newValue } }
    }
}

public actor HelperCore {
    private enum SnapshotOutcome: Sendable {
        case succeeded, cancelled, filesChanged
        case timedOut(String)
        case failed(String)
    }

    nonisolated let box = StatusBox()
    private var status = HelperStatus()
    private let home: URL
    private let support: URL
    private let binaryPath: String
    private let rsyncPath: String
    private let snapshotSyncTimeout: TimeInterval
    private let snapshotVerifyTimeout: TimeInterval
    private let diskLookup: @Sendable (String) -> MountedDisk?
    private let backingProcessLookup: @Sendable (String) -> pid_t?
    private let integrations: AgentIntegrations
    private var agentChangeDates: [URL: Date]?
    private var workspaces: WorkspaceAllocator
    private var taskLogs: TaskLogCache
    private let ejectGuard = EjectGuard()
    private var taskLogSources: Set<UsageCategory> = []
    private var activeName: String?
    private var backingProcess: pid_t?
    private var lastScan = Date.distantPast
    private var usedAtLastScan: UInt64 = 0
    private var lastMaintenance = Date.distantPast
    private var lastRightSize = Date.distantPast
    private var summary = WorkspaceSummary()
    private let events: EventLog
    private var lastSnapshot = Date()
    private var restoreIncomplete = false
    private var temporaryRoot: String?
    private var ticks = 0
    private var hasConfiguration = false
    private let snapshotCancel = Mutex<CancellationToken?>(nil)
    private var activeSnapshot: (id: UUID, task: Task<SnapshotOutcome, Never>)?
    private var commandInFlight = false
    private var commandWaiters: [CheckedContinuation<Void, Never>] = []
    private var tickTask: Task<Void, Never>?

    public init(binaryPath: String) {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let support = home.appendingPathComponent("Library/Application Support/\(RamDiskConstants.supportFolderName)")
        self.init(binaryPath: binaryPath, home: home, support: support)
    }

    init(
        binaryPath: String,
        home: URL,
        support: URL,
        rsyncPath: String = "/usr/bin/rsync",
        snapshotSyncTimeout: TimeInterval = Snapshot.defaultTimeout,
        snapshotVerifyTimeout: TimeInterval = Snapshot.matchTimeout,
        diskLookup: @escaping @Sendable (String) -> MountedDisk? = { DiskManager.mounted(name: $0) },
        backingProcessLookup: @escaping @Sendable (String) -> pid_t? = { DiskManager.backingProcess(mountPath: $0) }
    ) {
        self.home = home
        self.support = support
        self.binaryPath = binaryPath
        self.rsyncPath = rsyncPath
        self.snapshotSyncTimeout = snapshotSyncTimeout
        self.snapshotVerifyTimeout = snapshotVerifyTimeout
        self.diskLookup = diskLookup
        self.backingProcessLookup = backingProcessLookup
        workspaces = WorkspaceAllocator(support: support)
        events = EventLog(support: support)
        taskLogs = TaskLogCache(home: home, support: support)
        integrations = AgentIntegrations(home: home, command: support.appendingPathComponent("bin/ramdisk").path)
    }

    public nonisolated func cancelActiveSnapshot() {
        let token = snapshotCancel.withLock { $0 }
        token?.cancel()
    }

    // MARK: - Lifecycle

    public func start() {
        try? PrivateDirectory.ensure(support.path)
        if PrivateDirectory.isDirectory(support.path) { chmod(support.path, 0o700) }
        linkBinary()
        hasConfiguration = loadConfiguration()
        status.helperBuild = RamDiskConstants.buildStamp(ofExecutableAt: binaryPath)
        status.helperPath = binaryPath
        if let name = try? String(contentsOf: mountedNameURL, encoding: .utf8), diskLookup(name) != nil {
            activeName = name
        }
        refreshAgents()
        refresh()
        do {
            try taskLogs.recover(root: status.disk.mountPath)
        } catch {
            status.lastError = error.localizedDescription
        }
        publish()

        tickTask?.cancel()
        tickTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled, let self else { return }
                await self.tick()
            }
        }
    }

    public func shutdown() async {
        tickTask?.cancel()
        tickTask = nil
        await cancelAndWaitForSnapshot()
        if status.disk.mountPath != nil {
            _ = await drainTaskLogs()
        }
        if status.configuration.keepContents, status.disk.isMounted {
            _ = await saveSnapshot(ignoreFilesChanged: true, timeout: 10)
        }
    }

    private func tick() {
        ticks += 1
        if isTransitioningDisk { return }
        refresh()
        if ticks % 5 == 0 { refreshAgents() }
        if status.disk.isMounted, !restoreIncomplete, !commandInFlight {
            let isWatched = box.secondsSincePoll < 6
            let age = Date().timeIntervalSince(lastScan)
            // A large change since the last scan would show as system space, so a watched disk scans again soon.
            let drift = status.disk.used > usedAtLastScan ? status.disk.used - usedAtLastScan : usedAtLastScan - status.disk.used
            if (isWatched && (age > 12 || (age > 2 && drift > 16 << 20))) || age > 300 {
                scan(isVisible: false)
            }
            runMaintenance()
        }
        publish()
    }

    private func refreshAgents() {
        let dates = integrations.changeDates
        guard dates != agentChangeDates else { return }
        agentChangeDates = dates
        status.agents = integrations.statuses()
        taskLogSources = integrations.taskLogSources
    }

    private func runMaintenance() {
        let now = Date()
        if let root = status.disk.mountPath, !taskLogSources.isEmpty || taskLogs.count > 0 {
            let memory = status.memory
            let shouldSpill = memory.pressure != .normal || memory.total - memory.used < min(2 << 30, memory.total / 12)
                || status.disk.free < status.disk.capacity / 5
            do {
                try taskLogs.update(root: root, sources: taskLogSources, budget: workspaceBudget(), shouldSpill: shouldSpill)
            } catch {
                status.lastError = error.localizedDescription
            }
        }
        if now.timeIntervalSince(lastRightSize) > 60 {
            lastRightSize = now
            workspaces.rightSize(now: now)
            summarizeWorkspaces()
        }
        if now.timeIntervalSince(lastMaintenance) > 600 {
            lastMaintenance = now
            removeIdleWorkspaces(now: now)
        }
        if status.configuration.keepContents, activeSnapshot == nil, !commandInFlight, now.timeIntervalSince(lastSnapshot) > 600 {
            startBackgroundSnapshot(now: now)
        }
    }

    // MARK: - Commands

    func workspace(_ request: WorkspaceRequest) throws -> String {
        if !isTransitioningDisk {
            refresh()
        }
        defer {
            summarizeWorkspaces()
            publish()
        }
        let disk = (restoreIncomplete || isTransitioningDisk) ? DiskState() : status.disk
        var removed: [String: Any]?
        if case .remove(let path) = request, let root = workspaces.root(of: path, disk: disk) {
            removed = Self.fields(Workspaces.list(root: root, onRAM: root == disk.mountPath).first { $0.path == path })
        }
        let budget = workspaces.budget(disk: disk, memory: status.memory, additionalReservation: taskReservation)
        let result = try workspaces.perform(request, disk: disk, memory: status.memory, additionalReservation: taskReservation)
        switch request {
        case let .create(owner, _, expectedBytes, session, thread):
            if let session = session.flatMap(WorkspaceSession.init(pid:)) { Workspaces.mark(result, session: session) }
            if let thread { Workspaces.mark(result, thread: thread) }
            let onRAM = disk.mountPath.map { result.hasPrefix($0 + "/") } ?? false
            var fields: [String: Any] = [
                "owner": owner, "name": URL(fileURLWithPath: result).lastPathComponent, "onRAM": onRAM,
                "expectedBytes": expectedBytes ?? WorkspaceAllocator.defaultRequest,
            ]
            if !onRAM { fields["reason"] = WorkspaceAllocator.fallbackReason(disk: disk, memory: status.memory, budget: budget) }
            events.record("create", fields)
        case .remove:
            if let removed { events.record("remove", removed) }
        case .list:
            break
        }
        return result
    }

    private static func fields(_ workspace: Workspace?) -> [String: Any]? {
        guard let workspace else { return nil }
        var fields: [String: Any] = [
            "owner": workspace.owner, "name": workspace.name, "onRAM": workspace.onRAM ?? false, "bytes": workspace.bytes ?? 0,
        ]
        if let expected = workspace.expectedBytes { fields["expectedBytes"] = expected }
        return fields
    }

    private var workspaceRoots: [(path: String, onRAM: Bool)] {
        var roots = [(path: workspaces.overflow, onRAM: false)]
        if !restoreIncomplete, !isTransitioningDisk, let root = status.disk.mountPath { roots.append((path: root, onRAM: true)) }
        return roots
    }

    private func removeIdleWorkspaces(now: Date) {
        let hours = status.configuration.workspaceRetentionHours
        guard hours > 0 else { return }
        let threads = T3Threads.database(home: home)
        for root in workspaceRoots {
            let idle = Workspaces.removeIdle(root: root.path, retentionHours: hours, now: now).map { ("removeIdle", $0) }
            let deleted = Workspaces.removeDeletedThreads(root: root.path, database: threads, now: now).map { ("removeThreadDeleted", $0) }
            for (event, workspace) in idle + deleted {
                var fields = Self.fields(workspace) ?? [:]
                fields["onRAM"] = root.onRAM
                fields["idleSeconds"] = Int(now.timeIntervalSince(workspace.modified))
                fields["sessionEnded"] = workspace.sessionEnded ?? false
                events.record(event, fields)
                summary.removedIdle += 1
            }
        }
        summarizeWorkspaces()
    }

    private func summarizeWorkspaces() {
        summary.onRAM = 0
        summary.onDisk = 0
        summary.diskBytes = 0
        for root in workspaceRoots {
            let items = UsageScanner.items(root: root.path).filter { Workspaces.isWorkspace(root: root.path, path: $0.url.path) }
            if root.onRAM {
                summary.onRAM = items.count
            } else {
                summary.onDisk = items.count
                summary.diskBytes = items.reduce(0) { $0 + (UsageScanner.size(of: $1.url) ?? 0) }
            }
        }
    }

    private var isTransitioningDisk: Bool {
        switch status.activity {
        case .creating, .ejecting, .restoringSnapshot: true
        default: false
        }
    }

    private func beginCommand() async {
        if commandInFlight {
            await withCheckedContinuation { continuation in
                commandWaiters.append(continuation)
            }
            return
        }
        commandInFlight = true
    }

    private func endCommand() {
        if commandWaiters.isEmpty {
            commandInFlight = false
        } else {
            commandWaiters.removeFirst().resume()
        }
    }

    func handle(_ command: HelperCommand) async -> String? {
        if case .dismissError = command {
            status.lastError = nil
            publish()
            return nil
        }
        await beginCommand()
        defer { endCommand() }
        box.isCancelRequested = false
        refresh()
        defer {
            status.activity = .idle
            publish()
        }
        switch command {
        case .createDisk:
            status.lastError = nil
            return await createDisk()
        case .mountAtLoginIfNeeded:
            // The app sends this at launch. A helper that launchd starts for the CLI or an agent does not mount the disk.
            guard hasConfiguration, status.configuration.mountAtLogin, !status.disk.isMounted, isFirstStartSinceBoot() else {
                return nil
            }
            status.lastError = await createDisk()
            return nil
        case .eject(let force):
            return await eject(force: force)
        case .setConfiguration(let configuration):
            return setConfiguration(configuration)
        case .rescan:
            scan(isVisible: true)
            return nil
        case .clear(let category):
            await cancelAndWaitForSnapshot()
            return clear(category)
        case .setAgentConnected(let kind, let connected):
            defer { refreshAgents() }
            do {
                try integrations.setConnected(kind, connected)
                return nil
            } catch {
                return error.localizedDescription
            }
        case .reveal(let category):
            if category == .temp, !isTransitioningDisk, !restoreIncomplete, temporaryRoot != nil {
                Shell.run("/usr/bin/open", [TemporaryFolder(support: support).link.path])
                return nil
            }
            guard let root = status.disk.mountPath else { return DiskError.notMounted.localizedDescription }
            let path = category?.relativePath.map { root + "/" + $0 } ?? root
            Shell.run("/usr/bin/open", [path])
            return nil
        case .saveSnapshot:
            await cancelAndWaitForSnapshot()
            guard let root = status.disk.mountPath else { return DiskError.notMounted.localizedDescription }
            do {
                let logs = taskLogs
                try await Self.runBlocking { try logs.saveAll(root: root) }
            } catch {
                return error.localizedDescription
            }
            return await saveSnapshot()
        case .reclaimMemory:
            return await reclaimMemory()
        case .dismissError:
            status.lastError = nil
            return nil
        case .quit:
            // launchd starts the new build at the next XPC call. The RAM disk stays mounted,
            // so a job that writes during the copy does not block an update.
            await cancelAndWaitForSnapshot()
            var failure = await drainTaskLogs()
            if failure == nil, status.configuration.keepContents, status.disk.isMounted,
               let saveFailure = await saveSnapshot(ignoreFilesChanged: true, timeout: 15) {
                failure = saveFailure
            }
            if let failure {
                events.record("quitBlocked", ["reason": failure])
                return failure
            }
            Task {
                try? await Task.sleep(for: .milliseconds(100))
                exit(0)
            }
            return nil
        }
    }

    private var snapshot: Snapshot {
        Snapshot(
            url: support.appendingPathComponent("Snapshot"),
            rsyncPath: rsyncPath,
            syncTimeout: snapshotSyncTimeout,
            verifyTimeout: snapshotVerifyTimeout
        )
    }

    private var reclaimCopy: Snapshot {
        Snapshot(
            url: support.appendingPathComponent("Reclaim"),
            rsyncPath: rsyncPath,
            syncTimeout: snapshotSyncTimeout,
            verifyTimeout: snapshotVerifyTimeout
        )
    }

    private var mountedNameURL: URL { support.appendingPathComponent("MountedName") }

    private func createDisk() async -> String? {
        guard !status.disk.isMounted else { return restoreIncomplete ? "The restore is incomplete." : nil }
        let configuration = status.configuration
        status.activity = .creating
        publish()
        do {
            try saveConfiguration(configuration)
            let disk = try await Self.runBlocking {
                try DiskManager.create(name: configuration.volumeName, sizeBytes: configuration.sizeBytes)
            }
            activeName = configuration.volumeName
            let recovery = reclaimCopy.exists ? reclaimCopy : snapshot
            let restore = recovery.exists && (recovery.url == reclaimCopy.url || configuration.keepContents)
            do {
                try configuration.volumeName.write(to: mountedNameURL, atomically: true, encoding: .utf8)
                if restore {
                    status.activity = .restoringSnapshot
                    publish()
                    try await Self.runBlocking {
                        try recovery.restore(to: disk.path)
                        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: disk.path)
                    }
                }
                // An older backup can predate some of the current agent folders.
                DiskManager.createFolders(root: disk.path)
                try FileManager.default.removeItem(atPath: disk.path + "/" + DiskManager.restoringName)
            } catch {
                _ = try? await Self.runBlocking { try DiskManager.eject(name: configuration.volumeName, force: false) }
                refresh()
                return error.localizedDescription + (restore ? " The original copy is at \(recovery.url.path)." : "")
            }
            if restore, recovery.url == reclaimCopy.url {
                try FileManager.default.removeItem(at: recovery.url)
            }
            refresh()
            scan(isVisible: false)
            return nil
        } catch {
            refresh()
            return error.localizedDescription
        }
    }

    private func eject(force: Bool, reclaim: Bool = false) async -> String? {
        await cancelAndWaitForSnapshot()
        guard let name = activeName else { return DiskError.notMounted.localizedDescription }
        if restoreIncomplete && reclaim { return "Finish restoring the backup before reclaiming memory." }
        if let failure = await drainTaskLogs() { return failure }
        let needsCopy = !restoreIncomplete && (status.configuration.keepContents || reclaim)
        let temporaryCopy = reclaim && !status.configuration.keepContents
        if temporaryCopy && reclaimCopy.exists {
            return "A previous recovery copy is at \(reclaimCopy.url.path)."
        }
        let destination = temporaryCopy ? reclaimCopy : snapshot
        if needsCopy, let failure = await saveSnapshot(to: destination, ignoreFilesChanged: true) {
            return failure
        }
        status.activity = .ejecting
        publish()
        let currentDevice = status.disk.device
        let currentMountPath = status.disk.mountPath
        do {
            try await Self.runBlocking {
                var frozen: RAMVolume?
                do {
                    if needsCopy, let root = currentMountPath {
                        guard let volume = try RAMVolume.all(root: root).first(where: { $0.device == currentDevice }) else {
                            throw DiskError.notMounted
                        }
                        try volume.finishSaving(root: root, snapshot: destination)
                        frozen = volume
                    }
                    try DiskManager.eject(name: name, force: force && !needsCopy)
                } catch {
                    if let frozen, let root = currentMountPath { try? frozen.makeWritable(root: root) }
                    throw error
                }
            }
            try? FileManager.default.removeItem(at: mountedNameURL)
            activeName = nil
            backingProcess = nil
            refresh()
            return nil
        } catch {
            if temporaryCopy, diskLookup(name) != nil {
                try? FileManager.default.removeItem(at: reclaimCopy.url)
            }
            refresh()
            return error.localizedDescription
        }
    }

    private func reclaimMemory() async -> String? {
        if let failure = await eject(force: false, reclaim: true) { return failure }
        return await createDisk()
    }

    private func drainTaskLogs() async -> String? {
        guard let root = status.disk.mountPath else { return nil }
        let current = taskLogs
        let (updated, devices, failure) = await Self.runBlockingUnchecked {
            var copy = current
            do {
                try copy.drain(root: root)
                return (copy, try RAMVolume.mountedDevices(root: root), nil as Error?)
            } catch {
                return (copy, [:], error)
            }
        }
        taskLogs = updated
        if let failure { return failure.localizedDescription }
        guard devices.count == 1, devices[root] == status.disk.device else {
            return "Another volume on the RAM disk is still mounted."
        }
        return nil
    }

    private func setConfiguration(_ new: DiskConfiguration) -> String? {
        var configuration = new
        configuration.volumeName = DiskConfiguration.sanitizedName(new.volumeName)
        configuration.sizeBytes = DiskConfiguration.clampedSize(new.sizeBytes)
        configuration.diskAlertPercent = min(max(new.diskAlertPercent, 0), 99)
        configuration.workspaceRetentionHours = max(new.workspaceRetentionHours, 0)
        do {
            try saveConfiguration(configuration)
            status.configuration = configuration
            status.hasSnapshot = snapshot.exists
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    private func clear(_ category: UsageCategory) -> String? {
        guard !restoreIncomplete, category.isClearable, let root = status.disk.mountPath else {
            return DiskError.notMounted.localizedDescription
        }
        let usedBefore = status.disk.used
        var failures = 0
        for item in UsageScanner.items(root: root) where item.category == category {
            status.activity = .clearing(category: category, path: item.url.path)
            publish()
            let size = UsageScanner.size(of: item.url) ?? 0
            do {
                try FileManager.default.removeItem(at: item.url)
                var usage = status.disk[category]
                usage.bytes -= min(size, usage.bytes)
                usage.itemCount = max(0, usage.itemCount - 1)
                status.disk[category] = usage
                status.disk.used -= min(size, status.disk.used)
                publish()
            } catch {
                failures += 1
            }
        }
        DiskManager.createFolders(root: root)
        refresh()
        scan(isVisible: false)
        let freed = usedBefore > status.disk.used ? usedBefore - status.disk.used : 0
        status.lastFreed = FreedSpace(bytes: freed, date: Date())
        return failures == 0 ? nil : "\(failures) items are in use and stay on the disk."
    }

    // MARK: - Disk state

    private func refresh() {
        status.memory = MemoryMonitor.read()
        status.hasSnapshot = snapshot.exists
        let name = activeName ?? status.configuration.volumeName
        let mounted = diskLookup(name)
        if let mounted, backingProcess == nil || status.disk.device != mounted.device {
            backingProcess = backingProcessLookup(mounted.path)
        }
        guard let disk = mounted, backingProcess != nil else {
            restoreIncomplete = false
            activeName = nil
            backingProcess = nil
            status.disk = DiskState()
            lastScan = .distantPast
            return
        }
        activeName = name
        restoreIncomplete = FileManager.default.fileExists(atPath: disk.path + "/" + DiskManager.restoringName)
        status.disk.memoryHeld = backingProcess.flatMap(DiskManager.memoryFootprint) ?? disk.used
        status.disk.isMounted = true
        status.disk.mountPath = disk.path
        status.disk.device = disk.device
        status.disk.capacity = disk.capacity
        status.disk.used = disk.used
        applySystemUsage()
    }

    private func scan(isVisible: Bool) {
        guard let root = status.disk.mountPath else { return }
        var lastUpdate = Date.distantPast
        let result = UsageScanner.scan(
            root: root,
            progress: { path in
                guard isVisible, Date().timeIntervalSince(lastUpdate) > 0.05 else { return }
                lastUpdate = Date()
                status.activity = .scanning(path: path)
                publish()
            },
            isCancelled: { box.isCancelRequested }
        )
        guard let result else { return }
        status.disk.categories = result
        for (category, path) in taskLogs.paths {
            status.disk[category].bytes += UsageScanner.size(of: URL(fileURLWithPath: path)) ?? 0
            status.disk[category].itemCount += 1
        }
        applySystemUsage()
        lastScan = Date()
        usedAtLastScan = status.disk.used
    }

    /// APFS keeps space for its own structures. That space is the part of `used` that no folder explains.
    private func applySystemUsage() {
        let counted = status.disk.categories.filter { $0.category != .system }.reduce(UInt64(0)) { $0 + $1.bytes }
        status.disk[.system] = CategoryUsage(
            category: .system,
            bytes: status.disk.used > counted ? status.disk.used - counted : 0
        )
    }

    private var taskReservation: UInt64 { UInt64(taskLogs.count) * WorkspaceAllocator.defaultRequest }

    private func workspaceBudget() -> UInt64 {
        guard !restoreIncomplete, !status.activity.isBusy else { return 0 }
        return workspaces.budget(disk: status.disk, memory: status.memory, additionalReservation: taskReservation)
    }

    private func publish() {
        if !isTransitioningDisk, !restoreIncomplete {
            let saved = status.configuration.keepContents && status.hasSnapshot ? snapshot.url.path : nil
            let root = status.disk.mountPath ?? saved
            if root != temporaryRoot || (root == nil && ticks == 0) {
                do {
                    try TemporaryFolder(support: support).redirect(to: root)
                    temporaryRoot = root
                } catch {
                    status.lastError = error.localizedDescription
                }
            }
        }
        var protected = taskLogs.protectedDevices
        if status.activity != .ejecting, status.configuration.keepContents || !protected.isEmpty,
           let device = status.disk.device, let path = status.disk.mountPath {
            protected[device] = path
        }
        ejectGuard.protect(protected)
        status.workspaceBudget = workspaceBudget()
        status.taskLogRoutingEnabled = !taskLogSources.isEmpty
        status.taskLogSources = taskLogSources.map(\.rawValue).sorted()
        status.taskLogVolumes = taskLogs.count
        status.workspaces = summary
        box.set(status)
    }

    // MARK: - Snapshot

    @discardableResult
    func startBackgroundSnapshot(now: Date = Date()) -> Bool {
        guard activeSnapshot == nil,
              let root = status.disk.mountPath, let name = activeName,
              diskLookup(name)?.device == status.disk.device,
              !restoreIncomplete else { return false }
        lastSnapshot = now
        let target = snapshot
        let token = CancellationToken()
        let id = UUID()
        snapshotCancel.withLock { $0 = token }
        let task = Task<SnapshotOutcome, Never> { [weak self] in
            let outcome = await Self.runSnapshot(target, from: root, cancellation: token)
            await self?.finishBackgroundSnapshot(id: id, outcome: outcome, token: token)
            return outcome
        }
        activeSnapshot = (id, task)
        return true
    }

    private func finishBackgroundSnapshot(id: UUID, outcome: SnapshotOutcome, token: CancellationToken) {
        snapshotCancel.withLock { current in
            if current === token { current = nil }
        }
        if activeSnapshot?.id == id {
            activeSnapshot = nil
        }
        status.hasSnapshot = snapshot.exists
        lastSnapshot = Date()
        switch outcome {
        case .succeeded, .cancelled, .filesChanged:
            break
        case .timedOut(let message):
            events.record("snapshotTimeout", ["reason": message])
            status.lastError = message
        case .failed(let message):
            events.record("snapshotFailed", ["reason": message])
            status.lastError = message
        }
        publish()
    }

    func waitForActiveSnapshot() async {
        while let active = activeSnapshot {
            _ = await active.task.value
        }
    }

    private func cancelAndWaitForSnapshot() async {
        while let active = activeSnapshot {
            cancelActiveSnapshot()
            _ = await active.task.value
            if activeSnapshot?.id == active.id {
                activeSnapshot = nil
            }
        }
    }

    @discardableResult
    private func saveSnapshot(
        to destination: Snapshot? = nil,
        ignoreFilesChanged: Bool = false,
        timeout: TimeInterval? = nil
    ) async -> String? {
        await cancelAndWaitForSnapshot()
        guard let root = status.disk.mountPath, let name = activeName,
              diskLookup(name)?.device == status.disk.device else { return DiskError.notMounted.localizedDescription }
        guard !restoreIncomplete else { return "The restore is incomplete. The saved copy is unchanged." }
        var target = destination ?? snapshot
        if let timeout {
            target.syncTimeout = timeout
            target.verifyTimeout = timeout
        }
        let previous = status.activity
        status.activity = .savingSnapshot
        publish()
        let token = CancellationToken()
        let id = UUID()
        snapshotCancel.withLock { $0 = token }
        let task = Task<SnapshotOutcome, Never> {
            await Self.runSnapshot(target, from: root, cancellation: token)
        }
        activeSnapshot = (id, task)
        let outcome = await task.value
        snapshotCancel.withLock { current in
            if current === token { current = nil }
        }
        if activeSnapshot?.id == id {
            activeSnapshot = nil
        }
        status.activity = previous
        status.hasSnapshot = snapshot.exists
        lastSnapshot = Date()
        publish()
        switch outcome {
        case .succeeded:
            return nil
        case .filesChanged:
            return ignoreFilesChanged ? nil : Snapshot.FilesChanged().localizedDescription
        case .cancelled:
            return Snapshot.Cancelled().localizedDescription
        case .timedOut(let message), .failed(let message):
            return message
        }
    }

    private nonisolated static func runBlocking<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                do {
                    continuation.resume(returning: try work())
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    private nonisolated static func runBlockingUnchecked<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                continuation.resume(returning: work())
            }
        }
    }

    private nonisolated static func runSnapshot(_ snapshot: Snapshot, from root: String, cancellation: CancellationToken) async -> SnapshotOutcome {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                do {
                    try snapshot.save(from: root, cancellation: cancellation)
                    continuation.resume(returning: .succeeded)
                } catch is Snapshot.Cancelled {
                    continuation.resume(returning: .cancelled)
                } catch is Snapshot.FilesChanged {
                    continuation.resume(returning: .filesChanged)
                } catch let error as Snapshot.TimedOut {
                    continuation.resume(returning: .timedOut(error.localizedDescription))
                } catch {
                    continuation.resume(returning: .failed(error.localizedDescription))
                }
            }
        }
    }

    // MARK: - Files

    private var configurationURL: URL { support.appendingPathComponent("config.json") }

    private func loadConfiguration() -> Bool {
        guard let data = try? Data(contentsOf: configurationURL),
              let configuration = try? JSONDecoder().decode(DiskConfiguration.self, from: data)
        else { return false }
        status.configuration = configuration
        return true
    }

    private func saveConfiguration(_ configuration: DiskConfiguration) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(configuration).write(to: configurationURL, options: .atomic)
        hasConfiguration = true
    }

    /// The helper also starts again after an app update. Only the first start after a boot mounts the disk, so a disk that the user ejected stays ejected.
    private func isFirstStartSinceBoot() -> Bool {
        var bootTime = timeval()
        var size = MemoryLayout<timeval>.size
        guard sysctlbyname("kern.boottime", &bootTime, &size, nil, 0) == 0 else { return true }
        let stamp = String(bootTime.tv_sec)
        let file = support.appendingPathComponent("boot")
        if (try? String(contentsOf: file, encoding: .utf8)) == stamp { return false }
        try? stamp.write(to: file, atomically: true, encoding: .utf8)
        return true
    }

    /// Agent configurations point at this link, so they stay valid when the app moves.
    private func linkBinary() {
        let link = support.appendingPathComponent("bin/ramdisk")
        try? FileManager.default.createDirectory(at: link.deletingLastPathComponent(), withIntermediateDirectories: true)
        if (try? FileManager.default.destinationOfSymbolicLink(atPath: link.path)) == binaryPath { return }
        try? FileManager.default.removeItem(at: link)
        try? FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: binaryPath)
    }
}
