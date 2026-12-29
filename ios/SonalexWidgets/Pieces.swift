import AppIntents
import SwiftUI
import WidgetKit

// What the widgets share: pictures, backdrop, buttons, progress.

extension WidgetTint {
    var color: Color { Color(red: r, green: g, blue: b) }
}

extension Color {
    static let sonalex = Color(red: 124 / 255, green: 92 / 255, blue: 255 / 255)
}

enum Pictures {
    /// `pixels`: the size it's drawn at. WidgetKit refuses a widget whose pictures are too big.
    static func load(_ name: String?, pixels: CGFloat) -> Image? {
        guard let name, let url = WidgetStore.pictures?.appendingPathComponent(name),
              let full = UIImage(contentsOfFile: url.path) else { return nil }
        guard full.size.width * full.scale > pixels * 1.2 else { return Image(uiImage: full) }
        return Image(uiImage: full.preparingThumbnail(of: CGSize(width: pixels, height: pixels)) ?? full)
    }
}

extension Image {
    /// Covers keep their colors on a tinted Home Screen.
    @ViewBuilder var trueColors: some View {
        #if targetEnvironment(macCatalyst)
        self.resizable()
        #else
        self.resizable().widgetAccentedRenderingMode(.fullColor)
        #endif
    }
}

/// The picture fills the space it's given, cropped around `anchor`.
struct Cover: View {
    var name: String?
    var pixels: CGFloat = 480
    var symbol = "music.note"
    var anchor: Alignment = .center

    var body: some View {
        Color.clear.overlay(alignment: anchor) {
            if let image = Pictures.load(name, pixels: pixels) {
                image.trueColors.aspectRatio(contentMode: .fill)
            } else {
                LinearGradient(colors: [.sonalex, Color(red: 0.27, green: 0.16, blue: 0.55)],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
                    .overlay { Image(systemName: symbol).font(.title2.weight(.semibold)).foregroundStyle(.white.opacity(0.5)) }
            }
        }
        .clipped()
        .accessibilityHidden(true)
    }
}

/// The cover dissolved into fields of color (made by the app).
struct Backdrop: View {
    var name: String?

    var body: some View {
        ZStack {
            if let image = Pictures.load(name, pixels: 200) {
                Color.clear.overlay { image.resizable().interpolation(.high).aspectRatio(contentMode: .fill).scaleEffect(1.15) }.clipped()
            } else {
                LinearGradient(colors: [Color(red: 0.25, green: 0.17, blue: 0.48), Color(red: 0.09, green: 0.07, blue: 0.17)],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
            }
            LinearGradient(colors: [.black.opacity(0.02), .black.opacity(0.32)], startPoint: .topLeading, endPoint: .bottomTrailing)
        }
    }
}

/// A round button that runs a command in the app, without opening it.
struct CommandButton: View {
    enum Look { case plain, solid, glass }

    @Environment(\.widgetRenderingMode) private var mode
    var command: String
    var symbol: String
    var label: String
    var size: CGFloat
    var look = Look.plain
    var tint = Color.white

    var body: some View {
        Button(intent: PlayerWidgetIntent(command)) {
            ZStack {
                switch look {
                case .plain: Color.clear
                // Tinted Home Screen: only the opacity counts, a black icon on white would vanish.
                case .solid: Circle().fill(.white.opacity(mode == .fullColor ? 1 : 0.25))
                case .glass: Circle().fill(.white.opacity(0.2)).overlay { Circle().strokeBorder(.white.opacity(0.25), lineWidth: 1) }
                }
                Image(systemName: symbol)
                    .font(.system(size: size * (look == .plain ? 0.56 : 0.44), weight: .bold))
                    .foregroundStyle(look == .solid && mode == .fullColor ? Color.black.opacity(0.85) : tint)
                    .offset(x: symbol == "play.fill" ? size * 0.03 : 0)
                    .contentTransition(.symbolEffect(.replace))
            }
            .frame(width: size, height: size)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}

/// Moves by itself while the song plays: the widget isn't redrawn for it.
struct SongProgress: View {
    var now: WidgetNowPlaying
    var times = false

    var body: some View {
        VStack(spacing: 3) {
            Group {
                if let span = now.span {
                    ProgressView(timerInterval: span, countsDown: false, label: { EmptyView() }, currentValueLabel: { EmptyView() })
                } else {
                    ProgressView(value: now.duration > 0 ? min(max(now.elapsed / now.duration, 0), 1) : 0)
                }
            }
            .progressViewStyle(.linear)
            .tint(.white)
            .accessibilityHidden(true)
            if times {
                HStack {
                    if let span = now.span {
                        Text(timerInterval: span, countsDown: false).multilineTextAlignment(.leading)
                        Spacer(minLength: 0)
                        Text(timerInterval: span, countsDown: true).multilineTextAlignment(.trailing)
                    } else {
                        Text(Self.clock(now.elapsed))
                        Spacer(minLength: 0)
                        Text(Self.clock(now.duration - now.elapsed))
                    }
                }
                .font(.system(size: 10, weight: .semibold)).monospacedDigit()
                .foregroundStyle(.white.opacity(0.6))
            }
        }
    }

    static func clock(_ seconds: Double) -> String {
        let s = Int(max(seconds, 0))
        return "\(s / 60):" + String(format: "%02d", s % 60)
    }
}

struct SongText: View {
    var title: String
    var artist: String
    var size: CGFloat
    var lines = 1

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(title).font(.system(size: size, weight: .bold)).lineLimit(lines).minimumScaleFactor(0.85)
                .foregroundStyle(.white)
            Text(artist).font(.system(size: size * 0.78, weight: .medium)).lineLimit(1)
                .foregroundStyle(.white.opacity(0.72))
        }
    }
}

/// Small capitals above a title.
struct Caption: View {
    var text: String
    var symbol: String?
    var size: CGFloat = 9.5

    var body: some View {
        HStack(spacing: 4) {
            if let symbol { Image(systemName: symbol) }
            Text(text.uppercased()).kerning(0.6).lineLimit(1).minimumScaleFactor(0.8)
        }
        .font(.system(size: size, weight: .heavy))
    }
}

struct EmptyWidget: View {
    var symbol: String
    var title: String
    var detail: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Image(systemName: symbol).font(.system(size: 26, weight: .bold)).foregroundStyle(Color(red: 0.72, green: 0.63, blue: 1))
            Spacer(minLength: 0)
            Text(title).font(.system(size: 15, weight: .bold)).foregroundStyle(.white)
            Text(detail).font(.system(size: 11.5, weight: .medium)).foregroundStyle(.white.opacity(0.65)).lineLimit(3)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .padding(16)
    }
}
