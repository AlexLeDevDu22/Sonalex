import AppIntents
import SwiftUI
import WidgetKit

struct NowPlayingEntry: TimelineEntry {
    var date: Date
    var now: WidgetNowPlaying?
}

struct NowPlayingProvider: TimelineProvider {
    static let sample = WidgetNowPlaying(song: WidgetSong(id: "", title: "Your music", artist: "Sonalex"), isPlaying: false,
                                         elapsed: 82, duration: 216, updatedAt: Date(), isFavorite: true)

    func placeholder(in context: Context) -> NowPlayingEntry { NowPlayingEntry(date: Date(), now: Self.sample) }

    func getSnapshot(in context: Context, completion: @escaping (NowPlayingEntry) -> Void) {
        completion(NowPlayingEntry(date: Date(), now: WidgetStore.readNow() ?? (context.isPreview ? Self.sample : nil)))
    }

    /// The app asks for a new timeline at each change. If it's gone when the song ends (closed, or
    /// the music plays on another device), the widget stops there instead of pretending.
    func getTimeline(in context: Context, completion: @escaping (Timeline<NowPlayingEntry>) -> Void) {
        let now = WidgetStore.readNow()
        var entries: [NowPlayingEntry] = []
        var ended = now
        ended?.isPlaying = false
        ended?.elapsed = now?.duration ?? 0
        if let end = now?.span?.upperBound {
            if end > Date() { entries.append(NowPlayingEntry(date: Date(), now: now)) }
            entries.append(NowPlayingEntry(date: max(end.addingTimeInterval(4), Date()), now: ended))
        } else {
            entries.append(NowPlayingEntry(date: Date(), now: now))
        }
        completion(Timeline(entries: entries, policy: .never))
    }
}

struct NowPlayingWidget: Widget {
    private static var families: [WidgetFamily] {
        #if targetEnvironment(macCatalyst)
        return [.systemSmall, .systemMedium, .systemLarge]
        #else
        return [.systemSmall, .systemMedium, .systemLarge, .accessoryCircular, .accessoryRectangular, .accessoryInline]
        #endif
    }

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: WidgetKinds.nowPlaying, provider: NowPlayingProvider()) { entry in
            NowPlayingView(now: entry.now)
                .widgetURL(URL(string: entry.now == nil ? "sonalex://home" : "sonalex://open"))
        }
        .configurationDisplayName("Now Playing")
        .description("The current song and its controls.")
        .supportedFamilies(Self.families)
        .contentMarginsDisabled()
    }
}

struct NowPlayingView: View {
    @Environment(\.widgetFamily) private var family
    var now: WidgetNowPlaying?

    var body: some View {
        switch family {
        #if !targetEnvironment(macCatalyst)
        case .accessoryCircular: NowCircular(now: now).containerBackground(.clear, for: .widget)
        case .accessoryRectangular: NowRectangular(now: now).containerBackground(.clear, for: .widget)
        case .accessoryInline: Label(now.map { "\($0.song.title) · \($0.song.artist)" } ?? "Sonalex", systemImage: "music.note")
                .containerBackground(.clear, for: .widget)
        #endif
        default:
            if let now {
                switch family {
                case .systemMedium: NowMedium(now: now).containerBackground(for: .widget) { Backdrop(name: now.song.picture?.backdrop) }
                case .systemLarge: NowLarge(now: now).containerBackground(for: .widget) { NowLarge.Back(picture: now.song.picture) }
                default: NowSmall(now: now).containerBackground(for: .widget) { SmallBack(picture: now.song.picture) }
                }
            } else {
                EmptyWidget(symbol: "waveform", title: "Nothing playing", detail: "Pick a song in Sonalex and it shows up here.")
                    .containerBackground(for: .widget) { Backdrop() }
            }
        }
    }
}

private extension WidgetNowPlaying {
    var symbol: String { isPlaying ? "pause.fill" : "play.fill" }
    var action: String { isPlaying ? "Pause" : "Play" }
}

private struct FavoriteButton: View {
    var now: WidgetNowPlaying
    var size: CGFloat

    var body: some View {
        CommandButton(command: "favorite", symbol: now.isFavorite ? "star.fill" : "star",
                      label: now.isFavorite ? "Remove from Favorites" : "Add to Favorites", size: size,
                      tint: now.isFavorite ? (now.song.picture?.tint.color ?? .white) : .white.opacity(0.75))
    }
}

/// The cover, edge to edge, darker under the text.
struct SmallBack: View {
    var picture: WidgetPicture?

    var body: some View {
        ZStack {
            Cover(name: picture?.cover)
            LinearGradient(stops: [.init(color: .clear, location: 0.35), .init(color: .black.opacity(0.62), location: 0.76),
                                   .init(color: .black.opacity(0.78), location: 1)], startPoint: .top, endPoint: .bottom)
        }
    }
}

/// Tinted Home Screen, StandBy: the background is taken away, the cover comes back in the content.
struct BareCover: View {
    @Environment(\.showsWidgetContainerBackground) private var hasBackground
    @Environment(\.widgetRenderingMode) private var mode
    var picture: WidgetPicture?

    var body: some View {
        if !hasBackground || mode != .fullColor {
            Cover(name: picture?.cover, pixels: 300)
                .aspectRatio(1, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
    }
}

private struct NowSmall: View {
    var now: WidgetNowPlaying

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            BareCover(picture: now.song.picture)
            Spacer(minLength: 0)
            HStack(alignment: .center, spacing: 6) {
                SongText(title: now.song.title, artist: now.song.artist, size: 15)
                Spacer(minLength: 0)
                CommandButton(command: "playpause", symbol: now.symbol, label: now.action, size: 36, look: .glass)
            }
            SongProgress(now: now)
        }
        .padding(14)
    }
}

private struct NowMedium: View {
    var now: WidgetNowPlaying

    var body: some View {
        HStack(spacing: 16) {
            Cover(name: now.song.picture?.cover)
                .aspectRatio(1, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .shadow(color: .black.opacity(0.4), radius: 8, y: 4)
            VStack(alignment: .leading, spacing: 0) {
                if let device = now.device {
                    Caption(text: device, symbol: now.deviceSymbol, size: 8.5)
                        .foregroundStyle(now.song.picture?.tint.color ?? .white).padding(.bottom, 2)
                }
                SongText(title: now.song.title, artist: now.song.artist, size: 17)
                Spacer(minLength: 4)
                SongProgress(now: now, times: true)
                Spacer(minLength: 4)
                HStack(spacing: 0) {
                    CommandButton(command: "previous", symbol: "backward.fill", label: "Previous", size: 34)
                    Spacer(minLength: 0)
                    CommandButton(command: "playpause", symbol: now.symbol, label: now.action, size: 40, look: .solid)
                    Spacer(minLength: 0)
                    CommandButton(command: "next", symbol: "forward.fill", label: "Next", size: 34)
                    Spacer(minLength: 0)
                    FavoriteButton(now: now, size: 32)
                }
            }
        }
        .padding(16)
    }
}

private struct NowLarge: View {
    var now: WidgetNowPlaying

    /// The cover on the upper two thirds, melting into its own colors.
    struct Back: View {
        var picture: WidgetPicture?

        var body: some View {
            GeometryReader { geo in
                ZStack(alignment: .top) {
                    Backdrop(name: picture?.backdrop)
                    Cover(name: picture?.cover, pixels: 500)
                        .frame(width: geo.size.width, height: geo.size.height * 0.68)
                        .mask {
                            LinearGradient(stops: [.init(color: .black, location: 0.55), .init(color: .clear, location: 0.95)],
                                           startPoint: .top, endPoint: .bottom)
                        }
                }
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            BareCover(picture: now.song.picture)
            Spacer(minLength: 0)
            if let device = now.device {
                Caption(text: "Playing on \(device)", symbol: now.deviceSymbol, size: 10)
                    .foregroundStyle(now.song.picture?.tint.color ?? .white).padding(.bottom, 3)
            }
            HStack(alignment: .bottom) {
                SongText(title: now.song.title, artist: now.song.artist, size: 22)
                Spacer(minLength: 8)
                FavoriteButton(now: now, size: 36)
            }
            .shadow(color: .black.opacity(0.35), radius: 6)
            SongProgress(now: now, times: true).padding(.top, 10)
            HStack(spacing: 38) {
                CommandButton(command: "previous", symbol: "backward.fill", label: "Previous", size: 44)
                CommandButton(command: "playpause", symbol: now.symbol, label: now.action, size: 54, look: .solid)
                CommandButton(command: "next", symbol: "forward.fill", label: "Next", size: 44)
            }
            .frame(maxWidth: .infinity)
            .padding(.top, 4)
        }
        .padding(20)
    }
}

#if !targetEnvironment(macCatalyst)
private struct NowCircular: View {
    var now: WidgetNowPlaying?

    var body: some View {
        Button(intent: PlayerWidgetIntent("playpause")) {
            ZStack {
                AccessoryWidgetBackground()
                if let span = now?.span {
                    ProgressView(timerInterval: span, countsDown: false, label: { EmptyView() }, currentValueLabel: { EmptyView() })
                        .progressViewStyle(.circular)
                } else if let now, now.duration > 0 {
                    ProgressView(value: min(max(now.elapsed / now.duration, 0), 1)).progressViewStyle(.circular)
                }
                Image(systemName: now?.symbol ?? "music.note").font(.system(size: 20, weight: .bold))
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(now?.action ?? "Sonalex")
    }
}

private struct NowRectangular: View {
    var now: WidgetNowPlaying?

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 5) {
                Image(systemName: now?.isPlaying == true ? "waveform" : "music.note").widgetAccentable()
                Text(now?.song.title ?? "Nothing playing")
            }
            .font(.headline).lineLimit(1)
            Text(now?.song.artist ?? "Open Sonalex").font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
            if let now { SongProgress(now: now).padding(.top, 3) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
#endif
