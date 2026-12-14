import Foundation
import TetherKitNextIPC

/// The client that communicates with the helper daemon.
///
/// Wraps reply-block based XPC in async/await. One place needs care: NSXPCConnection's error-handling block
/// and the method's reply block may both be called (for example the request was sent and the connection then
/// drops), and a CheckedContinuation resumed twice crashes. Every call is therefore wrapped in a
/// ContinuationGuard so it is fulfilled only once.
/// `@unchecked Sendable`: the cached connection is guarded by `connectionLock` and everything else is
/// immutable. AppModel (main actor) awaits these calls while XPC replies arrive on XPC's own queues.
final class HelperClient: @unchecked Sendable {
    enum Failure: LocalizedError {
        /// Cannot connect; the most common reason is that the helper is not registered yet.
        case unreachable(String)
        /// The helper explicitly returned an error.
        case helper(String)
        /// The helper's authorization verification did not pass, most likely because the credential expired and showing
        /// the dialog again is enough.
        case authorizationRejected(String)
        /// The reply cannot be decoded (the versions on the two ends are inconsistent).
        case malformedResponse

        var errorDescription: String? {
            switch self {
            case .unreachable(let detail):
                return L(.helperConnectFailed, detail)
            case .helper(let message), .authorizationRejected(let message):
                return message
            case .malformedResponse:
                return L(.helperReplyUnparsable)
            }
        }

        /// Whether it is worth "fetching the authorization again and retrying".
        var isAuthorizationProblem: Bool {
            if case .authorizationRejected = self { return true }
            return false
        }
    }

    /// Guarantees a continuation is fulfilled only once.
    ///
    /// XPC's error block and reply block can both be called, and resuming twice crashes. It only happens when the
    /// connection drops after a request was sent, which tests rarely hit.
    private final class ContinuationGuard<T: Sendable>: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<T, Error>?

        init(_ continuation: CheckedContinuation<T, Error>) {
            self.continuation = continuation
        }

        func resume(returning value: T) {
            take()?.resume(returning: value)
        }

        func resume(throwing error: Error) {
            take()?.resume(throwing: error)
        }

        private func take() -> CheckedContinuation<T, Error>? {
            lock.withLock {
                defer { continuation = nil }
                return continuation
            }
        }
    }

    private let connectionLock = NSLock()
    private var cachedConnection: NSXPCConnection?

    /// Drops the cached connection so the next call looks the daemon up again.
    ///
    /// A connection made while the daemon was registered but not yet approved can be left neither replying nor
    /// invalidated: launchd holds its messages for a job it may not start. Approving the daemon later does not
    /// revive it, so a failed probe must not reuse it.
    func resetConnection() {
        let dropped = connectionLock.withLock { () -> NSXPCConnection? in
            defer { cachedConnection = nil }
            return cachedConnection
        }
        dropped?.invalidate()
    }

    deinit {
        cachedConnection?.invalidate()
    }

    /// Gets (creating if necessary) the connection to the helper.
    private func connection() -> NSXPCConnection {
        connectionLock.withLock {
            if let existing = cachedConnection {
                return existing
            }
            let created = NSXPCConnection(machServiceName: HelperConstants.machServiceName,
                                          options: .privileged)
            created.remoteObjectInterface = NSXPCInterface(with: TetherKitNextHelperProtocol.self)
            // Release builds only talk to the daemon signed by our own team, so a look-alike service registered under
            // our name is refused.
            if let requirement = CodeSigning.daemonRequirement {
                created.setCodeSigningRequirement(requirement)
            }

            // After the connection drops the cache must be discarded, otherwise later calls keep hitting a dead
            // connection ("the helper is clearly registered but can never be connected to").
            //
            // Only drop the cache if it still holds this connection: a late handler from an older connection must not
            // discard the newer one that replaced it. On interruption the discarded connection is invalidated too, so
            // it is not left resumed.
            //
            // NSXPCConnection is not Sendable, so the handler identifies its connection by ObjectIdentifier. That is
            // sound here: while the cache holds the connection it is alive, so the identifier cannot have been reused
            // by another object.
            let createdID = ObjectIdentifier(created)
            let discard: @Sendable (Bool) -> Void = { [weak self] invalidateIt in
                guard let self else { return }
                let discarded = self.connectionLock.withLock { () -> NSXPCConnection? in
                    guard let cached = self.cachedConnection,
                          ObjectIdentifier(cached) == createdID else { return nil }
                    self.cachedConnection = nil
                    return cached
                }
                if invalidateIt {
                    discarded?.invalidate()
                }
            }
            created.invalidationHandler = { discard(false) }
            created.interruptionHandler = { discard(true) }

            created.resume()
            cachedConnection = created
            return created
        }
    }

    /// Makes one call. `body` gets the proxy and the guard, issues the request and fulfills the result.
    private func invoke<T: Sendable>(
        timeout: TimeInterval = HelperConstants.requestTimeout,
        _ body: @escaping (TetherKitNextHelperProtocol, ContinuationGuard<T>) -> Void
    ) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            let guarded = ContinuationGuard(continuation)
            // A daemon that accepts a call but never replies (e.g. stuck behind a blocked SystemConfiguration lock)
            // would otherwise leave the continuation pending forever, and with it AppModel.isBusy and the polling
            // loop. The guard makes a late reply after the timeout harmless.
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
                guarded.resume(throwing: Failure.unreachable(L(.helperRequestTimedOut)))
            }
            let proxy = connection().remoteObjectProxyWithErrorHandler { error in
                guarded.resume(throwing: Failure.unreachable(error.localizedDescription))
            }
            guard let typed = proxy as? TetherKitNextHelperProtocol else {
                guarded.resume(throwing: Failure.malformedResponse)
                return
            }
            body(typed, guarded)
        }
    }

    /// The generic handling of replies of the kind "return a Codable or an error".
    private func decode<T: Decodable & Sendable>(_ type: T.Type, data: Data?, message: String?,
                                      into guarded: ContinuationGuard<T>) {
        if let message {
            guarded.resume(throwing: Failure.helper(message))
            return
        }
        guard let data, let value = try? JSONDecoder().decode(type, from: data) else {
            guarded.resume(throwing: Failure.malformedResponse)
            return
        }
        guarded.resume(returning: value)
    }

    // MARK: - Probing (no authorization needed)

    /// The availability probe. Callers pass `HelperConstants.probeTimeout` while the daemon is not found yet: it
    /// is the cheapest call the daemon has, and while it waits the setup assistant cannot notice that the user
    /// has just approved the daemon.
    func helperVersion(timeout: TimeInterval = HelperConstants.requestTimeout) async throws -> String {
        try await invoke(timeout: timeout) { proxy, guarded in
            proxy.helperVersion { guarded.resume(returning: $0) }
        }
    }

    func environment() async throws -> EnvironmentReport {
        try await invoke { proxy, guarded in
            proxy.environment { data, message in
                self.decode(EnvironmentReport.self, data: data, message: message, into: guarded)
            }
        }
    }

    func listDevices() async throws -> [DeviceDescriptor] {
        try await invoke { proxy, guarded in
            proxy.listDevices { data, message in
                self.decode([DeviceDescriptor].self, data: data, message: message, into: guarded)
            }
        }
    }

    func sessionStatus() async throws -> SessionStatus {
        try await invoke { proxy, guarded in
            proxy.sessionStatus { data, message in
                self.decode(SessionStatus.self, data: data, message: message, into: guarded)
            }
        }
    }

    func queryNetwork(interface: String) async throws -> NetworkState {
        try await invoke { proxy, guarded in
            proxy.queryNetwork(interface: interface) { data, message in
                self.decode(NetworkState.self, data: data, message: message, into: guarded)
            }
        }
    }

    func drainFeed() async throws -> HelperFeed {
        try await invoke { proxy, guarded in
            proxy.drainFeed { data in
                guard let data, let feed = try? JSONDecoder().decode(HelperFeed.self, from: data)
                else {
                    guarded.resume(returning: .empty)
                    return
                }
                guarded.resume(returning: feed)
            }
        }
    }

    /// Tells the helper the UI language. Failures are swallowed: a language that fails to sync only means the
    /// log card mixes in another language, and it should not show "cannot connect to helper" (in the normal
    /// startup order the helper may not be registered yet).
    func setLanguage(_ language: Language) async {
        _ = try? await invoke { proxy, guarded in
            proxy.setLanguage(language.rawValue) { guarded.resume(returning: ()) }
        }
    }

    // MARK: - Privileged operations (authorization credential needed)

    func startSession(authorization: Data, configuration: SessionConfiguration) async throws {
        let payload = try JSONEncoder().encode(configuration)
        try await invokeVoid { proxy, guarded in
            proxy.startSession(authorization: authorization,
                               configuration: payload) { message, authorizationFailed in
                Self.finish(message, authorizationFailed, guarded)
            }
        }
    }

    func stopSession(authorization: Data) async throws {
        try await invokeVoid { proxy, guarded in
            proxy.stopSession(authorization: authorization) { message, authorizationFailed in
                Self.finish(message, authorizationFailed, guarded)
            }
        }
    }

    func setCommandLineToolInstalled(authorization: Data, install: Bool) async throws {
        try await invokeVoid { proxy, guarded in
            proxy.setCommandLineToolInstalled(authorization: authorization,
                                              install: install) { message, authorizationFailed in
                Self.finish(message, authorizationFailed, guarded)
            }
        }
    }

    func applyNetwork(authorization: Data, interface: String,
                      configuration: NetworkConfiguration) async throws {
        let payload = try JSONEncoder().encode(configuration)
        try await invokeVoid { proxy, guarded in
            proxy.applyNetwork(authorization: authorization, interface: interface,
                               configuration: payload) { message, authorizationFailed in
                Self.finish(message, authorizationFailed, guarded)
            }
        }
    }

    private func invokeVoid(
        _ body: @escaping (TetherKitNextHelperProtocol, ContinuationGuard<Void>) -> Void
    ) async throws {
        _ = try await invoke(body)
    }

    private static func finish(_ message: String?, _ authorizationFailed: Bool,
                               _ guarded: ContinuationGuard<Void>) {
        guard let message else {
            guarded.resume(returning: ())
            return
        }
        guarded.resume(throwing: authorizationFailed
            ? Failure.authorizationRejected(message)
            : Failure.helper(message))
    }
}
