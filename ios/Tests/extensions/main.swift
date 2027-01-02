import Foundation

// Tests the part of the extensions that doesn't need the app: manifests, packages, address rules,
// and the background script's JavaScript machine. Run by .github/workflows/ios.yml:
//   swiftc -o engine ios/Tests/extensions/main.swift ios/Sonalex/Extensions/Extension{Manifest,Worker}.swift && ./engine .

let root = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : ".")
var failures = 0

func check(_ condition: Bool, _ what: String) {
    print(condition ? "ok      \(what)" : "FAILED  \(what)")
    if !condition { failures += 1 }
}

func fails(_ what: String, _ body: () throws -> Void) {
    do { try body(); check(false, what) } catch { check(true, "\(what): \(error.localizedDescription)") }
}

func file(_ path: String) -> Data { (try? Data(contentsOf: root.appendingPathComponent(path))) ?? Data() }

// MARK: Addresses

func allows(_ url: String, _ rules: [String]) -> Bool { URL(string: url).map { ExtensionHosts.allows($0, rules: rules) } ?? false }

for url in ["http://192.168.1.20:8787/a", "http://10.0.0.1", "http://172.20.1.1", "ws://127.0.0.1:80", "http://mac.local", "http://[fe80::1]:80", "http://hue", "https://100.100.1.1"] {
    check(allows(url, ["local"]), "local allows \(url)")
}
for url in ["https://example.com", "http://8.8.8.8", "http://172.32.0.1", "http://192.168.1.20.evil.com", "http://10.evil.com", "http://167772161", "http://0x0a000001",
            "http://local.evil.com", "http://user@192.168.1.1", "file:///etc/passwd", "http://[2001:db8::1]", "http://010.0.0.1"] {
    check(!allows(url, ["local"]), "local refuses \(url)")
}
check(allows("https://api.example.com/x", ["https://api.example.com"]), "a host")
check(allows("wss://api.example.com/x", ["https://api.example.com"]), "its WebSockets")
check(!allows("http://api.example.com/x", ["https://api.example.com"]), "not without encryption")
check(!allows("https://api.example.com:8443/x", ["https://api.example.com"]), "not another port")
check(!allows("https://api.example.com.evil.com", ["https://api.example.com"]), "not a lookalike")
check(allows("https://a.b.example.com", ["https://*.example.com"]), "subdomains")
check(!allows("https://evilexample.com", ["https://*.example.com"]), "not a name that ends the same")
check(!allows("https://example.com", ["ask"]), "ask allows nothing by itself")
check(!allows("https://example.com", []), "nothing without a rule")
for rule in ["http://example.com", "https://", "https://a.com/path", "https://*", "local", "https://*.example.com", "https://a*b.com", "*"] {
    let expected = ["https://*", "local", "https://*.example.com"].contains(rule)
    check(ExtensionHosts.isValid(rule) == expected, "rule \(rule) is \(expected ? "valid" : "refused")")
}
check(ExtensionHosts.origin(of: URL(string: "ws://192.168.1.2:80/x?y")!) == "http://192.168.1.2:80", "origin")

// MARK: Packages

let catalog = try JSONDecoder().decode(ExtensionCatalog.self, from: file("extensions/registry.json"))
check(!catalog.extensions.isEmpty, "the catalog has extensions")
for entry in catalog.extensions {
    let data = file("extensions/" + entry.url)
    do {
        let package = try ExtensionPackage(data: data)
        check(package.hash == entry.sha256, "\(entry.id): same hash as the catalog")
        check(package.manifest.id == entry.id && package.manifest.version == entry.version, "\(entry.id): same id and version")
        check(package.raw == data, "\(entry.id): kept as downloaded")
    } catch { check(false, "\(entry.id): \(error.localizedDescription)") }
}

func make(_ change: (inout [String: Any]) -> Void, files: [String: Any] = ["a.html": ["text": "x"]]) -> Data {
    var manifest: [String: Any] = ["id": "me.test", "name": "Test", "version": "1.0.0", "api": 1]
    change(&manifest)
    return try! JSONSerialization.data(withJSONObject: ["format": 1, "manifest": manifest, "files": files])
}
check((try? ExtensionPackage(data: make { _ in })) != nil, "the smallest extension")
fails("unknown permission") { _ = try ExtensionPackage(data: make { $0["permissions"] = ["everything"] }) }
fails("newer API") { _ = try ExtensionPackage(data: make { $0["api"] = 2 }) }
fails("id that leaves the folder") { _ = try ExtensionPackage(data: make { $0["id"] = "../../evil" }) }
fails("file that leaves the package") { _ = try ExtensionPackage(data: make({ _ in }, files: ["../a.js": ["text": "x"]])) }
fails("missing file") { _ = try ExtensionPackage(data: make { $0["background"] = "b.js" }) }
fails("overlay without its permission") { _ = try ExtensionPackage(data: make { $0["contributes"] = ["overlay": ["file": "a.html"]] }) }
fails("plain http address") { _ = try ExtensionPackage(data: make { $0["hosts"] = ["http://example.com"] }) }
fails("something else") { _ = try ExtensionPackage(data: Data("<html>".utf8)) }
check(ExtensionVersion("1.10.0")! > ExtensionVersion("1.9.9")!, "1.10.0 is after 1.9.9")
check(ExtensionVersion("1.0") == nil && ExtensionVersion("1.0.x") == nil, "versions have three numbers")

// MARK: The background script

final class Inbox: @unchecked Sendable {
    private let lock = NSLock()
    private var all: [[String: Any]] = []
    func add(_ json: String) {
        guard let message = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any] else { return }
        lock.withLock { all.append(message) }
    }
    func wait(_ seconds: Double = 5, for match: ([String: Any]) -> Bool) -> [String: Any]? {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            if let found = lock.withLock({ all.first(where: match) }) { return found }
            usleep(10_000)
        }
        return nil
    }
    func log(_ text: String) -> Bool { wait { ($0["m"] as? String) == "log" && (($0["a"] as? [String: Any])?["text"] as? String ?? "").contains(text) } != nil }
}

let runtime = String(decoding: file("ios/Sonalex/Resources/Extensions/extension-runtime.js"), as: UTF8.self)
check(runtime.count > 1000, "the runtime is there")
func worker(_ id: Int, _ source: String) -> (ExtensionWorker, Inbox) {
    let inbox = Inbox()
    let worker = ExtensionWorker(clientId: id, name: "test\(id)") { inbox.add($0) }
    let info: [String: Any] = ["id": "me.test", "name": "Test", "version": "1.0.0", "api": 1, "appVersion": "1", "platform": "mac", "kind": "background",
                               "client": id, "language": "en", "state": [String: Any]()]
    worker.start(prelude: ExtensionScript.prelude(runtime, info: info, post: "__post", timer: "__timer"), source: source, file: "background.js", inspectable: false)
    return (worker, inbox)
}

let (a, inboxA) = worker(1, """
console.log('hello', sonalex.info.id, typeof __post, typeof __timer);
setTimeout(() => console.log('timer'), 50);
let ticks = 0; const every = setInterval(() => { ticks += 1; if (ticks === 3) { clearInterval(every); console.log('three'); } }, 20);
for (const [name, f] of Object.entries({ eval: () => eval('1'), Function: () => new Function('return 1')(), constructor: () => (() => 1).constructor('return 1')(), async: () => (async () => 1).constructor('return 1') }))
  { try { f(); console.log(name, 'RAN'); } catch { console.log(name, 'refused'); } }
sonalex.on('player', async (p) => { console.log('player', p.track.title); const r = await sonalex.storage.get('k'); console.log('got', r.x); throw new Error('caught later'); });
sonalex.runtime.expose({ double: (x) => x * 2 });
console.log('utf8', sonalex.util.utf8Decode(sonalex.util.fromBase64(sonalex.util.toBase64('é🎵'))));
""")
check(inboxA.log("hello me.test undefined undefined"), "the script runs, without the app's own functions in sight")
for name in ["eval", "Function", "constructor", "async"] { check(inboxA.log("\(name) refused"), "code from text: \(name) refused") }
check(inboxA.log("timer"), "setTimeout")
check(inboxA.log("three"), "setInterval")
check(inboxA.log("utf8 é🎵"), "text and base64")
a.deliver(#"{"ev":"player","v":{"track":{"title":"Song"}}}"#)
check(inboxA.log("player Song"), "events")
if let call = inboxA.wait(for: { $0["m"] as? String == "storage.get" }), let id = call["id"] as? Int {
    a.deliver("{\"r\":\(id),\"v\":{\"x\":42}}")
    check(inboxA.log("got 42"), "answers")
    check(inboxA.log("caught later"), "errors of promises are logged")
} else { check(false, "calls reach the app") }
a.deliver(#"{"ev":"call","v":{"token":"t","name":"double","args":[21]}}"#)
check(inboxA.wait { $0["m"] as? String == "runtime.reply" && ($0["a"] as? [String: Any])?["value"] as? Int == 42 } != nil, "functions for the pages")
let (broken, inboxSyntax) = worker(2, "this is not JavaScript")
check(inboxSyntax.log("background.js:1"), "a syntax error says where")
broken.stop()

let (stuck, _) = worker(3, "while (true) {}")
_ = stuck.busySeconds()
sleep(1)
check(stuck.busySeconds() > 0.8, "an endless loop is noticed")
a.deliver(#"{"ev":"player","v":{"track":{"title":"Still here"}}}"#)
check(inboxA.log("player Still here"), "and doesn't stop the others")
check(a.busySeconds() < 0.5, "a healthy script answers")
a.stop()

// The Ambilight extension starts in the app's real machine.
if let entry = catalog.extensions.first(where: { $0.id.hasSuffix(".ambilight") }), let package = try? ExtensionPackage(data: file("extensions/" + entry.url)) {
    let (ambilight, inbox) = worker(4, package.text("background.js") ?? "")
    check(inbox.wait { $0["m"] as? String == "storage.get" } != nil, "Ambilight starts")
    check(inbox.wait(1) { $0["m"] as? String == "log" } == nil, "without an error")
    ambilight.stop()
}

print(failures == 0 ? "All good" : "\(failures) failed")
exit(failures == 0 ? 0 : 1)
