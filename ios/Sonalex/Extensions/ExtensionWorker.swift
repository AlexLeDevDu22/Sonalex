import Foundation
import JavaScriptCore

/// Something that runs an extension's code and listens to the app: its background script
/// (`ExtensionWorker`) or one of its pages (`ExtensionPageController`).
protocol ExtensionClient: AnyObject {
    /// Distinct in the whole app.
    var clientId: Int { get }
    func deliver(_ json: String)
}

/// The `sonalex` object given to the scripts (Resources/Extensions/extension-runtime.js).
enum ExtensionScript {
    static let runtime: String = {
        guard let url = Bundle.main.url(forResource: "extension-runtime", withExtension: "js"),
              let text = try? String(contentsOf: url, encoding: .utf8) else { return "" }
        return text
    }()

    static let style: Data = {
        Bundle.main.url(forResource: "extension-style", withExtension: "css").flatMap { try? Data(contentsOf: $0) } ?? Data()
    }()

    /// The runtime ready to run. `post` and `timer` are JavaScript expressions.
    static func prelude(_ runtime: String = ExtensionScript.runtime, info: [String: Any], post: String, timer: String = "null") -> String {
        "(" + runtime.trimmingCharacters(in: .whitespacesAndNewlines) + ")(" + json(info) + ", " + post + ", " + timer + ");"
    }

    static func json(_ value: Any) -> String {
        guard JSONSerialization.isValidJSONObject(value), let data = try? JSONSerialization.data(withJSONObject: value) else { return "{}" }
        return String(decoding: data, as: UTF8.self)
    }
}

/// An extension's background script, on its own thread in its own JavaScriptCore machine. There is
/// nothing to escape to: no files, no network, no page; only `sonalex`, whose every call goes
/// through the app's checks. It keeps running with the music when the app is in the background.
final class ExtensionWorker: ExtensionClient, @unchecked Sendable {
    let clientId: Int
    private let queue: DispatchQueue
    private let receive: @Sendable (String) -> Void
    private var context: JSContext?
    private var stopped = false
    private let lock = NSLock()
    private var waitingSince: Date?

    /// `receive` gets the script's messages, on the worker's thread.
    init(clientId: Int, name: String, receive: @escaping @Sendable (String) -> Void) {
        self.clientId = clientId
        self.receive = receive
        queue = DispatchQueue(label: "extension." + name, qos: .userInitiated)
    }

    func start(prelude: String, source: String, file: String, inspectable: Bool) {
        queue.async { [weak self] in
            guard let self, !self.stopped, let context = JSContext(virtualMachine: JSVirtualMachine()) else { return }
            context.name = file
            context.isInspectable = inspectable
            context.exceptionHandler = { [weak self] _, error in
                let line = error?.objectForKeyedSubscript("line")?.toInt32() ?? 0
                self?.log("\(error?.toString() ?? "Error") (\(file):\(line))")
            }
            let post: @convention(block) (String) -> Void = { [weak self] message in
                guard let self, !self.stopped else { return }
                self.receive(message)
            }
            let timer: @convention(block) (Double, Double) -> Void = { [weak self] id, milliseconds in
                self?.queue.asyncAfter(deadline: .now() + max(0, min(milliseconds, 86_400_000)) / 1000) { [weak self] in
                    self?.run("{\"t\":\(Int(id))}")
                }
            }
            context.setObject(post, forKeyedSubscript: "__post" as NSString)
            context.setObject(timer, forKeyedSubscript: "__timer" as NSString)
            self.context = context
            context.evaluateScript(prelude)
            context.evaluateScript("delete globalThis.__post; delete globalThis.__timer;")
            context.evaluateScript(source, withSourceURL: URL(string: "sonalex-ext://background/" + file))
        }
    }

    func deliver(_ json: String) {
        queue.async { [weak self] in self?.run(json) }
    }

    /// On the worker's thread.
    private func run(_ json: String) {
        guard !stopped, let context else { return }
        _ = context.objectForKeyedSubscript("__sonalex")?.call(withArguments: [json])
    }

    func stop() {
        queue.async { [weak self] in
            self?.stopped = true
            self?.context = nil
        }
    }

    /// Seconds the script has been keeping its thread busy (an endless loop), 0 when it answers.
    /// Called regularly: each call also asks the thread to answer.
    func busySeconds() -> TimeInterval {
        lock.lock()
        defer { lock.unlock() }
        if let waitingSince { return Date().timeIntervalSince(waitingSince) }
        waitingSince = Date()
        queue.async { [weak self] in
            guard let self else { return }
            self.lock.lock()
            self.waitingSince = nil
            self.lock.unlock()
        }
        return 0
    }

    private func log(_ text: String) {
        receive(ExtensionScript.json(["m": "log", "a": ["level": "error", "text": text]]))
    }
}
