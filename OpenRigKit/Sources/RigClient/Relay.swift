import Foundation
import Network

/// One call from the phone, as a frame on its `RelayChannel`.
public struct RelayRequest: Codable, Sendable, Equatable {
    public var method: String
    /// Path and query, e.g. `/api/apps/v1/needs-me`.
    public var path: String
    public var headers: [String: String]
    public var body: Data?

    public init(method: String, path: String, headers: [String: String] = [:], body: Data? = nil) {
        self.method = method
        self.path = path
        self.headers = headers
        self.body = body
    }
}

/// The daemon's answer, in one frame or, for a stream such as `/api/apps/v1/events`, several. The last has `more`
/// false.
public struct RelayResponse: Codable, Sendable, Equatable {
    public var status: Int
    public var headers: [String: String]
    public var body: Data
    public var more: Bool

    public init(status: Int, headers: [String: String] = [:], body: Data = Data(), more: Bool = false) {
        self.status = status
        self.headers = headers
        self.body = body
        self.more = more
    }
}

/// What the relay passes on: exactly the app-contract routes `AppClient` calls. Credentials and every other daemon
/// route are not on the list.
public enum RelayPolicy {
    static let prefix = "/api/apps/v1/"
    /// The headers the phone's client sends. Anything else (cookies, `X-OpenRig-Session`) stays behind.
    static let headers: Set<String> = ["authorization", "accept", "content-type", "last-event-id"]

    /// Method and segments after the prefix; "*" is one id.
    static let routes: [(method: String, segments: [String])] = [
        ("GET", ["capabilities"]), ("GET", ["needs-me"]), ("GET", ["events"]),
        ("GET", ["requests", "*"]), ("GET", ["requests", "*", "result"]),
        ("GET", ["answers", "*"]), ("POST", ["answers", "*"]),
    ]

    public static func allows(_ request: RelayRequest) -> Bool { route(request) != nil }

    /// The checked path and query, rebuilt from the decoded segments, or nil when the call isn't on the list.
    static func route(_ request: RelayRequest) -> String? {
        guard request.path.hasPrefix(prefix), let parts = URLComponents(string: request.path), parts.scheme == nil,
            parts.host == nil,
            // Decoded first, so "%2e%2e" or "%2F" can't stand in for ".." or "/".
            let path = parts.percentEncodedPath.removingPercentEncoding, path.hasPrefix(prefix)
        else { return nil }
        let segments = path.dropFirst(prefix.count).split(separator: "/", omittingEmptySubsequences: false)
            .map(String.init)
        guard
            routes.contains(where: { route in
                route.method == request.method && route.segments.count == segments.count
                    && zip(route.segments, segments).allSatisfy { want, got in want == "*" ? isID(got) : want == got }
            })
        else { return nil }
        return prefix + segments.joined(separator: "/") + (parts.percentEncodedQuery.map { "?" + $0 } ?? "")
    }

    /// A row, request or answer id: letters, digits, "-", "_", ":" and inner dots; never "." or "..".
    static func isID(_ segment: String) -> Bool {
        !segment.isEmpty && segment != "." && segment != ".."
            && segment.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "-_.:".contains($0)) }
    }
}

extension RelayChannel {
    /// Sends one call and reads its answer, every frame of it. Calls on one channel run one at a time, so two callers
    /// never read each other's frames. A send that fails throws `RelayLinkError.notSent`: nothing went out.
    ///
    /// With a `timeout`, a call that isn't answered in time closes the channel and throws `timedOut`, so the calls
    /// queued behind it aren't held until TCP gives up. No timeout by default: a stream may stay open for good.
    public func call(
        _ request: RelayRequest, timeout: Duration? = nil, isolation: isolated (any Actor)? = #isolation
    ) async throws -> [RelayResponse] {
        try await calls.run {
            let watch = CallWatch()
            let timer = timeout.map { limit in
                Task { [self] in
                    try? await Task.sleep(for: limit)
                    if !Task.isCancelled, watch.expire() { close() }
                }
            }
            defer { timer?.cancel() }
            do {
                try await send(JSONEncoder().encode(request))
                watch.markSent()
                var frames: [RelayResponse] = []
                repeat {
                    frames.append(try JSONDecoder().decode(RelayResponse.self, from: try await receive()))
                } while frames.last?.more == true
                watch.finish()
                return frames
            } catch {
                watch.finish()
                if watch.expired { throw RelayLinkError.timedOut(afterSend: watch.sent) }
                throw error
            }
        }
    }
}

/// The Mac's relay: a TLS-PSK listener that passes a paired phone's app-contract calls to the daemon on loopback.
public final class RelayServer: @unchecked Sendable {
    public typealias Forward = @Sendable (RelayRequest) -> AsyncThrowingStream<RelayResponse, any Error>

    private let keys: [String: Data]
    private let host: String
    private let port: UInt16
    private let forward: Forward
    /// Runs the Mac-side calls (`RelayCall`); with none, those are refused like any call off the list.
    private let desk: (any RelayDesk)?
    private let lock = NSLock()
    private var listener: NWListener?
    private var connections: [ObjectIdentifier: NWConnection] = [:]
    private var stopped = false

    /// - Parameters:
    ///   - keys: each paired phone's secret, by its credential id.
    ///   - host: the address to listen on. Seats' runs and tests use 127.0.0.1 only.
    ///   - port: the port to try first; 0 takes any.
    public init(
        keys: [String: Data], host: String, port: UInt16, desk: (any RelayDesk)? = nil, forward: @escaping Forward
    ) {
        self.keys = keys
        self.host = host
        self.port = port
        self.desk = desk
        self.forward = forward
    }

    /// Starts listening and returns the port in use. A taken port falls back to a free one.
    public func start() async throws -> UInt16 {
        do {
            return try await listen(on: port)
        } catch  where port != 0 {
            return try await listen(on: 0)
        }
    }

    /// Stops listening and cuts every phone still connected.
    public func stop() {
        let (listener, open) = lock.withLock {
            stopped = true
            defer { connections = [:] }
            return (self.listener, Array(connections.values))
        }
        listener?.cancel()
        for connection in open { connection.cancel() }
    }

    private func listen(on port: UInt16) async throws -> UInt16 {
        let parameters = RelayLink.serverParameters(keys: keys)
        parameters.requiredLocalEndpoint = .hostPort(
            host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: port) ?? .any)
        parameters.allowLocalEndpointReuse = false
        let listener = try NWListener(using: parameters)
        listener.newConnectionHandler = { [weak self] connection in self?.serve(connection) }
        let once = Once()
        let bound = try await withCheckedThrowingContinuation {
            (continuation: CheckedContinuation<UInt16, any Error>) in
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready: once.run { continuation.resume(returning: listener.port?.rawValue ?? 0) }
                case .failed(let error), .waiting(let error):
                    listener.cancel()
                    once.run { continuation.resume(throwing: error) }
                default: break
                }
            }
            listener.start(queue: .global())
        }
        lock.withLock { self.listener = listener }
        return bound
    }

    /// Each accepted connection is kept until it ends, so `stop()` can cut it: turning the relay off, or a restart
    /// after Unpair, must drop a phone already connected, `/events` streams included.
    private func serve(_ connection: NWConnection) {
        let id = ObjectIdentifier(connection)
        let accepted = lock.withLock {
            guard !stopped else { return false }
            connections[id] = connection
            return true
        }
        guard accepted else {
            connection.cancel()
            return
        }
        let channel = RelayChannel(connection)
        connection.start(queue: .global())
        let forward = self.forward
        let desk = self.desk
        Task { [weak self] in
            defer {
                channel.close()
                self?.lock.withLock { _ = self?.connections.removeValue(forKey: id) }
            }
            do {
                while let frame = try? await channel.receive() {
                    guard let request = try? JSONDecoder().decode(RelayRequest.self, from: frame) else { return }
                    // A Mac-side call goes to the desk; the daemon only checks the phone's token first.
                    if let call = RelayCall(request), let desk {
                        if let refused = await Self.refusal(checking: request, with: forward) {
                            try await channel.reply(refused)
                        } else {
                            try await channel.reply(await RelayActions.handle(call, desk: desk))
                        }
                        continue
                    }
                    guard RelayPolicy.allows(request) else {
                        try await channel.reply(RelayResponse(status: 403, body: Data("Not available to a phone".utf8)))
                        continue
                    }
                    var last: RelayResponse?
                    do {
                        for try await response in forward(request) {
                            try await channel.reply(response)
                            last = response
                        }
                    } catch {
                        let failed = RelayResponse(status: 502, body: Data("The daemon didn't answer".utf8))
                        try await channel.reply(failed)
                        last = failed
                    }
                    if last?.more != false { try await channel.reply(RelayResponse(status: last?.status ?? 502)) }
                }
            } catch {
                // The phone went away mid-reply: nothing to tell it. The connection closes on the way out.
            }
        }
    }

    /// Nil when the daemon accepts the phone's token now; otherwise the refusal to send instead of the call. The TLS
    /// key outlives a revoke made with the daemon's own tools, so each call is checked: no yes is kept.
    /// The check is the relay's own request: only the phone's `Authorization` comes from the call.
    static func refusal(checking request: RelayRequest, with forward: Forward) async -> RelayResponse? {
        let bearer = request.headers.first { $0.key.lowercased() == "authorization" }?.value
        // A scheme with nothing after it ("Bearer ") is no token either.
        guard let bearer, bearer.split(whereSeparator: \.isWhitespace).count > 1 else {
            // Phone builds from before this check send no token. Relax here to let them act again.
            return RelayActions.error(
                401, "bearer_required", "Update OpenRig on this phone: this Mac needs the newer app. Nothing was done.")
        }
        let check = RelayRequest(method: "GET", path: "/api/apps/v1/capabilities", headers: ["Authorization": bearer])
        var status: Int?
        do {
            for try await response in forward(check) where status == nil { status = response.status }
        } catch {
            status = nil
        }
        switch status {
        case .some(200..<300): return nil
        case 401: return RelayActions.error(401, "unpaired", "This Mac no longer accepts this phone. Pair it again.")
        default:
            return RelayActions.error(
                502, "cannot_check",
                "This Mac couldn't check this phone with its rig daemon. Nothing was done. Try again in a moment.")
        }
    }

    /// The daemon's request for a phone's call: the checked path (a call off the list gets "/", which the daemon
    /// refuses), the same method, query and body, and only the contract's headers.
    public static func urlRequest(for request: RelayRequest, daemon: URL) -> URLRequest {
        var url = URLComponents(url: daemon, resolvingAgainstBaseURL: false)!
        let parts = URLComponents(string: RelayPolicy.route(request) ?? "/")
        url.percentEncodedPath = parts?.percentEncodedPath ?? ""
        url.percentEncodedQuery = parts?.percentEncodedQuery
        var built = URLRequest(url: url.url!, timeoutInterval: 30)
        built.httpMethod = request.method
        built.httpBody = request.body
        for (name, value) in request.headers where RelayPolicy.headers.contains(name.lowercased()) {
            built.setValue(value, forHTTPHeaderField: name)
        }
        return built
    }

    /// Forwards to the daemon on loopback. An event stream comes back a line at a time; anything else whole.
    public static func daemonForwarder(_ daemon: URL, session: URLSession = .shared) -> Forward {
        { request in
            AsyncThrowingStream { continuation in
                let task = Task {
                    do {
                        let (bytes, response) = try await session.bytes(for: urlRequest(for: request, daemon: daemon))
                        let http = response as? HTTPURLResponse
                        let status = http?.statusCode ?? 502
                        let type = http?.value(forHTTPHeaderField: "Content-Type") ?? ""
                        let headers = type.isEmpty ? [:] : ["Content-Type": type]
                        if type.hasPrefix("text/event-stream") {
                            // Split by hand: AsyncBytes.lines drops the blank line that ends each event.
                            var line = Data()
                            for try await byte in bytes {
                                line.append(byte)
                                guard byte == UInt8(ascii: "\n") else { continue }
                                continuation.yield(
                                    RelayResponse(status: status, headers: headers, body: line, more: true))
                                line.removeAll(keepingCapacity: true)
                            }
                            if !line.isEmpty {
                                continuation.yield(
                                    RelayResponse(status: status, headers: headers, body: line, more: true))
                            }
                            continuation.yield(RelayResponse(status: status, headers: headers))
                        } else {
                            var body = Data()
                            for try await byte in bytes { body.append(byte) }
                            continuation.yield(RelayResponse(status: status, headers: headers, body: body))
                        }
                        continuation.finish()
                    } catch {
                        continuation.finish(throwing: error)
                    }
                }
                continuation.onTermination = { _ in task.cancel() }
            }
        }
    }
}

extension RelayChannel {
    fileprivate func reply(_ response: RelayResponse) async throws {
        try await send(JSONEncoder().encode(response))
    }
}
