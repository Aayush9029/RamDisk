import Darwin
import Foundation
import Synchronization

struct ShellResult: Sendable {
    var status: Int32
    var output: String
    var error: String
    var timedOut: Bool = false
    var cancelled: Bool = false

    var succeeded: Bool { status == 0 && !timedOut && !cancelled }

    var message: String {
        if cancelled { return "The operation was cancelled." }
        if timedOut { return "The command timed out." }
        let text = error.isEmpty ? output : error
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

final class CancellationToken: Sendable {
    private struct State: Sendable {
        var isCancelled = false
        var handlers: [UUID: @Sendable () -> Void] = [:]
    }

    private let state = Mutex(State())

    var isCancelled: Bool {
        state.withLock { $0.isCancelled }
    }

    func cancel() {
        let handlers = state.withLock { state -> [@Sendable () -> Void] in
            guard !state.isCancelled else { return [] }
            state.isCancelled = true
            let pending = Array(state.handlers.values)
            state.handlers.removeAll()
            return pending
        }
        for handler in handlers { handler() }
    }

    @discardableResult
    func onCancel(_ handler: @escaping @Sendable () -> Void) -> UUID? {
        let id = UUID()
        let alreadyCancelled = state.withLock { state -> Bool in
            if state.isCancelled { return true }
            state.handlers[id] = handler
            return false
        }
        if alreadyCancelled {
            handler()
            return nil
        }
        return id
    }

    func removeHandler(_ id: UUID?) {
        guard let id else { return }
        _ = state.withLock { $0.handlers.removeValue(forKey: id) }
    }
}

enum Shell {
    static let defaultTimeout: TimeInterval = 60
    private static let maxCapturedBytes = 16 << 20

    @discardableResult
    static func run(
        _ path: String,
        _ arguments: [String],
        timeout: TimeInterval? = defaultTimeout,
        cancellation: CancellationToken? = nil
    ) -> ShellResult {
        if cancellation?.isCancelled == true {
            return ShellResult(status: -1, output: "", error: "", cancelled: true)
        }

        let devNull = liftFD(open("/dev/null", O_RDONLY | O_CLOEXEC))
        guard devNull >= 0 else {
            return ShellResult(status: -1, output: "", error: String(cString: strerror(errno)))
        }
        var outPair: [Int32] = [-1, -1]
        guard pipe(&outPair) == 0 else {
            let err = errno
            close(devNull)
            return ShellResult(status: -1, output: "", error: String(cString: strerror(err)))
        }
        let outRead = liftFD(outPair[0])
        let outWrite = liftFD(outPair[1])

        var errPair: [Int32] = [-1, -1]
        guard outRead >= 0, outWrite >= 0, pipe(&errPair) == 0 else {
            let err = errno
            close(devNull)
            if outRead >= 0 { close(outRead) }
            if outWrite >= 0 { close(outWrite) }
            return ShellResult(status: -1, output: "", error: String(cString: strerror(err)))
        }
        let errRead = liftFD(errPair[0])
        let errWrite = liftFD(errPair[1])
        guard errRead >= 0, errWrite >= 0 else {
            let err = errno
            close(devNull)
            close(outRead)
            close(outWrite)
            if errRead >= 0 { close(errRead) }
            if errWrite >= 0 { close(errWrite) }
            return ShellResult(status: -1, output: "", error: String(cString: strerror(err)))
        }

        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_adddup2(&actions, devNull, STDIN_FILENO)
        posix_spawn_file_actions_adddup2(&actions, outWrite, STDOUT_FILENO)
        posix_spawn_file_actions_adddup2(&actions, errWrite, STDERR_FILENO)

        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGDEF))
        posix_spawnattr_setpgroup(&attributes, 0)
        var defaultSignals = sigset_t()
        sigemptyset(&defaultSignals)
        sigaddset(&defaultSignals, SIGTERM)
        sigaddset(&defaultSignals, SIGINT)
        sigaddset(&defaultSignals, SIGPIPE)
        posix_spawnattr_setsigdefault(&attributes, &defaultSignals)

        let argv: [UnsafeMutablePointer<CChar>?] = ([path] + arguments).map { strdup($0) } + [nil]
        let environment = ProcessInfo.processInfo.environment.merging(["PATH": "/usr/bin:/bin:/usr/sbin:/sbin"]) { _, system in system }
        let envp: [UnsafeMutablePointer<CChar>?] = environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer {
            for pointer in argv { free(pointer) }
            for pointer in envp { free(pointer) }
        }

        var pid: pid_t = 0
        let spawnStatus = posix_spawn(&pid, path, &actions, &attributes, argv, envp)
        close(devNull)
        close(outWrite)
        close(errWrite)
        guard spawnStatus == 0 else {
            close(outRead)
            close(errRead)
            return ShellResult(status: -1, output: "", error: String(cString: strerror(spawnStatus)))
        }

        let outBox = Mutex(Data())
        let errBox = Mutex(Data())
        let drainGroup = DispatchGroup()
        let drainQueue = DispatchQueue.global(qos: .utility)

        drainGroup.enter()
        drainQueue.async {
            defer {
                close(outRead)
                drainGroup.leave()
            }
            drain(fd: outRead, into: outBox)
        }

        drainGroup.enter()
        drainQueue.async {
            defer {
                close(errRead)
                drainGroup.leave()
            }
            drain(fd: errRead, into: errBox)
        }

        struct ChildState: Sendable {
            var reaped = false
            var terminating = false
            var timedOut = false
            var cancelled = false
        }
        let childState = Mutex(ChildState())
        let childPID = pid

        let terminate: @Sendable (Bool) -> Void = { isTimeout in
            let shouldKill = childState.withLock { state -> Bool in
                if isTimeout { state.timedOut = true } else { state.cancelled = true }
                guard !state.reaped, !state.terminating else { return false }
                state.terminating = true
                // Signal while holding childState so childPID cannot be reaped and recycled first.
                _ = Darwin.kill(-childPID, SIGTERM)
                return true
            }
            guard shouldKill else { return }
            DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + .milliseconds(500)) {
                childState.withLock { state in
                    guard !state.reaped else { return }
                    _ = Darwin.kill(-childPID, SIGKILL)
                }
            }
        }

        let cancelID = cancellation?.onCancel { terminate(false) }
        var timer: DispatchSourceTimer?
        if let timeout {
            let source = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .userInitiated))
            let nanoseconds = Int(min(max(timeout, 0.001), 86_400) * 1_000_000_000)
            source.schedule(deadline: .now() + .nanoseconds(nanoseconds))
            source.setEventHandler { terminate(true) }
            source.resume()
            timer = source
        }

        var siginfo = siginfo_t()
        while waitid(P_PID, id_t(childPID), &siginfo, WEXITED | WNOWAIT) != 0 {
            if errno != EINTR { break }
        }

        childState.withLock { state in
            if state.timedOut || state.cancelled {
                _ = Darwin.kill(-childPID, SIGKILL)
            }
        }

        drainGroup.wait()
        timer?.cancel()
        cancellation?.removeHandler(cancelID)

        let (timedOut, cancelled) = childState.withLock { state -> (Bool, Bool) in
            state.reaped = true
            return (state.timedOut, state.cancelled)
        }

        var rawStatus: Int32 = 0
        while waitpid(childPID, &rawStatus, 0) < 0 {
            if errno != EINTR { break }
        }
        let exitCode: Int32 = (rawStatus & 0x7F) == 0 ? ((rawStatus >> 8) & 0xFF) : -1

        let output = outBox.withLock { String(decoding: $0, as: UTF8.self) }
        let error = errBox.withLock { String(decoding: $0, as: UTF8.self) }
        return ShellResult(status: exitCode, output: output, error: error, timedOut: timedOut, cancelled: cancelled)
    }

    private static func liftFD(_ fd: Int32) -> Int32 {
        guard fd >= 0 else { return -1 }
        if fd < 3 {
            let moved = fcntl(fd, F_DUPFD_CLOEXEC, 3)
            close(fd)
            return moved
        }
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        return fd
    }

    private static func drain(fd: Int32, into box: borrowing Mutex<Data>) {
        var buffer = [UInt8](repeating: 0, count: 64 << 10)
        while true {
            let count = buffer.withUnsafeMutableBytes { raw in
                Darwin.read(fd, raw.baseAddress, raw.count)
            }
            if count > 0 {
                box.withLock { data in
                    if data.count < maxCapturedBytes {
                        let remaining = maxCapturedBytes - data.count
                        data.append(contentsOf: buffer.prefix(min(count, remaining)))
                    }
                }
            } else if count == 0 {
                break
            } else if errno != EINTR {
                break
            }
        }
    }
}
