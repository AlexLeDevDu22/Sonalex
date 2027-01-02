import SwiftUI
import WebKit
import XCTest
@testable import Sonalex

/// The extensions in the real app, in the simulator: installed, running, their pages open, talking to
/// a stand-in for the Mac (`node ios/Tests/app/mock-mac.js 18787`).
@MainActor
final class ExtensionTests: XCTestCase {
    private static let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    private static let mac = "http://127.0.0.1:18787"
    private let store = ExtensionStore.shared
    private var shownPage: WKWebView?

    override func tearDown() async throws {
        for record in store.records { store.uninstall(record.id) }
    }

    // MARK: Helpers

    private func until(_ what: String, seconds: Double = 45, _ condition: () async throws -> Bool) async throws {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            if try await condition() { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        let logs = store.hosts.values.flatMap(\.logs).map(\.text).joined(separator: " | ")
        // What the Mac's stand-in was asked, and what the page shows: GitHub only keeps this line.
        let asked = ((try? await stats())?["requests"] as? [String])?.suffix(6).joined(separator: " ") ?? "no stand-in"
        var screen = ""
        if let page = shownPage {
            screen = (try? await js(page, "return document.readyState + ' ' + document.body.innerText.replace(/\\s+/g, ' ').slice(0, 200)") as? String) ?? "the page doesn't answer"
        }
        XCTFail("Timeout: \(what). Asked: \(asked). Page: \(screen). Log: \(logs)")
        throw CancellationError()
    }

    private func install(_ manifest: [String: Any], _ files: [String: String]) throws -> ExtensionHost {
        var full: [String: Any] = ["name": "Test", "version": "1.0.0", "api": 1]
        full.merge(manifest) { _, new in new }
        let data = try JSONSerialization.data(withJSONObject: ["format": 1, "manifest": full, "files": files.mapValues { ["text": $0] }])
        return try install(data)
    }

    private func install(_ data: Data) throws -> ExtensionHost {
        let package = try ExtensionPackage(data: data)
        store.accept(.init(package: package, source: nil))
        return try XCTUnwrap(store.hosts[package.manifest.id], store.problems[package.manifest.id] ?? "not running")
    }

    /// Puts a view on the screen and returns its web page.
    private func show<V: View>(_ view: V) async throws -> (UIWindow, WKWebView) {
        let window = showWindow(view)
        var found: WKWebView?
        try await until("the web page is on screen") {
            func search(_ v: UIView) -> WKWebView? { v as? WKWebView ?? v.subviews.lazy.compactMap(search).first }
            found = search(window)
            return found != nil && found?.isLoading == false && found?.url != nil
        }
        shownPage = found
        return (window, try XCTUnwrap(found))
    }

    private func showWindow<V: View>(_ view: V) -> UIWindow {
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        let window = scene.map(UIWindow.init(windowScene:)) ?? UIWindow(frame: UIScreen.main.bounds)
        window.rootViewController = UIHostingController(rootView: NavigationStack { view }.appEnvironment())
        window.makeKeyAndVisible()
        return window
    }

    private func js(_ page: WKWebView, _ code: String) async throws -> Any? {
        try await page.callAsyncJavaScript(code, arguments: [:], in: nil, contentWorld: .page)
    }

    private func logged(_ host: ExtensionHost, _ text: String) async throws {
        try await until("“\(text)” in the log") { host.logs.contains { $0.text.contains(text) } }
    }

    private func stats() async throws -> [String: Any] {
        let (data, _) = try await URLSession.shared.data(from: XCTUnwrap(URL(string: Self.mac + "/stats")))
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    // MARK: Tests

    func testPageAndBackgroundTalk() async throws {
        let host = try install([
            "id": "test.talk", "background": "b.js",
            "contributes": ["pages": [["id": "main", "title": "Main", "icon": "star", "file": "p.html"]],
                            "playerButtons": [["id": "go", "title": "Go", "icon": "bolt", "activeIcon": "bolt.fill"]],
                            "settings": [["key": "speed", "type": "slider", "title": "Speed", "value": 0.5]]],
        ], [
            "b.js": """
            sonalex.runtime.expose({ double: (x) => x * 2, fail() { throw new Error('on purpose'); } });
            sonalex.on('button', ({ id }) => { sonalex.ui.setButton(id, { active: true }); sonalex.state.set({ pressed: id }); });
            sonalex.on('pageOpen', ({ id }) => console.log('opened', id));
            (async () => {
              await sonalex.storage.set('a', { b: [1, 2] });
              console.log('stored', (await sonalex.storage.get('a')).b.length, (await sonalex.storage.get('none')) === null);
              console.log('setting', (await sonalex.settings.get()).speed);
              try { await sonalex.player.get(); } catch (e) { console.log('player', e.code); }
              try { await fetch('https://example.com'); } catch (e) { console.log('fetch', e.code); }
              sonalex.state.set({ ready: true });
            })();
            """,
            "p.html": "<!doctype html><link rel=stylesheet href=/sonalex.css><p id=a></p><script src=p.js></script>",
            "p.js": "sonalex.state.watch((s) => { document.querySelector('#a').textContent = JSON.stringify(s); });",
        ])
        for line in ["stored 2 true", "setting 0.5", "player permission", "fetch host"] { try await logged(host, line) }
        let (window, page) = try await show(ExtensionPageView(ext: "test.talk", page: "main"))
        try await logged(host, "opened main")
        let double = try await js(page, "return await sonalex.runtime.call('double', 21)") as? Int
        XCTAssertEqual(double, 42)
        let failure = try await js(page, "try { await sonalex.runtime.call('fail'); } catch (e) { return e.message; }") as? String
        XCTAssertEqual(failure, "on purpose")
        host.tapped(button: "go")
        try await until("the state reaches the page") {
            (try await self.js(page, "return document.querySelector('#a').textContent") as? String)?.contains("\"pressed\":\"go\"") == true
        }
        XCTAssertEqual(host.buttons["go"]?.icon, "bolt.fill")
        XCTAssertEqual(store.playerButtons.count, 1)
        let styled = try await js(page, "return getComputedStyle(document.documentElement).getPropertyValue('--accent').trim()") as? String
        XCTAssertEqual(styled, "#7c5cff")
        // The page can't reach the web by itself, nor build code from text.
        let locked = try await js(page, """
            const r = [];
            try { eval('1'); r.push('eval'); } catch {}
            try { await fetch('https://example.com'); r.push('fetch'); } catch {}
            await new Promise((done) => { const i = new Image(); i.onload = () => { r.push('image'); done(); }; i.onerror = done; i.src = 'https://www.apple.com/favicon.ico'; });
            if (typeof RTCPeerConnection !== 'undefined') r.push('rtc');
            return r.join();
            """) as? String
        XCTAssertEqual(locked, "")
        window.isHidden = true
    }

    func testSectionTakesTheHeightOfItsContent() async throws {
        _ = try install(["id": "test.section", "contributes": ["sections": [["id": "s", "title": "Hello", "file": "s.html", "on": ["artist"]]]]],
                        ["s.html": "<!doctype html><link rel=stylesheet href=/sonalex.css><div style='height:123px'></div><script>console.log('about', sonalex.item.title)</script>"])
        let artist = Item(id: "a1", name: "Someone", type: ItemKind.artist)
        let (window, page) = try await show(ScrollView { ExtensionSections(place: "artist", item: artist) })
        try await logged(XCTUnwrap(store.hosts["test.section"]), "about Someone")
        try await until("the section has its height") { abs(page.frame.height - 123) < 2 }
        XCTAssertTrue(store.sections(on: "home").isEmpty)
        window.isHidden = true
    }

    func testSoundAndNetwork() async throws {
        let host = try install(["id": "test.sound", "background": "b.js", "permissions": ["audio.stream", "audio.levels"], "hosts": ["local"]], ["b.js": """
            (async () => {
              const r = await fetch('\(Self.mac)/api/info'); console.log('info', r.status, (await r.json()).computer);
              const redirected = await fetch('\(Self.mac)/redirect'); console.log('redirect', redirected.status);
              const s = sonalex.net.socket('ws://127.0.0.1:18787/api/audio');
              s.onopen = () => { console.log('open'); sonalex.audio.pipe(s, { formatMessage: '{"sample_rate": {sampleRate}}' }); };
              s.onmessage = (m) => console.log('message', m);
              const none = sonalex.net.socket('ws://127.0.0.1:1/'); none.onclose = () => console.log('closed');
              let n = 0; sonalex.audio.onLevels(({ bands }) => { if (++n === 3) console.log('levels', bands.length); });
            })();
            """])
        for line in ["info 200 Test Mac", "redirect 302", "open", "message hello", "closed"] { try await logged(host, line) }
        let tone = (0..<480).map { Float(sin(Double($0) / 10)) * 0.5 }
        for _ in 0..<150 {
            tone.withUnsafeBufferPointer { AudioSink.shared.push($0, sampleRate: 48_000) }
            try await Task.sleep(for: .milliseconds(10))
        }
        try await logged(host, "levels 4")
        try await until("the sound arrives") { (try await self.stats()["audioBytes"] as? Int ?? 0) > 50_000 }
        let texts = try await stats()["audioTexts"] as? [String]
        XCTAssertEqual(texts?.first, "{\"sample_rate\": 48000}")
        // Taken back: refused at once.
        store.setAllowed("test.sound", "host:local", false)
        XCTAssertEqual(store.record("test.sound")?.refused, ["host:local"])
    }

    func testAmbilight() async throws {
        let catalog = try JSONDecoder().decode(ExtensionCatalog.self, from: Data(contentsOf: Self.root.appendingPathComponent("extensions/registry.json")))
        let entry = try XCTUnwrap(catalog.extensions.first { $0.id.hasSuffix(".ambilight") })
        let data = try Data(contentsOf: Self.root.appendingPathComponent("extensions/" + entry.url))
        XCTAssertEqual(ExtensionPackage.sha256(data), entry.sha256)
        let host = try install(data)
        XCTAssertTrue(store.record(host.id)?.inTabBar == true)
        let (window, page) = try await show(ExtensionPageView(ext: host.id, page: "lights"))
        func visible(_ id: String) async throws { try await until("\(id) is shown") { try await self.js(page, "return !document.querySelector('#\(id)').hidden") as? Bool == true } }
        try await visible("find")
        _ = try await js(page, "document.querySelector('#manual input').value = '127.0.0.1:18787'; document.querySelector('#manual button').click();")
        try await visible("pairing")
        _ = try await js(page, "document.querySelector('#pair').click();")
        try await visible("code")
        _ = try await js(page, "const i = document.querySelector('#code input'); i.value = '4821'; i.dispatchEvent(new Event('input'));")
        try await visible("controls")
        try await until("the bulb is in the player") { self.store.playerButtons.first?.state.visible == true }
        try await until("the live feed is open") { (try await self.stats()["feeds"] as? Int ?? 0) > 0 }
        host.tapped(button: "music")
        try await until("the bulb is lit") { self.store.playerButtons.first?.state.active == true }
        try await until("the page shows the lights on") { try await self.js(page, "return document.querySelector('#on').textContent") as? String == "On" }
        let errors = host.logs.filter { $0.level == "error" }.map(\.text)
        XCTAssertEqual(errors, [])
        let shot = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in window.drawHierarchy(in: window.bounds, afterScreenUpdates: true) }
        XCTAssertGreaterThan(shot.size.width, 0)

        // Turned off and on: paired still, the token is in the keychain.
        window.isHidden = true
        store.setEnabled(host.id, false)
        XCTAssertTrue(store.pages.isEmpty)
        store.setEnabled(host.id, true)
        try await until("still paired after a restart") { self.store.playerButtons.first?.state.visible == true }
        store.uninstall(host.id)
        XCTAssertNil(ExtensionData(id: host.id).secret("token"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: ExtensionStore.folder(host.id).path))
    }

    func testScreens() async throws {
        let host = try install([
            "id": "test.screens", "permissions": ["player.read", "overlay"], "hosts": ["local", "https://example.com"],
            "contributes": ["overlay": ["file": "o.html"], "settings": [
                ["key": "a", "type": "toggle", "title": "A", "value": true], ["key": "b", "type": "text", "title": "B"], ["key": "c", "type": "number", "title": "C", "value": 3],
                ["key": "d", "type": "select", "title": "D", "value": "x", "options": [["value": "x", "title": "X"]]], ["key": "e", "type": "secret", "title": "E"]]],
        ], ["o.html": "<!doctype html><script>console.log('overlay', sonalex.info.kind, sonalex.info.platform)</script>"])
        for view in [AnyView(ExtensionsView()), AnyView(ExtensionDetailView(id: host.id)), AnyView(ExtensionPlayerButtons())] {
            let window = showWindow(view)
            try await Task.sleep(for: .milliseconds(700))
            window.isHidden = true
        }
        // On screen until its page has run: loading it can take a while on a busy machine.
        let window = showWindow(ExtensionOverlays())
        try await logged(host, "overlay overlay ios")
        window.isHidden = true
        host.setSetting("e", "hush")
        XCTAssertEqual(host.settings()["e"] as? String, "hush")
        XCTAssertEqual(host.settings()["c"] as? Double, 3)
    }
}
