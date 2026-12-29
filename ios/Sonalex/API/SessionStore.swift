import Foundation
import Observation

struct Session: Codable, Equatable {
    var server: String
    var token: String
    var userId: String
    var userName: String
    var serverName: String
    /// Optional fallback address (e.g. a direct `http://<ip>:<port>`) used when the main server
    /// can't be reached on a network that blocks the domain (some train / hotel Wi-Fi). Decodes to
    /// nil for sessions saved before this field existed.
    var altServer: String?
}

@Observable
@MainActor
final class SessionStore {
    static let shared = SessionStore()

    private(set) var session: Session?
    /// The base URL requests use right now: normally `session.server`, switched to `session.altServer`
    /// when the main one is unreachable on this network, and back on the next network change.
    private(set) var activeServer: String?
    private static let key = "jm.session"

    private init() {
        if let data = UserDefaults.standard.data(forKey: Self.key) {
            session = try? JSONDecoder().decode(Session.self, from: data)
        }
        activeServer = session?.server
    }

    func signIn(_ s: Session) {
        session = s
        activeServer = s.server
        UserDefaults.standard.set(try? JSONEncoder().encode(s), forKey: Self.key)
    }

    /// Normalize a user-typed address: trim, default to http:// when no scheme, drop a trailing /.
    static func normalized(_ raw: String) -> String? {
        var s = raw.trimmingCharacters(in: .whitespaces)
        guard !s.isEmpty else { return nil }
        if !s.contains("://") { s = "http://" + s }
        while s.hasSuffix("/") { s.removeLast() }
        return s.isEmpty ? nil : s
    }

    /// Set (or clear) the fallback address. Persisted with the session.
    func setAltServer(_ raw: String?) {
        guard var s = session else { return }
        s.altServer = raw.flatMap(Self.normalized)
        signIn(s)
    }

    /// Switch the base URL requests use (used by Connectivity once a fallback is confirmed reachable).
    func switchTo(_ base: String) {
        guard activeServer != base else { return }
        activeServer = base
        PlayerDiagnostics.log("serverSwitch", ["to": base])
    }

    /// Back to the configured server (called when the network changes, so leaving a blocking Wi-Fi
    /// returns to the domain).
    func resetActiveServer() {
        guard activeServer != session?.server else { return }
        activeServer = session?.server
    }

    func logout() {
        guard session != nil else { return }
        ConnectManager.shared.stop()
        PlayerManager.shared.reset()
        JellyfinClient.shared.invalidateCache()
        FavoritesStore.shared.reset()
        ListenLater.shared.reset()
        PlaylistStore.shared.reset()
        PlaylistSuggestions.shared.reset()
        PlaylistNames.shared.reset()
        PlaylistSharing.shared.reset()
        MixStore.shared.reset()
        Community.shared.reset()
        ServerFeatures.shared.reset()
        WidgetPublisher.shared.reset()
        session = nil
        activeServer = nil
        UserDefaults.standard.removeObject(forKey: Self.key)
    }

    static var deviceId: String {
        let k = "jm.deviceId"
        if let id = UserDefaults.standard.string(forKey: k) { return id }
        let id = UUID().uuidString
        UserDefaults.standard.set(id, forKey: k)
        return id
    }
}
