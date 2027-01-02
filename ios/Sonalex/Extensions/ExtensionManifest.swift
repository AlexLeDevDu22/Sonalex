import CryptoKit
import Foundation

// What an extension is: a manifest and its files, in one JSON file (.sonalexext).
// The format is documented in extensions/README.md; nothing here touches the interface, so it can
// be tested on its own (ios/Tests/extensions).

/// The version of the `sonalex` API this app offers (`api` in the manifests).
let sonalexExtensionAPI = 1

struct ExtensionError: LocalizedError {
    let message: String
    /// Given to the script as `error.code`.
    var code: String? = nil
    init(_ message: String, code: String? = nil) { self.message = message; self.code = code }
    var errorDescription: String? { message }
}

// MARK: - Permissions

/// What an extension can ask for. The user sees the list before installing, and can take each one
/// back later. Everything else needs no permission: its own storage, pages, buttons and messages.
enum ExtensionPermission: String, CaseIterable, Identifiable {
    case playerRead = "player.read"
    case playerControl = "player.control"
    case libraryRead = "library.read"
    case libraryWrite = "library.write"
    case audioLevels = "audio.levels"
    case audioStream = "audio.stream"
    case overlay

    var id: String { rawValue }

    var title: String {
        switch self {
        case .playerRead: "See what you’re playing"
        case .playerControl: "Control playback"
        case .libraryRead: "Browse your library"
        case .libraryWrite: "Change favorites and playlists"
        case .audioLevels: "Follow the sound"
        case .audioStream: "Send the sound elsewhere"
        case .overlay: "Draw over the app"
        }
    }

    var detail: String {
        switch self {
        case .playerRead: "The song, its cover, the queue and the progress."
        case .playerControl: "Play, pause, skip, change the volume and the queue."
        case .libraryRead: "Search and read your artists, albums, songs, playlists and lyrics."
        case .libraryWrite: "Add or remove favorites, create playlists and add songs to them."
        case .audioLevels: "How loud the music is, from bass to treble. Not the music itself."
        case .audioStream: "The music you hear, sent live to the addresses below."
        case .overlay: "Shows something above the pages. It never receives your taps."
        }
    }

    var symbol: String {
        switch self {
        case .playerRead: "play.square"
        case .playerControl: "playpause"
        case .libraryRead: "square.stack"
        case .libraryWrite: "star"
        case .audioLevels: "waveform"
        case .audioStream: "dot.radiowaves.left.and.right"
        case .overlay: "square.on.square.dashed"
        }
    }
}

// MARK: - Hosts

/// The addresses an extension may reach, from the `hosts` of its manifest:
/// - `https://api.example.com` (that host, that port), `https://*.example.com` (its subdomains),
/// - `local`: the devices of the local network, by http or https,
/// - `https://*`: any website,
/// - `ask`: nothing at first; the script can ask the user for one address at a time.
enum ExtensionHosts {
    static func isValid(_ rule: String) -> Bool {
        if ["local", "ask", "https://*"].contains(rule) { return true }
        guard let parts = split(rule), parts.path.isEmpty else { return false }
        let name = parts.host.hasPrefix("*.") ? String(parts.host.dropFirst(2)) : parts.host
        guard !name.isEmpty, !name.contains("*") else { return false }
        // Plain http only makes sense on the local network, which has its own rule.
        guard parts.scheme == "https" else { return false }
        return !parts.host.hasPrefix("*.") || name.contains(".")
    }

    static func allows(_ url: URL, rules: [String]) -> Bool {
        guard let rawScheme = url.scheme?.lowercased(), let rawHost = url.host(percentEncoded: false)?.lowercased(),
              !rawHost.isEmpty, url.user == nil, url.password == nil else { return false }
        // A WebSocket follows the rule of its web address.
        let scheme = rawScheme == "wss" ? "https" : rawScheme == "ws" ? "http" : rawScheme
        guard scheme == "http" || scheme == "https" else { return false }
        let host = rawHost.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        let port = url.port ?? (scheme == "https" ? 443 : 80)
        return rules.contains { rule in
            switch rule {
            case "ask": return false
            case "local": return isLocal(host)
            case "https://*": return scheme == "https"
            default:
                guard let parts = split(rule), parts.scheme == scheme,
                      port == parts.port ?? (scheme == "https" ? 443 : 80) else { return false }
                if parts.host.hasPrefix("*.") { return host.hasSuffix(parts.host.dropFirst(1)) }
                return host == parts.host
            }
        }
    }

    /// "https://host:port" of an address: what the user is asked about, and what is remembered.
    static func origin(of url: URL) -> String? {
        guard let scheme = url.scheme?.lowercased(), let host = url.host(percentEncoded: false)?.lowercased(), !host.isEmpty else { return nil }
        let web = scheme == "wss" ? "https" : scheme == "ws" ? "http" : scheme
        guard web == "http" || web == "https" else { return nil }
        let shown = host.contains(":") && !host.hasPrefix("[") ? "[\(host)]" : host
        return "\(web)://\(shown)" + (url.port.map { ":\($0)" } ?? "")
    }

    private static func split(_ rule: String) -> (scheme: String, host: String, port: Int?, path: String)? {
        guard let range = rule.range(of: "://") else { return nil }
        let scheme = rule[..<range.lowerBound].lowercased()
        var rest = String(rule[range.upperBound...]).lowercased()
        var path = ""
        if let slash = rest.firstIndex(of: "/") {
            path = String(rest[slash...])
            rest = String(rest[..<slash])
        }
        guard !rest.contains("@"), !rest.contains(where: \.isWhitespace) else { return nil }
        if rest.hasPrefix("[") {
            guard let end = rest.firstIndex(of: "]") else { return nil }
            let after = rest[rest.index(after: end)...]
            return (scheme, String(rest[rest.index(after: rest.startIndex)..<end]), after.hasPrefix(":") ? Int(after.dropFirst()) : nil, path)
        }
        let pieces = rest.split(separator: ":", omittingEmptySubsequences: false)
        guard pieces.count <= 2, let host = pieces.first, !host.isEmpty else { return nil }
        if pieces.count == 2 {
            guard let port = Int(pieces[1]), (1...65535).contains(port) else { return nil }
            return (scheme, String(host), port, path)
        }
        return (scheme, String(host), nil, path)
    }

    /// An address of the home network: private and link-local IPs, `.local` names…
    static func isLocal(_ rawHost: String) -> Bool {
        var host = rawHost.lowercased()
        if let scope = host.firstIndex(of: "%") { host = String(host[..<scope]) }
        if host.contains(":") {
            return host == "::1" || host.hasPrefix("fe80:") || host.hasPrefix("fc") || host.hasPrefix("fd")
        }
        let parts = host.split(separator: ".", omittingEmptySubsequences: false)
        let numbers = parts.compactMap { part in part.allSatisfy(\.isNumber) ? Int(part) : nil }
        if numbers.count == parts.count {
            // Only the usual a.b.c.d: "10" or "167772161" are also IPs to the system, in disguise.
            guard parts.count == 4, numbers.allSatisfy({ (0...255).contains($0) }),
                  parts.allSatisfy({ $0.count == 1 || !$0.hasPrefix("0") }) else { return false }
            switch (numbers[0], numbers[1]) {
            case (10, _), (127, _), (192, 168), (169, 254): return true
            case (172, 16...31), (100, 64...127): return true
            default: return false
            }
        }
        if let last = parts.last, last.hasPrefix("0x") || last.allSatisfy(\.isNumber) { return false }
        if parts.count == 1 { return !host.isEmpty }
        return [".local", ".lan", ".home", ".internal", ".home.arpa"].contains { host.hasSuffix($0) }
    }

    /// For the permissions screen.
    static func explain(_ rule: String) -> String {
        switch rule {
        case "local": "Devices on your local network"
        case "https://*": "Any website"
        case "ask": "Other addresses, asking you each time"
        default: rule.replacingOccurrences(of: "https://", with: "")
        }
    }
}

// MARK: - Manifest

struct ExtensionManifest: Codable, Hashable {
    struct Author: Codable, Hashable {
        var name: String
        var url: String?
    }

    struct Icon: Codable, Hashable {
        /// An SF Symbol, on a gradient of `colors`…
        var symbol: String?
        var colors: [String]?
        /// …or a picture of the package.
        var image: String?
    }

    struct Page: Codable, Hashable {
        var id: String
        var title: String
        var icon: String?
        var file: String
        /// false: hidden until the script shows it (`ui.setPage`).
        var visible: Bool?
    }

    struct PlayerButton: Codable, Hashable {
        var id: String
        var title: String
        var icon: String
        var activeIcon: String?
        var visible: Bool?
    }

    struct MenuItem: Codable, Hashable {
        var id: String
        var title: String
        var icon: String?
        /// song, album, artist, playlist.
        var on: [String]
    }

    struct Section: Codable, Hashable {
        var id: String
        var title: String?
        var file: String
        /// home, artist, album, playlist.
        var on: [String]
        var visible: Bool?
    }

    struct Overlay: Codable, Hashable {
        var file: String
    }

    struct Setting: Codable, Hashable {
        struct Option: Codable, Hashable { var value: String; var title: String }
        var key: String
        /// toggle, text, secret, number, slider, select.
        var type: String
        var title: String
        var detail: String?
        var placeholder: String?
        var value: ExtensionJSON?
        var options: [Option]?
        var min: Double?
        var max: Double?
    }

    struct Contributions: Codable, Hashable {
        var pages: [Page]?
        var playerButtons: [PlayerButton]?
        var menuItems: [MenuItem]?
        var sections: [Section]?
        var overlay: Overlay?
        var settings: [Setting]?
    }

    var id: String
    var name: String
    var version: String
    var api: Int
    var description: String?
    var author: Author?
    var homepage: String?
    var license: String?
    var icon: Icon?
    /// ios, mac. Both when absent.
    var platforms: [String]?
    var background: String?
    var permissions: [String]?
    var hosts: [String]?
    /// Local services it looks for ("_hue._tcp").
    var bonjour: [String]?
    var contributes: Contributions?

    var knownPermissions: [ExtensionPermission] { (permissions ?? []).compactMap(ExtensionPermission.init(rawValue:)) }

    /// What it asks for, in one list: an update that adds to it needs the user's agreement again.
    var requests: Set<String> {
        Set((permissions ?? []) + (hosts ?? []).map { "host:" + $0 } + (bonjour ?? []).map { "bonjour:" + $0 })
    }

    static func isValidId(_ id: String) -> Bool {
        id.wholeMatch(of: #/[a-z0-9][a-z0-9-]{1,38}\.[a-z0-9][a-z0-9-]{1,38}/#) != nil
    }

    func validate(files: Set<String>) throws {
        guard Self.isValidId(id) else { throw ExtensionError("“\(id)” isn’t a valid identifier (author.name).") }
        guard !name.isEmpty, name.count <= 40 else { throw ExtensionError("The name must be 1 to 40 characters long.") }
        guard ExtensionVersion(version) != nil else { throw ExtensionError("“\(version)” isn’t a valid version (1.0.0).") }
        guard api >= 1 else { throw ExtensionError("The manifest doesn’t say which API it uses.") }
        guard api <= sonalexExtensionAPI else { throw ExtensionError("\(name) needs a newer version of Sonalex.") }
        for permission in permissions ?? [] where ExtensionPermission(rawValue: permission) == nil {
            throw ExtensionError("\(name) asks for “\(permission)”, which this version of Sonalex doesn’t know.")
        }
        for host in hosts ?? [] where !ExtensionHosts.isValid(host) {
            throw ExtensionError("“\(host)” isn’t a valid address rule.")
        }
        for service in bonjour ?? [] where service.wholeMatch(of: #/_[a-z0-9-]{1,15}\._(tcp|udp)/#) == nil {
            throw ExtensionError("“\(service)” isn’t a valid Bonjour service.")
        }
        var used = [background, icon?.image, contributes?.overlay?.file].compactMap { $0 }
        used += (contributes?.pages ?? []).map(\.file) + (contributes?.sections ?? []).map(\.file)
        for file in used where !files.contains(file) {
            throw ExtensionError("The file “\(file)” is missing from the package.")
        }
        if contributes?.overlay != nil, !(permissions ?? []).contains(ExtensionPermission.overlay.rawValue) {
            throw ExtensionError("An overlay needs the “overlay” permission.")
        }
        let ids = (contributes?.pages ?? []).map(\.id) + (contributes?.playerButtons ?? []).map(\.id)
            + (contributes?.menuItems ?? []).map(\.id) + (contributes?.sections ?? []).map(\.id)
        guard Set(ids).count == ids.count else { throw ExtensionError("Two contributions have the same id.") }
        guard ids.count <= 40 else { throw ExtensionError("Too many contributions.") }
    }

    func runs(on platform: String) -> Bool { platforms?.contains(platform) ?? true }
}

/// "1.10.2", compared number by number.
struct ExtensionVersion: Comparable {
    let parts: [Int]

    init?(_ text: String) {
        let pieces = text.split(separator: ".", omittingEmptySubsequences: false).map { Int($0) }
        guard pieces.count == 3, !pieces.contains(nil) else { return nil }
        parts = pieces.compactMap { $0 }
        guard parts.allSatisfy({ $0 >= 0 }) else { return nil }
    }

    static func < (a: Self, b: Self) -> Bool { a.parts.lexicographicallyPrecedes(b.parts) }
}

/// A plain JSON value (default values of the settings).
enum ExtensionJSON: Codable, Hashable {
    case bool(Bool), number(Double), string(String)

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if let v = try? c.decode(Bool.self) { self = .bool(v) }
        else if let v = try? c.decode(Double.self) { self = .number(v) }
        else { self = .string(try c.decode(String.self)) }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .bool(let v): try c.encode(v)
        case .number(let v): try c.encode(v)
        case .string(let v): try c.encode(v)
        }
    }

    var any: Any {
        switch self {
        case .bool(let v): v
        case .number(let v): v
        case .string(let v): v
        }
    }
}

// MARK: - Package

/// A `.sonalexext` file, read and checked. Its files stay in memory: nothing is ever unpacked.
struct ExtensionPackage {
    static let maxSize = 10 << 20

    let manifest: ExtensionManifest
    let files: [String: Data]
    /// SHA-256 of the whole file, compared with the catalog's.
    let hash: String
    /// The file as it was downloaded, kept on the device.
    let raw: Data

    init(data: Data) throws {
        struct Raw: Decodable {
            struct File: Decodable { var text: String?; var base64: String? }
            var format: Int
            var manifest: ExtensionManifest
            var files: [String: File]
        }
        guard data.count <= Self.maxSize else { throw ExtensionError("This extension is too big (10 MB at most).") }
        let content: Raw
        do { content = try JSONDecoder().decode(Raw.self, from: data) } catch {
            throw ExtensionError("This isn’t a Sonalex extension, or its manifest is wrong.")
        }
        guard content.format == 1 else { throw ExtensionError("This extension needs a newer version of Sonalex.") }
        var files: [String: Data] = [:]
        for (name, file) in content.files {
            guard name.wholeMatch(of: #/[A-Za-z0-9_-][A-Za-z0-9_.-]*(\/[A-Za-z0-9_-][A-Za-z0-9_.-]*)*/#) != nil, name.count <= 200 else {
                throw ExtensionError("“\(name)” isn’t a valid file name.")
            }
            if let text = file.text {
                files[name] = Data(text.utf8)
            } else if let base64 = file.base64, let bytes = Data(base64Encoded: base64) {
                files[name] = bytes
            } else {
                throw ExtensionError("The file “\(name)” can’t be read.")
            }
        }
        try content.manifest.validate(files: Set(files.keys))
        manifest = content.manifest
        self.files = files
        hash = Self.sha256(data)
        raw = data
    }

    func text(_ name: String) -> String? { files[name].flatMap { String(data: $0, encoding: .utf8) } }

    static func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    static func mimeType(_ name: String) -> String {
        switch (name as NSString).pathExtension.lowercased() {
        case "html", "htm": "text/html; charset=utf-8"
        case "js", "mjs": "text/javascript; charset=utf-8"
        case "css": "text/css; charset=utf-8"
        case "json": "application/json; charset=utf-8"
        case "svg": "image/svg+xml"
        case "png": "image/png"
        case "jpg", "jpeg": "image/jpeg"
        case "gif": "image/gif"
        case "webp": "image/webp"
        case "woff2": "font/woff2"
        case "mp3": "audio/mpeg"
        case "wasm": "application/wasm"
        default: "application/octet-stream"
        }
    }
}

// MARK: - Catalog

/// `extensions/registry.json`: what anyone can install, and what must stop running.
struct ExtensionCatalog: Codable {
    struct Entry: Codable, Identifiable, Hashable {
        var id: String
        var name: String
        var version: String
        var api: Int
        var description: String?
        var author: ExtensionManifest.Author?
        var homepage: String?
        var icon: ExtensionManifest.Icon?
        var platforms: [String]?
        /// The package, relative to the catalog's address.
        var url: String
        var sha256: String
        var size: Int?
        var source: String?
    }

    struct Block: Codable {
        var id: String
        /// Every version when absent.
        var versions: [String]?
        var reason: String?
    }

    var format: Int
    var extensions: [Entry]
    var blocked: [Block]?

    func block(for id: String, version: String) -> Block? {
        (blocked ?? []).first { $0.id == id && ($0.versions?.contains(version) ?? true) }
    }
}
