import AVFoundation
import Foundation
import Network

/// An extension's way out: requests, WebSockets, event streams and Bonjour, each address checked
/// against what the user agreed to. Nothing of the app travels with them (cookies, tokens, cache).
@MainActor
final class ExtensionNetwork {
    private let name: String
    /// Rules of the manifest still granted, and the addresses accepted one by one.
    var rules: [String] = []
    private let session: URLSession
    private let guardDelegate = RedirectGuard()
    private var sockets: [String: SocketChannel] = [:]
    private var streams: [String: Task<Void, Never>] = [:]
    private var browsers: [String: ServiceBrowser] = [:]
    /// Events for the client that opened the channel.
    var onChannel: ((_ id: String, _ event: [String: Any]) -> Void)?
    var onServices: ((_ type: String, _ names: [String]) -> Void)?

    private static let maxBody = 25 << 20

    init(name: String, version: String) {
        self.name = name
        let c = URLSessionConfiguration.ephemeral
        c.httpShouldSetCookies = false
        c.httpCookieAcceptPolicy = .never
        c.urlCredentialStorage = nil
        c.urlCache = nil
        c.requestCachePolicy = .reloadIgnoringLocalCacheData
        c.waitsForConnectivity = false
        session = URLSession(configuration: c, delegate: guardDelegate, delegateQueue: nil)
    }

    func stop() {
        sockets.values.forEach { $0.close() }
        sockets = [:]
        streams.values.forEach { $0.cancel() }
        streams = [:]
        browsers.values.forEach { $0.stop() }
        browsers = [:]
        session.invalidateAndCancel()
    }

    // MARK: Requests

    private func checked(_ text: String?, schemes: [String]) throws -> URL {
        guard let text, let url = URL(string: text), let scheme = url.scheme?.lowercased(), schemes.contains(scheme) else {
            throw ExtensionError("“\(text ?? "")” isn’t a valid address.")
        }
        guard ExtensionHosts.allows(url, rules: rules) else {
            throw ExtensionError("\(name) isn’t allowed to reach \(url.host() ?? text).", code: "host")
        }
        guardDelegate.rules = rules
        return url
    }

    private func request(_ url: URL, _ args: [String: Any]) -> URLRequest {
        var request = URLRequest(url: url)
        for (key, value) in args["headers"] as? [String: Any] ?? [:] {
            request.setValue("\(value)", forHTTPHeaderField: key)
        }
        return request
    }

    func fetch(_ args: [String: Any]) async throws -> [String: Any] {
        let url = try checked(args["url"] as? String, schemes: ["http", "https"])
        var request = request(url, args)
        request.httpMethod = (args["method"] as? String ?? "GET").uppercased()
        request.timeoutInterval = min(max(args["timeout"] as? Double ?? 20, 1), 120)
        if let body = args["body"] as? String { request.httpBody = Data(base64Encoded: body) }
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw ExtensionError("No answer from \(url.host() ?? "the server").") }
        guard data.count <= Self.maxBody else { throw ExtensionError("The answer is too big.") }
        var headers: [String: String] = [:]
        for (key, value) in http.allHeaderFields { headers["\(key)".lowercased()] = "\(value)" }
        return ["status": http.statusCode, "url": http.url?.absoluteString ?? url.absoluteString,
                "headers": headers, "body": data.base64EncodedString()]
    }

    // MARK: Event streams (SSE)

    func openStream(id: String, _ args: [String: Any]) throws {
        let url = try checked(args["url"] as? String, schemes: ["http", "https"])
        guard streams.count < 8 else { throw ExtensionError("Too many open connections.") }
        var request = request(url, args)
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        request.timeoutInterval = 60
        let session = session
        streams[id] = Task { [weak self] in
            var reason = ""
            do {
                let (bytes, response) = try await session.bytes(for: request)
                let code = (response as? HTTPURLResponse)?.statusCode ?? 0
                guard code == 200 else { throw ExtensionError("HTTP \(code)") }
                self?.onChannel?(id, ["type": "open"])
                var name = "message"
                // `lines` skips the empty ones that end an event, so each data line is one event.
                for try await line in bytes.lines {
                    if Task.isCancelled { return }
                    if line.hasPrefix("event:") {
                        name = line.dropFirst(6).trimmingCharacters(in: .whitespaces)
                    } else if line.hasPrefix("data:") {
                        self?.onChannel?(id, ["type": "message", "event": name,
                                              "data": line.dropFirst(5).trimmingCharacters(in: .whitespaces)])
                        name = "message"
                    }
                }
            } catch { reason = error.localizedDescription }
            guard !Task.isCancelled else { return }
            self?.streams[id] = nil
            self?.onChannel?(id, ["type": "close", "reason": reason])
        }
    }

    // MARK: WebSockets

    func openSocket(id: String, _ args: [String: Any]) throws {
        let url = try checked(args["url"] as? String, schemes: ["ws", "wss"])
        guard sockets.count < 8 else { throw ExtensionError("Too many open connections.") }
        let task = session.webSocketTask(with: request(url, args))
        let socket = SocketChannel(task: task)
        sockets[id] = socket
        guardDelegate.whenOpen(task) { [weak socket] in Task { @MainActor in socket?.opened() } }
        socket.onEvent = { [weak self, weak socket] event in
            guard let self, let socket, self.sockets[id] === socket else { return }
            if event["type"] as? String == "close" { self.sockets[id] = nil }
            self.onChannel?(id, event)
        }
        socket.start()
    }

    func send(id: String, _ args: [String: Any]) async throws {
        guard let socket = sockets[id] else { throw ExtensionError("This connection is closed.") }
        if let text = args["text"] as? String {
            try await socket.send(.string(text))
        } else if let binary = (args["binary"] as? String).flatMap({ Data(base64Encoded: $0) }) {
            try await socket.send(.data(binary))
        }
    }

    func close(id: String) {
        sockets.removeValue(forKey: id)?.close()
        streams.removeValue(forKey: id)?.cancel()
    }

    func close(prefix: String) {
        for id in Array(sockets.keys) + Array(streams.keys) where id.hasPrefix(prefix) { close(id: id) }
    }

    /// Sends the sound this device plays to a socket (permission `audio.stream`).
    func pipe(id: String, _ args: [String: Any]) throws {
        guard let socket = sockets[id] else { throw ExtensionError("This connection is closed.") }
        socket.startPipe(formatMessage: args["formatMessage"] as? String, chunk: args["chunk"] as? Double ?? 0.02)
    }

    func stopPipe(id: String) { sockets[id]?.stopPipe() }

    // MARK: Bonjour

    func browse(type: String, on: Bool) {
        if !on {
            browsers.removeValue(forKey: type)?.stop()
        } else if let browser = browsers[type] {
            onServices?(type, browser.names)
        } else {
            let browser = ServiceBrowser(type: type)
            browser.onChange = { [weak self] names in self?.onServices?(type, names) }
            browsers[type] = browser
            browser.start()
        }
    }

    /// A browse can go stale when the network changes.
    func networkChanged() { browsers.values.forEach { $0.restart() } }

    func resolve(type: String, name: String) async -> [String: Any]? {
        guard let endpoint = browsers[type]?.endpoint(named: name), let (host, port) = await ServiceBrowser.resolve(endpoint) else { return nil }
        return ["host": host, "port": port]
    }
}

/// Follows a redirection only to an address the extension could have asked for, and says when a
/// WebSocket is open.
private final class RedirectGuard: NSObject, URLSessionWebSocketDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var current: [String] = []
    private var opening: [Int: @Sendable () -> Void] = [:]

    func whenOpen(_ task: URLSessionTask, _ run: @escaping @Sendable () -> Void) {
        lock.withLock { opening[task.taskIdentifier] = run }
    }

    func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask, didOpenWithProtocol protocol: String?) {
        let run = lock.withLock { opening.removeValue(forKey: webSocketTask.taskIdentifier) }
        run?()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.withLock { opening[task.taskIdentifier] = nil }
    }

    var rules: [String] {
        get { lock.withLock { current } }
        set { lock.withLock { current = newValue } }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        let allowed = request.url.map { ExtensionHosts.allows($0, rules: rules) } ?? false
        completionHandler(allowed ? request : nil)
    }
}

// MARK: - WebSocket

@MainActor
private final class SocketChannel {
    private let task: URLSessionWebSocketTask
    var onEvent: (([String: Any]) -> Void)?
    private var loops: [Task<Void, Never>] = []
    private var pipeTask: Task<Void, Never>?
    private var closed = false

    init(task: URLSessionWebSocketTask) {
        self.task = task
        task.maximumMessageSize = 16 << 20
    }

    func start() {
        task.resume()
        loops.append(Task { [weak self, task] in
            while !Task.isCancelled {
                do {
                    let message = try await task.receive()
                    switch message {
                    case .string(let text): self?.onEvent?(["type": "message", "data": text])
                    case .data(let data): self?.onEvent?(["type": "message", "binary": data.base64EncodedString()])
                    @unknown default: break
                    }
                } catch {
                    self?.finish(error.localizedDescription)
                    return
                }
            }
        })
    }

    func opened() {
        guard !closed else { return }
        onEvent?(["type": "open"])
    }

    private func finish(_ reason: String) {
        guard !closed else { return }
        let onEvent = onEvent
        close()
        onEvent?(["type": "close", "reason": reason])
    }

    func send(_ message: URLSessionWebSocketTask.Message) async throws { try await task.send(message) }

    func close() {
        guard !closed else { return }
        closed = true
        stopPipe()
        loops.forEach { $0.cancel() }
        loops = []
        task.cancel(with: .normalClosure, reason: nil)
    }

    // MARK: The sound this device plays

    /// Mono 16-bit samples in messages of `chunk` seconds, held back by the output's latency: what
    /// the other end receives lands with what is heard, AirPods included. `formatMessage` (with
    /// {sampleRate} in it) is sent first, and again whenever the rate changes.
    func startPipe(formatMessage: String?, chunk: Double) {
        stopPipe()
        let reader = AudioSink.shared.addReader()
        let seconds = min(max(chunk, 0.01), 0.5)
        pipeTask = Task { [weak self, task] in
            defer { AudioSink.shared.removeReader(reader) }
            var rate = 0.0
            var delay = Self.outputDelay
            var checked = Date()
            while !Task.isCancelled {
                if Date().timeIntervalSince(checked) > 2 {
                    delay = Self.outputDelay
                    checked = Date()
                }
                let due = AudioSink.shared.drain(reader, until: ProcessInfo.processInfo.systemUptime - delay)
                do {
                    for part in due {
                        if part.sampleRate != rate {
                            rate = part.sampleRate
                            if let formatMessage {
                                try await task.send(.string(formatMessage.replacingOccurrences(of: "{sampleRate}", with: "\(Int(rate))")))
                            }
                        }
                        let step = max(Int(rate * seconds), 160)
                        var start = 0
                        while start < part.samples.count {
                            let end = min(start + step, part.samples.count)
                            let data = part.samples[start..<end].withUnsafeBufferPointer { Data(buffer: $0) }
                            try await task.send(.data(data))
                            start = end
                        }
                    }
                } catch {
                    self?.finish(error.localizedDescription)
                    return
                }
                try? await Task.sleep(for: .milliseconds(10))
            }
        }
    }

    private static var outputDelay: TimeInterval {
        let session = AVAudioSession.sharedInstance()
        return min(max(session.outputLatency + session.ioBufferDuration, 0), 0.5)
    }

    func stopPipe() {
        pipeTask?.cancel()
        pipeTask = nil
    }
}

/// True the first time only (callbacks that may come twice).
private final class OnceFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var used = false
    func take() -> Bool {
        lock.withLock {
            defer { used = true }
            return !used
        }
    }
}

// MARK: - Bonjour

/// Devices announcing a service on the local network. iOS only finds the types declared by the app
/// (NSBonjourServices in project.yml).
@MainActor
private final class ServiceBrowser {
    private let type: String
    private var browser: NWBrowser?
    private var endpoints: [String: NWEndpoint] = [:]
    private var wanted = false
    var names: [String] { endpoints.keys.sorted() }
    var onChange: (([String]) -> Void)?

    init(type: String) { self.type = type }

    func start() {
        wanted = true
        guard browser == nil else { return }
        let b = NWBrowser(for: .bonjour(type: type, domain: nil), using: .tcp)
        b.browseResultsChangedHandler = { results, _ in
            var found: [String: NWEndpoint] = [:]
            for result in results {
                if case let .service(name, _, _, _) = result.endpoint { found[name] = result.endpoint }
            }
            let services = found
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.endpoints = services
                self.onChange?(self.names)
            }
        }
        b.stateUpdateHandler = { state in
            guard case .failed = state else { return }
            Task { @MainActor [weak self] in
                // Try again a little later (the local network permission may just have been given).
                self?.browser?.cancel()
                self?.browser = nil
                try? await Task.sleep(for: .seconds(5))
                if self?.wanted == true { self?.start() }
            }
        }
        b.start(queue: .main)
        browser = b
    }

    func stop() {
        wanted = false
        browser?.cancel()
        browser = nil
    }

    func restart() {
        stop()
        start()
    }

    func endpoint(named name: String) -> NWEndpoint? { endpoints[name] }

    /// The IP address (IPv4 first) and port behind a service.
    nonisolated static func resolve(_ endpoint: NWEndpoint) async -> (String, Int)? {
        let params = NWParameters.tcp
        if let ip = params.defaultProtocolStack.internetProtocol as? NWProtocolIP.Options { ip.version = .v4 }
        let connection = NWConnection(to: endpoint, using: params)
        let once = OnceFlag()
        return await withCheckedContinuation { (done: CheckedContinuation<(String, Int)?, Never>) in
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    var result: (String, Int)?
                    if case let .hostPort(host, port) = connection.currentPath?.remoteEndpoint {
                        var text = switch host {
                        case .ipv4(let a): "\(a)"
                        case .ipv6(let a): "[\(a)]"
                        case .name(let n, _): n
                        @unknown default: "\(host)"
                        }
                        // Without the interface ("%en0").
                        if let percent = text.firstIndex(of: "%") { text = String(text[..<percent]) }
                        result = (text, Int(port.rawValue))
                    }
                    if once.take() { done.resume(returning: result) }
                    connection.cancel()
                case .failed, .cancelled:
                    if once.take() { done.resume(returning: nil) }
                default: break
                }
            }
            connection.start(queue: .global(qos: .userInitiated))
            DispatchQueue.global().asyncAfter(deadline: .now() + 5) {
                if once.take() { done.resume(returning: nil) }
                connection.cancel()
            }
        }
    }
}
