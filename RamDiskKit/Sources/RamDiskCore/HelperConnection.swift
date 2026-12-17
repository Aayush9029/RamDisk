import Foundation
import Synchronization

public enum HelperConnectionError: LocalizedError {
    case unreachable(String)
    case commandFailed(String)

    public var isUnreachable: Bool {
        if case .unreachable = self { return true }
        return false
    }

    public var errorDescription: String? {
        switch self {
        case .unreachable(let reason): "The RamDisk helper does not respond. \(reason)"
        case .commandFailed(let message): message
        }
    }
}

/// The XPC client that the app, the CLI, and the MCP server share.
public final class HelperConnection: @unchecked Sendable {
    public static let defaultStatusTimeout: TimeInterval = 5
    public static let defaultWorkspaceTimeout: TimeInterval = 5

    public static func defaultTimeout(for command: HelperCommand) -> TimeInterval {
        switch command {
        case .dismissError, .reveal, .setConfiguration, .setAgentConnected:
            15
        case .rescan, .mountAtLoginIfNeeded, .quit:
            30
        case .clear, .saveSnapshot, .eject, .createDisk, .reclaimMemory:
            150
        }
    }

    private let lock = NSLock()
    private var connection: NSXPCConnection?
    private let endpoint: NSXPCListenerEndpoint?

    public init() {
        self.endpoint = nil
    }

    package init(endpoint: NSXPCListenerEndpoint) {
        self.endpoint = endpoint
    }

    public func status() async throws -> HelperStatus {
        try await status(timeout: Self.defaultStatusTimeout)
    }

    public func status(timeout: TimeInterval) async throws -> HelperStatus {
        let data: Data = try await send(timeout: timeout) { proxy, finish in
            proxy.status { finish(.success($0)) }
        }
        return try JSONDecoder().decode(HelperStatusReply.self, from: data).status
    }

    public func run(_ command: HelperCommand) async throws {
        try await run(command, timeout: Self.defaultTimeout(for: command))
    }

    public func run(_ command: HelperCommand, timeout: TimeInterval) async throws {
        let payload = try JSONEncoder().encode(command)
        let failure: String? = try await send(timeout: timeout) { proxy, finish in
            proxy.run(payload) { finish(.success($0)) }
        }
        if let failure {
            throw HelperConnectionError.commandFailed(failure)
        }
    }

    public func workspace(_ request: WorkspaceRequest) async throws -> String {
        try await workspace(request, timeout: Self.defaultWorkspaceTimeout)
    }

    public func workspace(_ request: WorkspaceRequest, timeout: TimeInterval) async throws -> String {
        let payload = try JSONEncoder().encode(request)
        return try await send(timeout: timeout) { proxy, finish in
            proxy.workspace(payload) { value, error in
                if let value {
                    finish(.success(value))
                } else {
                    finish(.failure(HelperConnectionError.commandFailed(error ?? "Workspace unavailable.")))
                }
            }
        }
    }

    public func invalidate() {
        let existing = lock.withLock {
            defer { connection = nil }
            return connection
        }
        existing?.invalidate()
    }

    private func invalidate(_ target: NSXPCConnection) {
        let shouldInvalidate = lock.withLock {
            guard connection === target else { return false }
            connection = nil
            return true
        }
        if shouldInvalidate {
            target.invalidate()
        }
    }

    private func send<Value: Sendable>(
        timeout: TimeInterval,
        _ body: @escaping @Sendable (HelperXPCProtocol, @escaping @Sendable (Result<Value, Error>) -> Void) -> Void
    ) async throws -> Value {
        let holder = Mutex<PendingCall<Value>?>(nil)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let pending = PendingCall(continuation)
                let alreadyCancelled = holder.withLock { slot -> Bool in
                    if Task.isCancelled { return true }
                    slot = pending
                    return false
                }
                if alreadyCancelled {
                    pending.finish(.failure(CancellationError()))
                    return
                }

                let connection = activeConnection()
                let timer = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .userInitiated))
                let nanoseconds = Int(min(max(timeout, 0.001), 86_400) * 1_000_000_000)
                timer.schedule(deadline: .now() + .nanoseconds(nanoseconds))
                timer.setEventHandler { [weak self, weak connection] in
                    if let connection { self?.invalidate(connection) }
                    pending.finish(.failure(HelperConnectionError.unreachable("Timed out after \(Int(ceil(timeout)))s.")))
                }
                pending.attachTimer(timer)

                let proxy = connection.remoteObjectProxyWithErrorHandler { [weak self, weak connection] error in
                    if let connection { self?.invalidate(connection) }
                    pending.finish(.failure(HelperConnectionError.unreachable(error.localizedDescription)))
                }
                guard let helper = proxy as? HelperXPCProtocol else {
                    pending.finish(.failure(HelperConnectionError.unreachable("The helper interface is not available.")))
                    return
                }
                body(helper) { pending.finish($0) }
            }
        } onCancel: {
            let pending = holder.withLock { $0 }
            pending?.finish(.failure(CancellationError()))
        }
    }

    private func activeConnection() -> NSXPCConnection {
        lock.withLock {
            if let connection { return connection }
            let new = endpoint.map { NSXPCConnection(listenerEndpoint: $0) }
                ?? NSXPCConnection(machServiceName: RamDiskConstants.machService, options: [])
            new.remoteObjectInterface = NSXPCInterface(with: HelperXPCProtocol.self)
            new.invalidationHandler = { [weak self, weak new] in
                guard let self, let new else { return }
                self.lock.withLock {
                    if self.connection === new { self.connection = nil }
                }
            }
            new.resume()
            connection = new
            return new
        }
    }
}

private final class PendingCall<Value: Sendable>: @unchecked Sendable {
    private struct State {
        var continuation: CheckedContinuation<Value, Error>?
        var timer: DispatchSourceTimer?
    }

    private let state: Mutex<State>

    init(_ continuation: CheckedContinuation<Value, Error>) {
        state = Mutex(State(continuation: continuation, timer: nil))
    }

    func attachTimer(_ timer: DispatchSourceTimer) {
        let shouldCancel = state.withLock { state -> Bool in
            guard state.continuation != nil else { return true }
            state.timer = timer
            return false
        }
        if shouldCancel {
            timer.cancel()
        } else {
            timer.resume()
        }
    }

    func finish(_ result: Result<Value, Error>) {
        let (continuation, timer) = state.withLock { state -> (CheckedContinuation<Value, Error>?, DispatchSourceTimer?) in
            defer {
                state.continuation = nil
                state.timer = nil
            }
            return (state.continuation, state.timer)
        }
        timer?.cancel()
        continuation?.resume(with: result)
    }
}
