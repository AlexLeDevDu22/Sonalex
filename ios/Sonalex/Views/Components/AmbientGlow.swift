import SwiftUI

// A light along the bottom of the screen, moving with the music. The extensions turn it on
// (`sonalex.ui.glow`): lights that follow the song show it in the app too.

struct AmbientGlowOverlay: View {
    @Environment(PlayerManager.self) private var player
    @State private var artColors: [Color] = []

    var body: some View {
        let colors = ExtensionStore.shared.glow
        ZStack {
            if let colors {
                AmbientGlow(colors: colors.count > 1 ? colors : artColors.isEmpty ? [.purple, .blue, .pink] : artColors)
                    .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 1), value: colors != nil)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .task(id: "\(player.current?.id ?? "")|\(colors != nil)") {
            guard colors != nil else { return }
            let p = await ArtworkPalette.load(JellyfinClient.shared.artURL(player.current, points: 100))
            // Brightest, most saturated cells of the 3×3 artwork grid.
            artColors = [p.colors[4], p.colors[0], p.colors[8], p.colors[2]]
        }
    }
}

/// Edge glow hugging the bottom of the screen: the colors blend into each other in place
/// (no sweeping), the band swells with the bass and brightens with the volume.
struct AmbientGlow: View {
    let colors: [Color]
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30)) { ctx in
            let t = ctx.date.timeIntervalSinceReferenceDate
            let meter = AudioSink.shared.meter()
            let gradient = LinearGradient(stops: stops(t), startPoint: .leading, endPoint: .trailing)
            ZStack(alignment: .bottom) {
                // Soft halo.
                Rectangle()
                    .fill(gradient)
                    .frame(height: 46 + 38 * meter.1)
                    .blur(radius: 26)
                    .opacity(0.45 + 0.4 * meter.0)
                // Bright line right on the edge.
                Rectangle()
                    .fill(gradient)
                    .frame(height: 5 + 5 * meter.1)
                    .blur(radius: 5)
                    .opacity(0.55 + 0.45 * meter.0)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
            .offset(y: 12)
        }
        .frame(height: 110)
        .frame(maxHeight: .infinity, alignment: .bottom)
        .mask(LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom))
        .blendMode(scheme == .dark ? .plusLighter : .normal)
        .opacity(scheme == .dark ? 0.95 : 0.7)
        .ignoresSafeArea()
    }

    /// Color stops that drift gently around their place, so hues melt into one another.
    private func stops(_ t: TimeInterval) -> [Gradient.Stop] {
        let base = colors.isEmpty ? [Color.purple, .blue] : colors
        let cycle = base + [base[0]]
        let n = cycle.count
        let spacing = 1 / Double(n - 1)
        var last = -1.0
        return cycle.enumerated().map { i, color in
            var loc = Double(i) * spacing
            if i > 0 && i < n - 1 { loc += sin(t * 0.35 + Double(i) * 1.9) * spacing * 0.35 }
            loc = max(loc, last + 0.001)
            last = loc
            return Gradient.Stop(color: color, location: min(loc, 1))
        }
    }
}
