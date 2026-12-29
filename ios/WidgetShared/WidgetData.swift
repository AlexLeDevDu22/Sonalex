import Foundation

// What the app hands to its widgets. The app writes small JSON files and pictures in the App Group
// container and asks WidgetKit to redraw; the widgets only read them: no network, no sign-in and no
// token on their side. Compiled into the app and into the widget extension.

enum WidgetKinds {
    static let nowPlaying = "SonalexNowPlaying"
    static let moment = "SonalexMoment"
    static let onRepeat = "SonalexOnRepeat"
    static let artist = "SonalexArtist"
}

struct WidgetTint: Codable, Hashable {
    var r: Double, g: Double, b: Double
}

/// A cover (and the backdrop made from it): file names in `WidgetStore.pictures`.
struct WidgetPicture: Codable, Hashable {
    var cover: String
    var backdrop: String
    /// The cover's liveliest color, light enough for text on the backdrop.
    var tint: WidgetTint
}

struct WidgetSong: Codable, Hashable {
    var id: String
    var title: String
    var artist: String
    var picture: WidgetPicture?
    var plays = 0
}

struct WidgetNowPlaying: Codable, Hashable {
    var song: WidgetSong
    var isPlaying: Bool
    var elapsed: Double
    var duration: Double
    /// When `elapsed` was true: the progress goes on by itself from there.
    var updatedAt: Date
    var isFavorite: Bool
    /// The other device it plays on (Connect), if it isn't this one.
    var device: String?
    var deviceSymbol: String?

    /// The moments the song starts and ends, if it plays straight through.
    var span: ClosedRange<Date>? {
        guard isPlaying, duration > 1 else { return nil }
        let start = updatedAt.addingTimeInterval(-min(max(elapsed, 0), duration))
        return start...start.addingTimeInterval(duration)
    }
}

struct WidgetArtist: Codable, Hashable {
    var id: String
    var name: String
    var genre: String?
    var picture: WidgetPicture?
}

struct WidgetHome: Codable, Hashable {
    var moment: WidgetSong?
    var top: [WidgetSong] = []
    /// What `top` covers: the last 7 days, or 30 when the week has too little.
    var days = 7
    var artist: WidgetArtist?
}

enum WidgetStore {
    static let group = "group.com.alexgarin.sonalex"

    /// nil when the App Group isn't in the build's signature: no widgets, the app doesn't care.
    static let directory: URL? = {
        guard let base = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group) else { return nil }
        let dir = base.appendingPathComponent("Widgets", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir.appendingPathComponent("Pictures", isDirectory: true),
                                                 withIntermediateDirectories: true)
        return dir
    }()

    static var pictures: URL? { directory?.appendingPathComponent("Pictures", isDirectory: true) }

    static func readNow() -> WidgetNowPlaying? { read("now.json") }
    static func readHome() -> WidgetHome? { read("home.json") }
    static func write(now: WidgetNowPlaying?) { write(now, "now.json") }
    static func write(home: WidgetHome?) { write(home, "home.json") }

    private static func read<T: Decodable>(_ name: String) -> T? {
        guard let url = directory?.appendingPathComponent(name), let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }

    private static func write<T: Encodable>(_ value: T?, _ name: String) {
        guard let url = directory?.appendingPathComponent(name) else { return }
        guard let value, let data = try? JSONEncoder().encode(value) else {
            try? FileManager.default.removeItem(at: url)
            return
        }
        try? data.write(to: url, options: .atomic)
    }
}
