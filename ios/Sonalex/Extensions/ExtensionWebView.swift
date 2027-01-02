import SwiftUI
import UIKit
import WebKit

// The pages of the extensions: HTML shown in a WKWebView with nothing but the package's own files
// and the `sonalex` object. No cookies, no storage, no navigation, no address outside the manifest.

/// Serves a package's files as sonalex-ext://<extension>/<file>.
private final class ExtensionFiles: NSObject, WKURLSchemeHandler {
    static let scheme = "sonalex-ext"
    private let package: ExtensionPackage
    private let policy: String

    init(package: ExtensionPackage) {
        self.package = package
        // Pictures and sounds may come straight from the addresses of the manifest; everything else
        // goes through the app (`sonalex.net`), which checks each one.
        let remote = (package.manifest.hosts ?? []).filter { $0.hasPrefix("https://") }
            .map { $0 == "https://*" ? "https:" : $0 }.joined(separator: " ")
        policy = ["default-src 'self'", "script-src 'self' 'unsafe-inline'", "style-src 'self' 'unsafe-inline'",
                  "img-src 'self' data: blob: \(remote)", "media-src 'self' data: blob: \(remote)", "font-src 'self' data:",
                  "connect-src 'self'", "frame-src 'none'", "worker-src 'none'", "object-src 'none'", "base-uri 'none'", "form-action 'none'"]
            .joined(separator: "; ")
    }

    func webView(_ webView: WKWebView, start task: WKURLSchemeTask) {
        guard let url = task.request.url else { return }
        let name = url.path(percentEncoded: false).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let data = name == "sonalex.css" ? ExtensionScript.style : package.files[name]
        let response = HTTPURLResponse(url: url, statusCode: data == nil ? 404 : 200, httpVersion: "HTTP/1.1", headerFields: [
            "Content-Type": ExtensionPackage.mimeType(name), "Content-Length": "\(data?.count ?? 0)",
            "Content-Security-Policy": policy, "Cache-Control": "no-store", "X-Content-Type-Options": "nosniff",
            "Referrer-Policy": "no-referrer",
        ])
        if let response { task.didReceive(response) }
        task.didReceive(data ?? Data())
        task.didFinish()
    }

    func webView(_ webView: WKWebView, stop task: WKURLSchemeTask) {}
}

/// The user content controller keeps its handler alive: this one only points to the page.
private final class WeakMessageHandler: NSObject, WKScriptMessageHandler {
    weak var page: ExtensionPageController?
    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.frameInfo.isMainFrame, let json = message.body as? String else { return }
        page?.received(json)
    }
}

/// One open page of an extension.
@MainActor
final class ExtensionPageController: NSObject, ExtensionClient, WKNavigationDelegate, WKUIDelegate {
    nonisolated let clientId: Int
    let webView: WKWebView
    private weak var host: ExtensionHost?
    private let messages = WeakMessageHandler()
    var onHeight: ((CGFloat) -> Void)?
    private var closed = false

    /// `kind`: page, section or overlay.
    init(host: ExtensionHost, file: String, kind: String, item: Item?, inspectable: Bool) {
        self.host = host
        clientId = ExtensionHost.newClientId()
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.setURLSchemeHandler(ExtensionFiles(package: host.package), forURLScheme: ExtensionFiles.scheme)
        configuration.allowsInlineMediaPlayback = true
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        let info = host.info(kind: kind, client: clientId, item: item)
        let prelude = ExtensionScript.prelude(info: info, post: "(m) => webkit.messageHandlers.sonalex.postMessage(m)")
            + "\ndocument.documentElement.dataset.kind = \(ExtensionScript.jsonString(kind));"
            + "\ndocument.documentElement.dataset.platform = \(ExtensionScript.jsonString(ExtensionStore.platform));"
        configuration.userContentController.addUserScript(
            WKUserScript(source: prelude, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        // In the frames a page makes too: a direct connection would go around the addresses.
        configuration.userContentController.addUserScript(
            WKUserScript(source: "for (const n of ['RTCPeerConnection', 'webkitRTCPeerConnection', 'RTCDataChannel', 'WebTransport']) { try { Object.defineProperty(window, n, { value: undefined, configurable: false }); } catch {} }",
                         injectionTime: .atDocumentStart, forMainFrameOnly: false))
        configuration.userContentController.add(messages, name: "sonalex")
        webView = WKWebView(frame: .zero, configuration: configuration)
        super.init()
        messages.page = self
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.isOpaque = false
        webView.backgroundColor = .clear
        webView.scrollView.backgroundColor = .clear
        webView.allowsLinkPreview = false
        webView.allowsBackForwardNavigationGestures = false
        webView.isInspectable = inspectable
        if kind != "page" { webView.scrollView.isScrollEnabled = false }
        if kind == "overlay" { webView.isUserInteractionEnabled = false }
        host.connect(self)
        if let url = URL(string: "\(ExtensionFiles.scheme)://\(host.id)/\(file)") { webView.load(URLRequest(url: url)) }
    }

    func received(_ json: String) { host?.receive(json, from: clientId) }

    nonisolated func deliver(_ json: String) {
        MainActor.assumeIsolated {
            webView.callAsyncJavaScript("__sonalex(message)", arguments: ["message": json], in: nil, in: .page, completionHandler: nil)
        }
    }

    func setHeight(_ height: Double) { onHeight?(min(max(height, 0), 4000)) }

    func close() {
        guard !closed else { return }
        closed = true
        host?.disconnect(clientId)
        webView.configuration.userContentController.removeAllUserScripts()
        webView.configuration.userContentController.removeScriptMessageHandler(forName: "sonalex")
        webView.stopLoading()
    }

    // MARK: Staying inside

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
        let url = action.request.url
        if url?.scheme == ExtensionFiles.scheme, url?.host() == host?.id {
            decisionHandler(.allow)
            return
        }
        decisionHandler(.cancel)
        // A link opens in the browser.
        if action.navigationType == .linkActivated, let url, let host {
            Task { _ = try? await host.openInBrowser(url) }
        }
    }

    func webView(_ webView: WKWebView, requestMediaCapturePermissionFor origin: WKSecurityOrigin, initiatedByFrame frame: WKFrameInfo,
                 type: WKMediaCaptureType, decisionHandler: @escaping @MainActor (WKPermissionDecision) -> Void) {
        decisionHandler(.deny)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { webView.reload() }

    // alert(), confirm() and prompt() of the page: answered like the API's, with the extension's name.
    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo,
                 completionHandler: @escaping @MainActor () -> Void) {
        let name = host?.manifest.name ?? ""
        Task {
            _ = await ExtensionDialogs.confirm(name, ["message": message])
            completionHandler()
        }
    }

    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo,
                 completionHandler: @escaping @MainActor (Bool) -> Void) {
        let name = host?.manifest.name ?? ""
        Task { completionHandler(await ExtensionDialogs.confirm(name, ["message": message])) }
    }
}

extension ExtensionScript {
    static func jsonString(_ text: String) -> String {
        (try? JSONEncoder().encode(text)).map { String(decoding: $0, as: UTF8.self) } ?? "\"\""
    }
}

// MARK: - In SwiftUI

private struct ExtensionWebView: UIViewRepresentable {
    let host: ExtensionHost
    let file: String
    let kind: String
    var item: Item?
    var onHeight: ((CGFloat) -> Void)?

    func makeCoordinator() -> ExtensionPageController {
        let inspectable = ExtensionStore.shared.record(host.id)?.source != nil
        return ExtensionPageController(host: host, file: file, kind: kind, item: item, inspectable: inspectable)
    }

    func makeUIView(context: Context) -> WKWebView {
        context.coordinator.onHeight = onHeight
        return context.coordinator.webView
    }

    func updateUIView(_ view: WKWebView, context: Context) { context.coordinator.onHeight = onHeight }

    static func dismantleUIView(_ view: WKWebView, coordinator: ExtensionPageController) { coordinator.close() }
}

/// A full page: a tab, an entry of the Mac's sidebar, or pushed from the library.
struct ExtensionPageView: View {
    let ext: String
    let page: String
    private var store: ExtensionStore { .shared }

    var body: some View {
        if let host = store.hosts[ext], let declared = host.manifest.contributes?.pages?.first(where: { $0.id == page }) {
            ExtensionWebView(host: host, file: declared.file, kind: "page")
                .onAppear { host.pageVisible(page, true) }
                .onDisappear { host.pageVisible(page, false) }
                // Turned off and on, or updated: another host, so another page.
                .id(ObjectIdentifier(host))
                .ignoresSafeArea(.container, edges: .bottom)
                .navigationTitle(host.pages[page]?.title ?? declared.title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        NavigationLink(value: Route.extensionDetail(ext)) { Image(systemName: "gearshape") }
                            .help("Extension Settings")
                    }
                }
        } else {
            ContentUnavailableView("Extension Unavailable", systemImage: "puzzlepiece.extension",
                                   description: Text(store.problems[ext] ?? "It was turned off or removed."))
        }
    }
}

/// What the extensions add inside the app's pages (home, artist, album, playlist).
struct ExtensionSections: View {
    let place: String
    var item: Item?

    var body: some View {
        ForEach(ExtensionStore.shared.sections(on: place)) { ref in
            ExtensionSectionView(ref: ref, item: item)
                .id("\(ref.id)|\(ObjectIdentifier(ref.host).hashValue)|\(item?.id ?? "")")
        }
    }
}

private struct ExtensionSectionView: View {
    let ref: ExtensionStore.SectionRef
    let item: Item?
    @State private var height: CGFloat = 1

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let title = ref.section.title, height > 1 { SectionHeader(title: title) }
            ExtensionWebView(host: ref.host, file: ref.section.file, kind: "section", item: item) { new in
                // An empty section takes no room.
                withAnimation(.easeOut(duration: 0.2)) { height = max(new, 1) }
            }
            .frame(height: height)
        }
    }
}

/// Transparent pages above the app. Touches go through.
struct ExtensionOverlays: View {
    var body: some View {
        ZStack {
            ForEach(ExtensionStore.shared.overlays) { host in
                if let overlay = host.manifest.contributes?.overlay {
                    ExtensionWebView(host: host, file: overlay.file, kind: "overlay")
                        .id(ObjectIdentifier(host))
                }
            }
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// The extensions' buttons in the player. Past two, they share one menu.
struct ExtensionPlayerButtons: View {
    enum Style { case nowPlaying, bar }
    var style: Style = .nowPlaying

    var body: some View {
        let buttons = ExtensionStore.shared.playerButtons
        if buttons.count > 2 {
            Menu {
                ForEach(buttons) { ref in
                    Button { tap(ref) } label: {
                        Label(ref.state.title, systemImage: ref.state.active ? "checkmark" : ref.state.icon)
                    }
                }
            } label: {
                icon("puzzlepiece.extension", active: buttons.contains(where: \.state.active))
            }
            .accessibilityLabel("Extensions")
        } else {
            ForEach(buttons) { ref in
                Button { tap(ref) } label: { icon(ref.state.icon, active: ref.state.active) }
                    .buttonStyle(PressableStyle(scale: 0.88))
                    .sensoryFeedback(.impact(weight: .medium), trigger: ref.state.active)
                    .help(ref.state.title)
                    .accessibilityLabel(ref.state.title)
                    .accessibilityAddTraits(ref.state.active ? .isSelected : [])
                    .transition(.scale.combined(with: .opacity))
            }
        }
    }

    private func tap(_ ref: ExtensionStore.ButtonRef) { ExtensionStore.shared.hosts[ref.ext]?.tapped(button: ref.button) }

    @ViewBuilder private func icon(_ name: String, active: Bool) -> some View {
        switch style {
        case .nowPlaying:
            Image(systemName: name)
                .font(.system(size: 19, weight: .medium))
                .foregroundStyle(active ? Color.black.opacity(0.75) : Color.white.opacity(0.75))
                .frame(width: 40, height: 40)
                .background(Circle().fill(.white.opacity(active ? 0.9 : 0)))
                .symbolEffect(.bounce, value: active)
        case .bar:
            Image(systemName: name)
                .foregroundStyle(active ? Color.appAccent : .secondary)
                .frame(width: 30, height: 30)
                .background(RoundedRectangle(cornerRadius: 7).fill(active ? Color.appAccent.opacity(0.15) : .clear))
        }
    }
}
