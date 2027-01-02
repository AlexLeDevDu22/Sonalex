import Foundation
import Network
import Observation
import Security
import SwiftUI

/// What is remembered of an installed extension.
struct ExtensionRecord: Codable, Identifiable, Hashable {
    var id: String
    var version: String
    var enabled = true
    /// Where it came from when it isn't the catalog: an address the user typed or opened.
    var source: String?
    /// What the user took back, as written in `ExtensionManifest.requests`.
    var refused: Set<String> = []
    /// Addresses accepted one by one (`net.requestHost`).
    var hosts: [String] = []
    /// iPhone: its first visible page has a tab.
    var inTabBar = false
}

/// The extensions of this device: installed, running, and the ones of the catalog.
@Observable
@MainActor
final class ExtensionStore {
    static let shared = ExtensionStore()

    /// A page to show somewhere in the app.
    struct PageRef: Identifiable, Hashable {
        let ext: String
        let page: String
        let title: String
        let icon: String
        var id: String { ext + "/" + page }
    }

    /// Read and checked, waiting for the user's agreement.
    struct Proposal: Identifiable {
        let package: ExtensionPackage
        /// nil: from the catalog.
        let source: String?
        var id: String { package.manifest.id }
    }

    private(set) var records: [ExtensionRecord] = []
    private(set) var manifests: [String: ExtensionManifest] = [:]
    private(set) var hosts: [String: ExtensionHost] = [:]
    private(set) var catalog: ExtensionCatalog?
    private(set) var catalogError: String?
    private(set) var busy: Set<String> = []
    /// Why an extension doesn't run.
    private(set) var problems: [String: String] = [:]
    /// Shown by the root views (`extensionInstaller`).
    var proposal: Proposal?

    @ObservationIgnored private var started = false
    @ObservationIgnored private var watchTask: Task<Void, Never>?
    @ObservationIgnored private let pathMonitor = NWPathMonitor()
    @ObservationIgnored private var lastPath = ""
    @ObservationIgnored private var lastCheck = Date.distantPast

    static let catalogURL = URL(string: "https://raw.githubusercontent.com/AlexLeDevDu22/Sonalex/main/extensions/registry.json")!
    static let guideURL = URL(string: "https://github.com/AlexLeDevDu22/Sonalex/blob/main/extensions/README.md")!

    nonisolated static var platform: String {
        #if targetEnvironment(macCatalyst)
        "mac"
        #else
        "ios"
        #endif
    }

    private static let recordsKey = "extensions.installed"
    private static let launchKey = "extensions.launching"

    nonisolated static func folder(_ id: String) -> URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Extensions", isDirectory: true).appendingPathComponent(id, isDirectory: true)
    }

    private static func packageFile(_ id: String) -> URL { folder(id).appendingPathComponent("package.sonalexext") }

    private init() {
        if let data = UserDefaults.standard.data(forKey: Self.recordsKey),
           let saved = try? JSONDecoder().decode([ExtensionRecord].self, from: data) { records = saved }
    }

    private func save() {
        UserDefaults.standard.set(try? JSONEncoder().encode(records), forKey: Self.recordsKey)
    }

    func record(_ id: String) -> ExtensionRecord? { records.first { $0.id == id } }

    private func update(_ id: String, _ change: (inout ExtensionRecord) -> Void) {
        guard let i = records.firstIndex(where: { $0.id == id }) else { return }
        change(&records[i])
        save()
    }

    // MARK: - Lifecycle

    /// Once signed in. Without any extension, nothing at all is loaded.
    func start() {
        guard !started else { return }
        started = true
        guard !records.isEmpty else { return }
        // The app died twice in a row while starting them: leave them off, the user decides.
        let launches = UserDefaults.standard.integer(forKey: Self.launchKey)
        if launches >= 2 {
            UserDefaults.standard.set(0, forKey: Self.launchKey)
            for i in records.indices { records[i].enabled = false }
            save()
            ToastCenter.shared.show("Extensions are paused: the app closed twice while starting them", systemImage: "puzzlepiece.extension")
        } else {
            UserDefaults.standard.set(launches + 1, forKey: Self.launchKey)
            Task {
                try? await Task.sleep(for: .seconds(6))
                UserDefaults.standard.set(0, forKey: Self.launchKey)
            }
        }
        for record in records { launch(record) }
        startWatching()
        Task { await refreshCatalog() }
    }

    /// Reads the package again from the disk and runs it.
    private func launch(_ record: ExtensionRecord) {
        hosts.removeValue(forKey: record.id)?.stop()
        problems[record.id] = nil
        do {
            let package = try ExtensionPackage(data: Data(contentsOf: Self.packageFile(record.id)))
            guard package.manifest.id == record.id else { throw ExtensionError("The package was changed.") }
            manifests[record.id] = package.manifest
            guard record.enabled else { return }
            if let block = catalog?.block(for: record.id, version: record.version) {
                throw ExtensionError(block.reason ?? "This extension was withdrawn from the catalog.")
            }
            let host = ExtensionHost(package: package, record: record)
            hosts[record.id] = host
            host.start()
        } catch {
            problems[record.id] = error.localizedDescription
        }
    }

    private func startWatching() {
        guard watchTask == nil else { return }
        pathMonitor.pathUpdateHandler = { path in
            let online = path.status == .satisfied
            let wifi = path.usesInterfaceType(.wifi) || path.usesInterfaceType(.wiredEthernet)
            let signature = "\(online)|\(wifi)|\(path.availableInterfaces.map(\.name))"
            Task { @MainActor in
                let store = ExtensionStore.shared
                guard store.lastPath != signature else { return }
                store.lastPath = signature
                store.hosts.values.forEach { $0.networkChanged(online: online, wifi: wifi) }
            }
        }
        pathMonitor.start(queue: DispatchQueue(label: "extensions.path"))
        watchTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(5))
                guard let self else { return }
                // An endless loop can't be interrupted, only left behind: turn it off for good.
                for host in Array(self.hosts.values) where host.busySeconds > 20 {
                    self.setEnabled(host.id, false)
                    self.problems[host.id] = "It stopped responding and was turned off. Restart Sonalex before turning it on again."
                }
            }
        }
    }

    // MARK: - Catalog

    /// The list, the withdrawn extensions, and the updates. At most every 6 hours unless asked.
    func refreshCatalog(force: Bool = false) async {
        guard force || Date().timeIntervalSince(lastCheck) > 6 * 3600 else { return }
        do {
            let request = URLRequest(url: Self.catalogURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
            let (data, response) = try await URLSession.shared.data(for: request)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw ExtensionError("The catalog doesn’t answer.") }
            catalog = try JSONDecoder().decode(ExtensionCatalog.self, from: data)
            catalogError = nil
            lastCheck = Date()
        } catch {
            catalogError = error.localizedDescription
            return
        }
        for record in records {
            if let block = catalog?.block(for: record.id, version: record.version), hosts[record.id] != nil {
                hosts.removeValue(forKey: record.id)?.stop()
                problems[record.id] = block.reason ?? "This extension was withdrawn from the catalog."
            }
        }
        await updateAll()
    }

    /// Extensions of the catalog that run on this device and aren't withdrawn.
    var available: [ExtensionCatalog.Entry] {
        (catalog?.extensions ?? []).filter {
            $0.platforms?.contains(Self.platform) ?? true && $0.api <= sonalexExtensionAPI
                && catalog?.block(for: $0.id, version: $0.version) == nil
        }
    }

    func update(for record: ExtensionRecord) -> ExtensionCatalog.Entry? {
        guard record.source == nil, let entry = available.first(where: { $0.id == record.id }),
              let new = ExtensionVersion(entry.version), let old = ExtensionVersion(record.version), new > old else { return nil }
        return entry
    }

    /// Installs the updates that ask for nothing new; the others wait for the user.
    private func updateAll() async {
        for record in records where record.enabled {
            guard let entry = update(for: record), let package = try? await download(entry),
                  let old = manifests[record.id], package.manifest.requests.isSubset(of: old.requests) else { continue }
            try? install(package, source: nil)
        }
    }

    // MARK: - Installing

    private func download(_ entry: ExtensionCatalog.Entry) async throws -> ExtensionPackage {
        guard let url = URL(string: entry.url, relativeTo: Self.catalogURL)?.absoluteURL, url.scheme == "https" else {
            throw ExtensionError("The address of this extension is wrong.")
        }
        let package = try await ExtensionPackage(data: fetch(url))
        // What was reviewed for the catalog, to the byte.
        guard package.hash == entry.sha256.lowercased() else {
            throw ExtensionError("The file doesn’t match the catalog. Nothing was installed.")
        }
        guard package.manifest.id == entry.id, package.manifest.version == entry.version else {
            throw ExtensionError("The file isn’t the one of the catalog. Nothing was installed.")
        }
        return package
    }

    private func fetch(_ url: URL) async throws -> Data {
        let request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw ExtensionError("Can’t download this extension.") }
        return data
    }

    /// Downloads an extension of the catalog, then shows what it asks for.
    func propose(_ entry: ExtensionCatalog.Entry) {
        prepare(entry.id) { Proposal(package: try await self.download(entry), source: nil) }
    }

    /// From any address (to try one's own, or one that isn't in the catalog).
    func propose(address: String) {
        prepare(address) {
            guard let url = URL(string: address.trimmingCharacters(in: .whitespacesAndNewlines)), let host = url.host(),
                  url.scheme == "https" || url.scheme == "http" && ExtensionHosts.isLocal(host) else {
                throw ExtensionError("This address isn’t valid (https://…).")
            }
            return Proposal(package: try await ExtensionPackage(data: self.fetch(url)), source: url.absoluteString)
        }
    }

    private func prepare(_ key: String, _ make: @escaping () async throws -> Proposal) {
        guard !busy.contains(key) else { return }
        busy.insert(key)
        Task {
            defer { busy.remove(key) }
            do {
                let proposal = try await make()
                guard proposal.package.manifest.runs(on: Self.platform) else {
                    throw ExtensionError("\(proposal.package.manifest.name) doesn’t run on this device.")
                }
                self.proposal = proposal
            } catch {
                ToastCenter.shared.error(error)
            }
        }
    }

    /// The user read what it asks for and agreed.
    func accept(_ proposal: Proposal) {
        self.proposal = nil
        do {
            try install(proposal.package, source: proposal.source)
            ToastCenter.shared.show("\(proposal.package.manifest.name) Installed", systemImage: "puzzlepiece.extension")
        } catch {
            ToastCenter.shared.error(error)
        }
    }

    private func install(_ package: ExtensionPackage, source: String?) throws {
        let manifest = package.manifest
        let folder = Self.folder(manifest.id)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try package.raw.write(to: Self.packageFile(manifest.id), options: .atomic)
        if let i = records.firstIndex(where: { $0.id == manifest.id }) {
            records[i].version = manifest.version
            records[i].source = source
            records[i].enabled = true
            records[i].refused.formIntersection(manifest.requests)
            if !(manifest.hosts ?? []).contains("ask") { records[i].hosts = [] }
        } else {
            var record = ExtensionRecord(id: manifest.id, version: manifest.version, source: source)
            record.inTabBar = !(manifest.contributes?.pages ?? []).isEmpty && !records.contains(where: \.inTabBar)
            records.append(record)
        }
        save()
        if let record = record(manifest.id) { launch(record) }
        startWatching()
    }

    /// Development: the same address again.
    func reload(_ id: String) {
        guard let source = record(id)?.source, let url = URL(string: source), !busy.contains(id) else { return }
        busy.insert(id)
        Task {
            defer { busy.remove(id) }
            do {
                let package = try await ExtensionPackage(data: fetch(url))
                guard package.manifest.id == id else { throw ExtensionError("This address now has another extension.") }
                if let old = manifests[id], package.manifest.requests.isSubset(of: old.requests) {
                    try install(package, source: source)
                    ToastCenter.shared.show("Reloaded", systemImage: "arrow.clockwise")
                } else {
                    proposal = Proposal(package: package, source: source)
                }
            } catch { ToastCenter.shared.error(error) }
        }
    }

    func uninstall(_ id: String) {
        hosts.removeValue(forKey: id)?.stop()
        manifests[id] = nil
        problems[id] = nil
        records.removeAll { $0.id == id }
        save()
        ExtensionData(id: id).erase()
        try? FileManager.default.removeItem(at: Self.folder(id))
    }

    // MARK: - Choices of the user

    func setEnabled(_ id: String, _ on: Bool) {
        update(id) { $0.enabled = on }
        if on {
            if let record = record(id) { launch(record) }
        } else {
            problems[id] = nil
            hosts.removeValue(forKey: id)?.stop()
        }
    }

    func setAllowed(_ id: String, _ request: String, _ allowed: Bool) {
        update(id) { if allowed { $0.refused.remove(request) } else { $0.refused.insert(request) } }
        if let record = record(id) { hosts[id]?.apply(record) }
    }

    func allow(host: String, for id: String) {
        update(id) { if !$0.hosts.contains(host) { $0.hosts.append(host) } }
        if let record = record(id) { hosts[id]?.apply(record) }
    }

    func forget(host: String, for id: String) {
        update(id) { $0.hosts.removeAll { $0 == host } }
        if let record = record(id) { hosts[id]?.apply(record) }
    }

    /// The tab bar only has room for one.
    func setInTabBar(_ id: String, _ on: Bool) {
        for i in records.indices { records[i].inTabBar = on && records[i].id == id }
        save()
    }

    // MARK: - What they add to the app

    /// Running extensions, in the order they were installed.
    private var running: [ExtensionHost] { records.compactMap { hosts[$0.id] } }

    private func pages(of host: ExtensionHost) -> [PageRef] {
        (host.manifest.contributes?.pages ?? []).compactMap { page in
            guard let state = host.pages[page.id], state.visible else { return nil }
            return PageRef(ext: host.id, page: page.id, title: state.title, icon: state.icon)
        }
    }

    var pages: [PageRef] { running.flatMap { pages(of: $0) } }

    var tabPage: PageRef? {
        records.first(where: \.inTabBar).flatMap { hosts[$0.id] }.flatMap { pages(of: $0).first }
    }

    struct ButtonRef: Identifiable, Equatable {
        let ext: String
        let button: String
        let state: ExtensionHost.ButtonState
        var id: String { ext + "/" + button }
    }

    var playerButtons: [ButtonRef] {
        running.flatMap { host in
            (host.manifest.contributes?.playerButtons ?? []).compactMap { button in
                guard let state = host.buttons[button.id], state.visible else { return nil }
                return ButtonRef(ext: host.id, button: button.id, state: state)
            }
        }
    }

    struct MenuRef: Identifiable {
        let host: ExtensionHost
        let item: ExtensionManifest.MenuItem
        var id: String { host.id + "/" + item.id }
    }

    func menuItems(for item: Item) -> [MenuRef] {
        guard !hosts.isEmpty, let kind = Self.kind(item) else { return [] }
        return running.flatMap { host in
            (host.manifest.contributes?.menuItems ?? []).filter { $0.on.contains(kind) }.map { MenuRef(host: host, item: $0) }
        }
    }

    struct SectionRef: Identifiable {
        let host: ExtensionHost
        let section: ExtensionManifest.Section
        var id: String { host.id + "/" + section.id }
    }

    func sections(on place: String) -> [SectionRef] {
        running.flatMap { host in
            (host.manifest.contributes?.sections ?? [])
                .filter { $0.on.contains(place) && !host.hiddenSections.contains($0.id) }
                .map { SectionRef(host: host, section: $0) }
        }
    }

    var overlays: [ExtensionHost] {
        running.filter { $0.manifest.contributes?.overlay != nil && $0.granted.contains(.overlay) }
    }

    /// The light along the bottom of the screen; the last extension to ask for it has it.
    var glow: [Color]? { running.last { $0.glow != nil }?.glow }

    static func kind(_ item: Item) -> String? {
        switch item.type {
        case ItemKind.song: "song"
        case ItemKind.album: "album"
        case ItemKind.artist: "artist"
        case ItemKind.playlist: "playlist"
        default: nil
        }
    }

    // MARK: - Links

    /// `sonalex://extension/install?url=https://…` (shows what it asks for first) and
    /// `sonalex://extension/<id>?…`, given to the extension (the end of a web sign-in…).
    func open(_ url: URL, _ params: [String: String]) {
        let target = url.pathComponents.filter { $0 != "/" }.first ?? ""
        if target == "install" {
            if let address = params["url"] { propose(address: address) }
            else if let id = params["id"] {
                Task {
                    await refreshCatalog(force: true)
                    if let entry = available.first(where: { $0.id == id }) { propose(entry) }
                }
            }
        } else {
            hosts[target]?.send("url", ["url": url.absoluteString, "params": params])
        }
    }
}

// MARK: - An extension's own data

/// Storage (a JSON file) and secrets (the keychain) of one extension. Erased with it.
@MainActor
final class ExtensionData {
    private let id: String
    private var values: [String: Any]
    private let file: URL
    private static let limit = 5 << 20

    init(id: String) {
        self.id = id
        file = ExtensionStore.folder(id).appendingPathComponent("data.json")
        values = (try? Data(contentsOf: file)).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
    }

    func value(_ key: String) -> Any? { values[key] }

    func set(_ key: String, _ value: Any?) throws {
        var next = values
        if let value, !(value is NSNull) { next[key] = value } else { next[key] = nil }
        guard let data = try? JSONSerialization.data(withJSONObject: next), data.count <= Self.limit else {
            throw ExtensionError("The storage is full (5 MB).", code: "quota")
        }
        values = next
        try data.write(to: file, options: .atomic)
    }

    func erase() {
        values = [:]
        SecItemDelete([kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service] as CFDictionary)
        #if targetEnvironment(macCatalyst)
        // The Mac deletes one item at a time.
        while SecItemDelete([kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service] as CFDictionary) == errSecSuccess {}
        #endif
    }

    private var service: String { "com.alexgarin.sonalex.extension." + id }

    func secret(_ key: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: key,
            kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var out: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    func setSecret(_ key: String, _ value: String?) {
        let base: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: key,
        ]
        SecItemDelete(base as CFDictionary)
        guard let value, !value.isEmpty else { return }
        var add = base
        add[kSecValueData as String] = Data(value.utf8)
        // Readable while the phone is locked: the music, and the extensions with it, go on.
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        SecItemAdd(add as CFDictionary, nil)
    }
}
