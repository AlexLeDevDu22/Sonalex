import AppIntents
import SwiftUI
import WidgetKit

// The song of the moment, the songs on repeat, the artist of the day.

struct HomeEntry: TimelineEntry {
    var date: Date
    var home: WidgetHome
}

struct HomeProvider: TimelineProvider {
    static let sample = WidgetHome(
        moment: WidgetSong(id: "", title: "Your song", artist: "Sonalex", plays: 12),
        top: (1...5).map { WidgetSong(id: "\($0)", title: "Song \($0)", artist: "Artist", plays: 13 - $0 * 2) },
        days: 7, artist: WidgetArtist(id: "", name: "Your artist"))

    func placeholder(in context: Context) -> HomeEntry { HomeEntry(date: Date(), home: Self.sample) }

    func getSnapshot(in context: Context, completion: @escaping (HomeEntry) -> Void) {
        completion(HomeEntry(date: Date(), home: WidgetStore.readHome() ?? (context.isPreview ? Self.sample : WidgetHome())))
    }

    /// Redrawn when the app has something new.
    func getTimeline(in context: Context, completion: @escaping (Timeline<HomeEntry>) -> Void) {
        completion(Timeline(entries: [HomeEntry(date: Date(), home: WidgetStore.readHome() ?? WidgetHome())], policy: .never))
    }
}

private let flame = LinearGradient(colors: [Color(red: 1, green: 0.62, blue: 0.2), Color(red: 1, green: 0.24, blue: 0.5)],
                                   startPoint: .leading, endPoint: .trailing)

// MARK: Song of the Moment

struct MomentWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: WidgetKinds.moment, provider: HomeProvider()) { entry in
            MomentView(song: entry.home.moment).widgetURL(URL(string: "sonalex://home"))
        }
        .configurationDisplayName("Song of the Moment")
        .description("The song you can't stop playing.")
        .supportedFamilies([.systemSmall, .systemMedium])
        .contentMarginsDisabled()
    }
}

private struct MomentView: View {
    @Environment(\.widgetFamily) private var family
    var song: WidgetSong?

    var body: some View {
        if let song {
            if family == .systemMedium {
                MomentMedium(song: song).containerBackground(for: .widget) { Backdrop(name: song.picture?.backdrop) }
            } else {
                MomentSmall(song: song).containerBackground(for: .widget) { SmallBack(picture: song.picture) }
            }
        } else {
            EmptyWidget(symbol: "flame.fill", title: "Song of the Moment", detail: "Listen a little: your favorite of the week lands here.")
                .containerBackground(for: .widget) { Backdrop() }
        }
    }
}

private struct MomentSmall: View {
    var song: WidgetSong

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Caption(text: song.plays > 0 ? "\(song.plays) this week" : "Of the moment", symbol: "flame.fill", size: 9)
                .foregroundStyle(.white)
                .padding(.horizontal, 8).padding(.vertical, 5)
                .background(flame, in: Capsule())
            BareCover(picture: song.picture)
            Spacer(minLength: 0)
            HStack(spacing: 6) {
                SongText(title: song.title, artist: song.artist, size: 15)
                Spacer(minLength: 0)
                CommandButton(command: "moment", symbol: "play.fill", label: "Play", size: 36, look: .glass)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(13)
    }
}

private struct MomentMedium: View {
    var song: WidgetSong

    var body: some View {
        GeometryReader { geo in
            let side = geo.size.height - 32
            HStack(spacing: 14) {
                ZStack(alignment: .leading) {
                    Vinyl(cover: song.picture?.cover).frame(width: side * 0.92, height: side * 0.92).offset(x: side * 0.45)
                    Cover(name: song.picture?.cover)
                        .frame(width: side, height: side)
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .shadow(color: .black.opacity(0.5), radius: 8, x: 3, y: 4)
                }
                .frame(width: side * 1.37, alignment: .leading)
                VStack(alignment: .leading, spacing: 4) {
                    Caption(text: "Of the moment", symbol: "flame.fill", size: 9).foregroundStyle(flame)
                    SongText(title: song.title, artist: song.artist, size: 16, lines: 2)
                    Spacer(minLength: 0)
                    HStack(alignment: .bottom) {
                        if song.plays > 0 {
                            VStack(alignment: .leading, spacing: 0) {
                                Text("\(song.plays)").font(.system(size: 21, weight: .heavy)).foregroundStyle(.white)
                                Text("this week").font(.system(size: 10, weight: .medium)).foregroundStyle(.white.opacity(0.7))
                            }
                        }
                        Spacer(minLength: 0)
                        CommandButton(command: "moment", symbol: "play.fill", label: "Play", size: 40, look: .solid)
                    }
                }
            }
            .padding(16)
        }
    }
}

/// The record, half out of its sleeve.
private struct Vinyl: View {
    var cover: String?

    var body: some View {
        GeometryReader { geo in
            let d = geo.size.width
            ZStack {
                Circle().fill(Color(white: 0.09))
                ForEach(0..<9, id: \.self) { i in
                    Circle().stroke(.white.opacity(0.07), lineWidth: 0.7).frame(width: d * (0.42 + CGFloat(i) * 0.063))
                }
                Circle().fill(AngularGradient(stops: [.init(color: .clear, location: 0.05), .init(color: .white.opacity(0.2), location: 0.13),
                                                      .init(color: .clear, location: 0.22), .init(color: .clear, location: 0.55),
                                                      .init(color: .white.opacity(0.2), location: 0.63), .init(color: .clear, location: 0.72)],
                                              center: .center))
                Cover(name: cover, pixels: 120).frame(width: d * 0.36, height: d * 0.36).clipShape(Circle())
                Circle().fill(Color(white: 0.07)).frame(width: d * 0.05)
            }
        }
    }
}

// MARK: On Repeat

struct OnRepeatWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: WidgetKinds.onRepeat, provider: HomeProvider()) { entry in
            OnRepeatView(home: entry.home).widgetURL(URL(string: "sonalex://home"))
        }
        .configurationDisplayName("On Repeat")
        .description("The songs you play the most these days.")
        .supportedFamilies([.systemMedium, .systemLarge])
        .contentMarginsDisabled()
    }
}

private struct OnRepeatView: View {
    @Environment(\.widgetFamily) private var family
    var home: WidgetHome

    var body: some View {
        if let first = home.top.first {
            if family == .systemLarge {
                RepeatLarge(home: home, first: first)
                    .containerBackground(for: .widget) { RepeatLarge.Back(picture: first.picture) }
            } else {
                RepeatMedium(home: home).containerBackground(for: .widget) { Backdrop(name: first.picture?.backdrop) }
            }
        } else {
            EmptyWidget(symbol: "repeat", title: "On Repeat", detail: "The songs you play the most will line up here.")
                .containerBackground(for: .widget) { Backdrop() }
        }
    }
}

private struct RepeatHeader: View {
    var days: Int

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text("On Repeat").font(.system(size: 15, weight: .bold)).foregroundStyle(.white)
            Spacer()
            Text(days == 7 ? "This week" : "This month").font(.system(size: 11.5, weight: .medium)).foregroundStyle(.white.opacity(0.75))
        }
    }
}

private struct Rank: View {
    var number: Int
    var size: CGFloat

    var body: some View {
        Text("\(number)").font(.system(size: size, weight: .black, design: .rounded))
            .foregroundStyle(LinearGradient(colors: [.white, .white.opacity(0.4)], startPoint: .top, endPoint: .bottom))
            .fixedSize()
    }
}

private struct RepeatMedium: View {
    var home: WidgetHome

    var body: some View {
        GeometryReader { geo in
            let column = (geo.size.width - 30) / 4
            let cover = min(column - 25, geo.size.height * 0.42)
            VStack(alignment: .leading, spacing: 10) {
                RepeatHeader(days: home.days)
                HStack(alignment: .top, spacing: 0) {
                    ForEach(Array(home.top.prefix(4).enumerated()), id: \.offset) { i, song in
                        Button(intent: PlayerWidgetIntent("top:\(i)")) {
                            VStack(alignment: .leading, spacing: 6) {
                                ZStack(alignment: .bottomLeading) {
                                    Rank(number: i + 1, size: cover * 0.95).offset(x: -2, y: cover * 0.12)
                                    Cover(name: song.picture?.cover, pixels: 200)
                                        .frame(width: cover, height: cover * 1.1)
                                        .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                                        .shadow(color: .black.opacity(0.45), radius: 5, y: 3)
                                        .padding(.leading, 21)
                                }
                                .frame(height: cover * 1.1, alignment: .bottomLeading)
                                VStack(alignment: .leading, spacing: 0) {
                                    Text(song.title).font(.system(size: 10.5, weight: .bold)).foregroundStyle(.white)
                                    Text(song.artist).font(.system(size: 9.5, weight: .medium)).foregroundStyle(.white.opacity(0.7))
                                }
                                .lineLimit(1)
                                .frame(width: cover, alignment: .leading)
                                .padding(.leading, 21)
                            }
                            .frame(width: column, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Play \(song.title), \(song.artist)")
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(EdgeInsets(top: 14, leading: 15, bottom: 0, trailing: 15))
        }
    }
}

private struct RepeatLarge: View {
    var home: WidgetHome
    var first: WidgetSong

    struct Back: View {
        var picture: WidgetPicture?

        var body: some View {
            GeometryReader { geo in
                ZStack(alignment: .top) {
                    Backdrop(name: picture?.backdrop)
                    Cover(name: picture?.cover, pixels: 500)
                        .frame(width: geo.size.width, height: geo.size.height * 0.5)
                        .mask {
                            LinearGradient(stops: [.init(color: .black, location: 0.42), .init(color: .clear, location: 1)],
                                           startPoint: .top, endPoint: .bottom)
                        }
                    LinearGradient(colors: [.black.opacity(0.35), .clear], startPoint: .top, endPoint: .bottom)
                        .frame(height: geo.size.height * 0.2)
                }
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            RepeatHeader(days: home.days)
            Spacer(minLength: 0)
            HStack(alignment: .bottom, spacing: 12) {
                Rank(number: 1, size: 76).frame(height: 58)
                SongText(title: first.title, artist: first.plays > 1 ? "\(first.artist) · \(first.plays) plays" : first.artist, size: 19)
                Spacer(minLength: 0)
                CommandButton(command: "top:0", symbol: "play.fill", label: "Play \(first.title)", size: 42, look: .solid)
            }
            .shadow(color: .black.opacity(0.4), radius: 6)
            .padding(.bottom, 12)
            ForEach(Array(home.top.enumerated().dropFirst().prefix(4)), id: \.offset) { i, song in
                Button(intent: PlayerWidgetIntent("top:\(i)")) {
                    HStack(spacing: 11) {
                        Text("\(i + 1)").font(.system(size: 15, weight: .heavy, design: .rounded))
                            .foregroundStyle(.white.opacity(0.65)).frame(width: 14)
                        Cover(name: song.picture?.cover, pixels: 120).frame(width: 34, height: 34)
                            .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                        SongText(title: song.title, artist: song.artist, size: 13.5)
                        Spacer(minLength: 4)
                        Text("\(song.plays)").font(.system(size: 12, weight: .semibold)).monospacedDigit()
                            .foregroundStyle(.white.opacity(0.65))
                    }
                    .frame(height: 40)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Play \(song.title), \(song.artist)")
            }
        }
        .padding(EdgeInsets(top: 15, leading: 18, bottom: 12, trailing: 18))
    }
}

// MARK: Artist of the Day

struct ArtistWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: WidgetKinds.artist, provider: HomeProvider()) { entry in
            ArtistView(artist: entry.home.artist).widgetURL(Self.link(entry.home.artist))
        }
        .configurationDisplayName("Artist of the Day")
        .description("A new artist from your music every day.")
        .supportedFamilies([.systemSmall, .systemMedium])
        .contentMarginsDisabled()
    }

    private static func link(_ artist: WidgetArtist?) -> URL? {
        guard let artist, !artist.id.isEmpty else { return URL(string: "sonalex://home") }
        var c = URLComponents()
        c.scheme = "sonalex"
        c.host = "artist"
        c.queryItems = [URLQueryItem(name: "id", value: artist.id), URLQueryItem(name: "name", value: artist.name)]
        return c.url
    }
}

private struct ArtistView: View {
    @Environment(\.widgetFamily) private var family
    var artist: WidgetArtist?
    private let violet = Color(red: 0.74, green: 0.66, blue: 1)

    var body: some View {
        if let artist {
            if family == .systemMedium { medium(artist) } else { small(artist) }
        } else {
            EmptyWidget(symbol: "music.mic", title: "Artist of the Day", detail: "Open Sonalex to meet today's artist.")
                .containerBackground(for: .widget) { Backdrop() }
        }
    }

    private func small(_ artist: WidgetArtist) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            BareCover(picture: artist.picture)
            Spacer(minLength: 0)
            Caption(text: "Artist of the day", size: 9).foregroundStyle(violet)
            Text(artist.name).font(.system(size: 19, weight: .bold)).foregroundStyle(.white).lineLimit(2).minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .containerBackground(for: .widget) { SmallBack(picture: artist.picture) }
    }

    private func medium(_ artist: WidgetArtist) -> some View {
        GeometryReader { geo in
            VStack(alignment: .leading, spacing: 2) {
                Caption(text: "Artist of the day", size: 9.5).foregroundStyle(violet)
                Text(artist.name).font(.system(size: 24, weight: .bold)).foregroundStyle(.white).lineLimit(2).minimumScaleFactor(0.7)
                if let genre = artist.genre {
                    Text(genre).font(.system(size: 12.5, weight: .medium)).foregroundStyle(.white.opacity(0.7)).lineLimit(1)
                }
                Spacer(minLength: 0)
                CommandButton(command: "artist", symbol: "play.fill", label: "Play \(artist.name)", size: 40, look: .solid)
            }
            .padding(.vertical, 18)
            .padding(.trailing, 16)
            .frame(width: geo.size.width * 0.48, height: geo.size.height, alignment: .leading)
            .offset(x: geo.size.width * 0.52)
        }
        .containerBackground(for: .widget) {
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Backdrop(name: artist.picture?.backdrop)
                    Cover(name: artist.picture?.cover, pixels: 500, symbol: "music.mic")
                        .frame(width: geo.size.width * 0.6, height: geo.size.height)
                        .mask {
                            LinearGradient(stops: [.init(color: .black, location: 0.55), .init(color: .clear, location: 1)],
                                           startPoint: .leading, endPoint: .trailing)
                        }
                }
            }
        }
    }
}
