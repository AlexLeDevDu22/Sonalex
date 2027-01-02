import SwiftUI

/// The extensions: the ones installed, and the catalog.
struct ExtensionsView: View {
    private var store: ExtensionStore { .shared }
    @State private var search = ""
    @State private var addingAddress = false
    @State private var address = ""
    @State private var loading = false

    private var found: [ExtensionCatalog.Entry] {
        let words = search.searchFolded.split(separator: " ")
        return store.available.filter { entry in
            guard store.record(entry.id) == nil else { return false }
            let text = [entry.name, entry.description ?? "", entry.author?.name ?? ""].joined(separator: " ").searchFolded
            return words.allSatisfy { text.contains($0) }
        }
    }

    var body: some View {
        List {
            if !store.records.isEmpty, search.isEmpty {
                Section("Installed") {
                    ForEach(store.records) { record in
                        NavigationLink(value: Route.extensionDetail(record.id)) { InstalledRow(record: record) }
                    }
                }
            }
            Section {
                ForEach(found) { entry in
                    HStack(spacing: 14) {
                        ExtensionIcon(icon: entry.icon, size: 52)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(entry.name).font(.headline)
                            if let description = entry.description {
                                Text(description).font(.subheadline).foregroundStyle(.secondary).lineLimit(3)
                            }
                            if let author = entry.author?.name { Text(author).font(.caption).foregroundStyle(.tertiary) }
                        }
                        Spacer(minLength: 8)
                        GetButton(title: "Get", busy: store.busy.contains(entry.id)) { store.propose(entry) }
                    }
                    .padding(.vertical, 6)
                }
                if found.isEmpty {
                    if store.catalog == nil, let error = store.catalogError {
                        Text(error).foregroundStyle(.secondary)
                        Button("Try Again") { Task { await reload() } }
                    } else if loading {
                        ProgressView().frame(maxWidth: .infinity)
                    } else {
                        Text(search.isEmpty ? "You have every extension of the catalog." : "No extension found.").foregroundStyle(.secondary)
                    }
                }
            } header: {
                Text("Catalog")
            } footer: {
                Text("Extensions are made by the community. Each one only gets what you agree to when installing it; your password and your Jellyfin session are never among them.")
            }
            Section {
                Button { addingAddress = true } label: { Label("Add from an Address…", systemImage: "link") }
                Link(destination: ExtensionStore.guideURL) { Label("Make an Extension", systemImage: "hammer") }
            }
        }
        .navigationTitle("Extensions")
        .searchable(text: $search, prompt: "Search Extensions")
        .refreshable { await reload() }
        .task { await reload() }
        .alert("Add from an Address", isPresented: $addingAddress) {
            TextField("https://…", text: $address)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            Button("Cancel", role: .cancel) {}
            Button("Continue") { store.propose(address: address) }
        } message: {
            Text("The address of a .sonalexext file. Nobody has reviewed it: only continue if you trust its author.")
        }
    }

    private func reload() async {
        loading = true
        await store.refreshCatalog(force: true)
        loading = false
    }
}

private struct InstalledRow: View {
    let record: ExtensionRecord
    private var store: ExtensionStore { .shared }

    var body: some View {
        let manifest = store.manifests[record.id]
        HStack(spacing: 14) {
            ExtensionIcon(icon: manifest?.icon, package: store.hosts[record.id]?.package, size: 40)
                .opacity(record.enabled ? 1 : 0.5)
            VStack(alignment: .leading, spacing: 2) {
                Text(manifest?.name ?? record.id).font(.headline)
                if let problem = store.problems[record.id] {
                    Text(problem).font(.caption).foregroundStyle(.red).lineLimit(2)
                } else {
                    Text(status).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .padding(.vertical, 2)
    }

    private var status: String {
        if !record.enabled { return "Off" }
        if store.update(for: record) != nil { return "Update available" }
        return "Version \(record.version)"
    }
}

private struct GetButton: View {
    let title: String
    let busy: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ZStack {
                Text(title).font(.subheadline.bold()).opacity(busy ? 0 : 1)
                if busy { ProgressView().controlSize(.small) }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 6)
            .foregroundStyle(Color.appAccent)
            .background(Color(.tertiarySystemFill), in: Capsule())
        }
        .buttonStyle(.plain)
        .disabled(busy)
    }
}

/// An SF Symbol on a gradient, or the picture of the package.
struct ExtensionIcon: View {
    let icon: ExtensionManifest.Icon?
    var package: ExtensionPackage?
    var size: CGFloat = 52

    var body: some View {
        let colors = (icon?.colors ?? []).compactMap { Color(extensionHex: $0) }
        ZStack {
            if let image = icon?.image.flatMap({ package?.files[$0] }).flatMap(UIImage.init(data:)) {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                LinearGradient(colors: colors.isEmpty ? [.appAccent, .appAccent.opacity(0.7)] : colors,
                               startPoint: .topLeading, endPoint: .bottomTrailing)
                Image(systemName: icon?.symbol ?? "puzzlepiece.extension.fill")
                    .font(.system(size: size * 0.44, weight: .semibold))
                    .foregroundStyle(.white)
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: size * 0.23, style: .continuous))
        .accessibilityHidden(true)
    }
}

// MARK: - One extension

/// Settings, permissions and removal of an installed extension.
struct ExtensionDetailView: View {
    let id: String
    private var store: ExtensionStore { .shared }
    @Environment(AppRouter.self) private var router
    @State private var confirmRemoval = false

    var body: some View {
        if let record = store.record(id) {
            let manifest = store.manifests[id]
            List {
                header(record, manifest)
                if let host = store.hosts[id] {
                    pages(host, record)
                    if let settings = manifest?.contributes?.settings, !settings.isEmpty {
                        ExtensionSettingsSection(host: host, settings: settings)
                    }
                }
                if let manifest { permissions(record, manifest) }
                about(record, manifest)
                Section {
                    Button("Remove Extension", role: .destructive) { confirmRemoval = true }
                }
            }
            .navigationTitle(manifest?.name ?? id)
            .navigationBarTitleDisplayMode(.inline)
            .confirmationDialog("Remove “\(manifest?.name ?? id)”?", isPresented: $confirmRemoval, titleVisibility: .visible) {
                Button("Remove", role: .destructive) { store.uninstall(id) }
            } message: {
                Text("Its settings and everything it saved on this device are erased.")
            }
        } else {
            ContentUnavailableView("Extension Removed", systemImage: "puzzlepiece.extension")
        }
    }

    private func header(_ record: ExtensionRecord, _ manifest: ExtensionManifest?) -> some View {
        Section {
            HStack(spacing: 16) {
                ExtensionIcon(icon: manifest?.icon, package: store.hosts[id]?.package, size: 64)
                VStack(alignment: .leading, spacing: 3) {
                    Text(manifest?.name ?? id).font(.title3.bold())
                    if let author = manifest?.author?.name { Text(author).font(.subheadline).foregroundStyle(.secondary) }
                    Text("Version \(record.version)").font(.caption).foregroundStyle(.tertiary)
                }
            }
            .padding(.vertical, 4)
            if let description = manifest?.description { Text(description).font(.subheadline) }
            if let problem = store.problems[id] {
                Label(problem, systemImage: "exclamationmark.triangle.fill").font(.subheadline).foregroundStyle(.red)
            }
            Toggle("On", isOn: Binding(get: { record.enabled }, set: { store.setEnabled(id, $0) })).tint(.appAccent)
            if let entry = store.update(for: record) {
                Button("Update to \(entry.version)") { store.propose(entry) }.disabled(store.busy.contains(id))
            }
            if record.source != nil {
                Button("Reload from Its Address") { store.reload(id) }.disabled(store.busy.contains(id))
            }
        }
    }

    @ViewBuilder private func pages(_ host: ExtensionHost, _ record: ExtensionRecord) -> some View {
        // Even the ones it hides for now (a device that isn't there…): always within reach here.
        let pages = host.manifest.contributes?.pages ?? []
        if !pages.isEmpty {
            Section {
                ForEach(pages, id: \.id) { page in
                    NavigationLink(value: Route.extensionPage(extension: id, page: page.id)) {
                        Label(host.pages[page.id]?.title ?? page.title, systemImage: host.pages[page.id]?.icon ?? "puzzlepiece.extension")
                    }
                }
                #if !targetEnvironment(macCatalyst)
                Toggle("Show in the Tab Bar", isOn: Binding(get: { record.inTabBar }, set: { store.setInTabBar(id, $0) }))
                    .tint(.appAccent)
                #endif
            }
        }
    }

    @ViewBuilder private func permissions(_ record: ExtensionRecord, _ manifest: ExtensionManifest) -> some View {
        let permissions = manifest.knownPermissions
        let hosts = manifest.hosts ?? []
        if !permissions.isEmpty || !hosts.isEmpty {
            Section("Permissions") {
                ForEach(permissions) { permission in
                    allowed(permission.rawValue, record) {
                        PermissionLabel(symbol: permission.symbol, title: permission.title, detail: permission.detail)
                    }
                }
                ForEach(hosts, id: \.self) { host in
                    allowed("host:" + host, record) {
                        PermissionLabel(symbol: "network", title: "Connect to the network", detail: ExtensionHosts.explain(host))
                    }
                }
                ForEach(record.hosts, id: \.self) { host in
                    PermissionLabel(symbol: "link", title: host, detail: "You allowed this address.")
                        .swipeActions { Button("Forget", role: .destructive) { store.forget(host: host, for: id) } }
                        .contextMenu { Button("Forget This Address", role: .destructive) { store.forget(host: host, for: id) } }
                }
            }
        }
    }

    private func allowed<L: View>(_ request: String, _ record: ExtensionRecord, @ViewBuilder label: () -> L) -> some View {
        Toggle(isOn: Binding(get: { !record.refused.contains(request) }, set: { store.setAllowed(id, request, $0) }), label: label)
            .tint(.appAccent)
    }

    private func about(_ record: ExtensionRecord, _ manifest: ExtensionManifest?) -> some View {
        Section {
            if let page = manifest?.homepage.flatMap(URL.init(string:)), page.scheme == "https" {
                Link(destination: page) { Label("Website", systemImage: "safari") }
            }
            if let report = ExtensionReport.url(id, record.version) {
                Link(destination: report) { Label("Report a Problem", systemImage: "exclamationmark.bubble") }
            }
            if let host = store.hosts[id] {
                NavigationLink { ExtensionLogView(host: host) } label: { Label("Log", systemImage: "text.alignleft") }
            }
        } footer: {
            Text(record.source.map { "Installed from \($0). Nobody has reviewed it." } ?? "From the Sonalex catalog.")
        }
    }
}

enum ExtensionReport {
    /// A prefilled GitHub issue.
    static func url(_ id: String, _ version: String) -> URL? {
        var c = URLComponents(url: AppInfo.repository.appendingPathComponent("issues/new"), resolvingAgainstBaseURL: false)
        c?.queryItems = [URLQueryItem(name: "title", value: "Extension \(id) \(version): "), URLQueryItem(name: "labels", value: "extension")]
        return c?.url
    }
}

private struct PermissionLabel: View {
    let symbol: String
    let title: String
    let detail: String

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: symbol)
                .font(.body.weight(.medium))
                .foregroundStyle(Color.appAccent)
                .frame(width: 26)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.subheadline.weight(.semibold))
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
    }
}

/// The manifest's settings, drawn by the app.
private struct ExtensionSettingsSection: View {
    let host: ExtensionHost
    let settings: [ExtensionManifest.Setting]
    @State private var values: [String: Any] = [:]

    var body: some View {
        Section("Settings") {
            ForEach(settings, id: \.key) { setting in
                VStack(alignment: .leading, spacing: 6) {
                    control(setting)
                    if let detail = setting.detail { Text(detail).font(.caption).foregroundStyle(.secondary) }
                }
            }
        }
        .onAppear { values = host.settings() }
    }

    private func set(_ key: String, _ value: Any) {
        values[key] = value
        host.setSetting(key, value)
    }

    @ViewBuilder private func control(_ setting: ExtensionManifest.Setting) -> some View {
        let key = setting.key
        let text = Binding(get: { values[key].map { $0 is NSNull ? "" : "\($0)" } ?? "" }, set: { set(key, $0) })
        switch setting.type {
        case "toggle":
            Toggle(setting.title, isOn: Binding(get: { values[key] as? Bool ?? false }, set: { set(key, $0) })).tint(.appAccent)
        case "select":
            Picker(setting.title, selection: text) {
                ForEach(setting.options ?? [], id: \.value) { Text($0.title).tag($0.value) }
            }
        case "slider":
            let low = setting.min ?? 0, high = max(setting.max ?? 1, low + 0.001)
            Text(setting.title)
            Slider(value: Binding(get: { min(max(values[key] as? Double ?? low, low), high) }, set: { set(key, $0) }), in: low...high)
                .tint(.appAccent)
        case "number":
            LabeledContent(setting.title) {
                TextField(setting.placeholder ?? "0", value: Binding(get: { values[key] as? Double ?? 0 }, set: { set(key, $0) }), format: .number)
                    .multilineTextAlignment(.trailing)
                    .keyboardType(.decimalPad)
            }
        case "secret":
            LabeledContent(setting.title) { SecureField(setting.placeholder ?? "", text: text).multilineTextAlignment(.trailing) }
        default:
            LabeledContent(setting.title) {
                TextField(setting.placeholder ?? "", text: text)
                    .multilineTextAlignment(.trailing)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
            }
        }
    }
}

private struct ExtensionLogView: View {
    let host: ExtensionHost

    var body: some View {
        List(host.logs.reversed()) { line in
            VStack(alignment: .leading, spacing: 2) {
                Text(line.date, format: .dateTime.hour().minute().second()).font(.caption2).foregroundStyle(.tertiary)
                Text(line.text)
                    .font(.caption.monospaced())
                    .foregroundStyle(line.level == "error" ? Color.red : line.level == "warn" ? .orange : .primary)
                    .textSelection(.enabled)
            }
        }
        .listStyle(.plain)
        .overlay {
            if host.logs.isEmpty {
                ContentUnavailableView("Nothing Yet", systemImage: "text.alignleft",
                                       description: Text("What the extension writes with console.log, and its errors."))
            }
        }
        .navigationTitle("Log")
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - Agreement

/// What an extension asks for, before anything of it runs.
private struct ExtensionInstallSheet: View {
    let proposal: ExtensionStore.Proposal
    @Environment(\.dismiss) private var dismiss
    private var store: ExtensionStore { .shared }

    var body: some View {
        let manifest = proposal.package.manifest
        let updating = store.record(manifest.id) != nil
        NavigationStack {
            ScrollView {
                VStack(spacing: 22) {
                    VStack(spacing: 10) {
                        ExtensionIcon(icon: manifest.icon, package: proposal.package, size: 84)
                        Text(manifest.name).font(.title2.bold())
                        Text([manifest.author?.name, "version \(manifest.version)"].compactMap { $0 }.joined(separator: ", "))
                            .font(.subheadline).foregroundStyle(.secondary)
                        if let description = manifest.description { Text(description).font(.subheadline).multilineTextAlignment(.center) }
                    }
                    if let source = proposal.source {
                        Label("Not from the catalog: nobody has reviewed it. Only install it if you trust \(URL(string: source)?.host() ?? "its author").",
                              systemImage: "exclamationmark.triangle.fill")
                            .font(.footnote)
                            .foregroundStyle(.orange)
                            .padding(14)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }
                    VStack(alignment: .leading, spacing: 14) {
                        if manifest.requests.isEmpty {
                            PermissionLabel(symbol: "checkmark.shield", title: "No permission needed", detail: "It only shows its own pages.")
                        } else {
                            Text("It will be able to").font(.headline)
                        }
                        ForEach(manifest.knownPermissions) { PermissionLabel(symbol: $0.symbol, title: $0.title, detail: $0.detail) }
                        ForEach(manifest.hosts ?? [], id: \.self) {
                            PermissionLabel(symbol: "network", title: "Connect to the network", detail: ExtensionHosts.explain($0))
                        }
                        if let services = manifest.bonjour, !services.isEmpty {
                            PermissionLabel(symbol: "bonjour", title: "Look for devices nearby", detail: services.joined(separator: ", "))
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    Text("You can take back each permission, or remove the extension, at any time.")
                        .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
                }
                .padding(24)
            }
            .safeAreaInset(edge: .bottom) {
                Button { store.accept(proposal) } label: {
                    Text(updating ? "Update" : "Install").font(.headline).frame(maxWidth: .infinity).frame(height: 50)
                        .foregroundStyle(.white)
                        .background(Color.appAccent, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
                .buttonStyle(PressableStyle(scale: 0.97))
                .padding(.horizontal, 24)
                .padding(.vertical, 12)
                .background(.bar)
            }
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
        .presentationDetents([.large])
    }
}

extension View {
    /// Shows the agreement sheet, from wherever the installation was asked. For the root views.
    func extensionInstaller() -> some View {
        sheet(item: Binding(get: { ExtensionStore.shared.proposal }, set: { ExtensionStore.shared.proposal = $0 })) {
            ExtensionInstallSheet(proposal: $0).tint(.appAccent)
        }
    }
}
