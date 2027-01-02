import SwiftUI

struct MiniPlayerView: View {
    let namespace: Namespace.ID
    /// true on iOS 18 (we draw our own floating bar), false inside the iOS 26 tab accessory.
    let floating: Bool
    /// The app's appearance, read outside the bar: iOS 26's glass otherwise flips the text
    /// between black and white depending on what scrolls underneath.
    var appScheme: ColorScheme? = nil

    @Environment(PlayerManager.self) private var player
    @Environment(\.colorScheme) private var localScheme

    /// How far the bar's content is dragged sideways right now (follows the finger, rubber-banded).
    @State private var dragX: CGFloat = 0

    private let skipThreshold: CGFloat = 60

    var body: some View {
        let track = player.current
        // Progress toward a skip (0…1) for each direction: left reveals "next", right "previous".
        let nextProgress = max(0, min(-dragX / skipThreshold, 1))
        let prevProgress = max(0, min(dragX / skipThreshold, 1))
        let armed = abs(dragX) >= skipThreshold

        ZStack {
            // Behind the content: the skip hint that grows as you drag and snaps bright past the threshold.
            HStack {
                skipHint(systemImage: "backward.fill", progress: prevProgress)
                Spacer()
                skipHint(systemImage: "forward.fill", progress: nextProgress)
            }
            .padding(.horizontal, floating ? 18 : 16)

            HStack(spacing: 12) {
                ArtworkView(item: track, points: 44, cornerRadius: floating ? 7 : 20, circle: !floating)
                    // Mix: the new cover opens in the middle of the old one (like `LivingCover`).
                    .mask {
                        RoundedRectangle(cornerRadius: floating ? 7 : 20, style: .continuous)
                            .scaleEffect(player.mixOutgoing == nil ? 1 : CGFloat(player.mixProgress ?? 1))
                            .animation(.linear(duration: 0.15), value: player.mixProgress)
                    }
                    .background {
                        if let outgoing = player.mixOutgoing, player.mixProgress != nil {
                            ArtworkView(item: outgoing, points: 44, cornerRadius: floating ? 7 : 20, circle: !floating)
                        }
                    }
                    .frame(width: floating ? 44 : 32, height: floating ? 44 : 32)
                    .overlay {
                        if player.isBuffering && track != nil {
                            ProgressView().tint(.white).controlSize(.small)
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                                .background(.black.opacity(0.35), in: RoundedRectangle(cornerRadius: floating ? 7 : 20))
                        }
                    }
                    .matchedTransitionSource(id: "nowPlayingArtwork", in: namespace)
                    .shadow(color: .black.opacity(0.15), radius: 4, y: 2)

                VStack(alignment: .leading, spacing: 1) {
                    Text(track?.title ?? "Not Playing")
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                    if ConnectManager.shared.isRemote {
                        RemotePlaybackBadge()
                    } else if let artist = track?.artistLine, !artist.isEmpty {
                        Text(artist)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                Button { player.togglePlayPause() } label: {
                    Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 21))
                        .contentTransition(.symbolEffect(.replace))
                        .frame(width: 38, height: 38)
                        .contentShape(Rectangle())
                }
                .disabled(track == nil)

                Button { player.next() } label: {
                    Image(systemName: "forward.fill")
                        .font(.system(size: 19))
                        .frame(width: 38, height: 38)
                        .contentShape(Rectangle())
                }
                .disabled(track == nil)
            }
            .buttonStyle(PressableStyle(scale: 0.85))
            .foregroundStyle(.primary)
            .padding(.leading, floating ? 8 : 10)
            .padding(.trailing, floating ? 10 : 8)
            // Follows the finger; the artwork tips slightly toward the skip for a bit of life.
            .offset(x: dragX)
            .rotationEffect(.degrees(Double(dragX) * 0.03), anchor: .center)
        }
        .frame(height: floating ? 60 : nil)
        .background {
            if floating {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(.regularMaterial)
                    .shadow(color: .black.opacity(0.18), radius: 16, y: 6)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: floating ? 16 : 0, style: .continuous))
        .contentShape(Rectangle())
        .onTapGesture {
            guard track != nil else { return }
            player.showNowPlaying = true
        }
        .gesture(
            DragGesture(minimumDistance: 12)
                .onChanged { v in
                    guard track != nil else { return }
                    // Horizontal intent only — let vertical drags fall through to "open Now Playing".
                    guard abs(v.translation.width) > abs(v.translation.height) else { dragX = 0; return }
                    dragX = rubberBand(v.translation.width)
                }
                .onEnded { v in
                    guard track != nil else { dragX = 0; return }
                    let w = v.translation.width, h = v.translation.height
                    if h < -30, abs(w) < 40 {
                        resetDrag()
                        player.showNowPlaying = true
                    } else if w < -skipThreshold {
                        player.next()
                        resetDrag()
                    } else if w > skipThreshold {
                        player.previous()
                        resetDrag()
                    } else {
                        resetDrag()
                    }
                }
        )
        .sensoryFeedback(.impact(weight: .light), trigger: player.current?.id)
        .sensoryFeedback(.selection, trigger: armed)  // a tick the moment the swipe is far enough to skip
        .environment(\.colorScheme, appScheme ?? localScheme)
    }

    /// The directional glyph revealed behind the bar while swiping.
    private func skipHint(systemImage: String, progress: CGFloat) -> some View {
        Image(systemName: systemImage)
            .font(.system(size: 16, weight: .heavy))
            .foregroundStyle(.primary)
            .opacity(progress * 0.9)
            .scaleEffect(0.6 + 0.6 * progress)
            .animation(.spring(response: 0.25, dampingFraction: 0.7), value: progress >= 1)
    }

    /// Softens the drag past the threshold so the bar leans rather than flies off.
    private func rubberBand(_ x: CGFloat) -> CGFloat {
        let limit: CGFloat = 96
        let s = x * 0.75
        guard abs(s) > limit else { return s }
        let over = abs(s) - limit
        return (s < 0 ? -1 : 1) * (limit + over * 0.2)
    }

    private func resetDrag() {
        withAnimation(.spring(response: 0.35, dampingFraction: 0.72)) { dragX = 0 }
    }
}

/// Shows the playlist picker from whichever screen is on top: the app's root, or the Now Playing
/// screen when it's open (a sheet asked from under a full-screen cover only appeared once it closed).
private struct AddToPlaylistPresenter: ViewModifier {
    let inNowPlaying: Bool
    @Environment(AppRouter.self) private var router
    @Environment(PlayerManager.self) private var player

    func body(content: Content) -> some View {
        content.sheet(item: Binding(
            get: { player.showNowPlaying == inNowPlaying ? router.addToPlaylist : nil },
            set: { router.addToPlaylist = $0 })) { item in
            AddToPlaylistSheet(item: item).appEnvironment()
        }
        .sheet(item: Binding(
            get: { player.showNowPlaying == inNowPlaying ? router.credits : nil },
            set: { router.credits = $0 })) { item in
            CreditsSheet(track: item).appEnvironment()
        }
        // Unstable network and songs not on the device: play only the downloaded ones, or try all?
        .alert("Unstable Connection", isPresented: Binding(
            get: { player.showNowPlaying == inNowPlaying && player.offlineChoice != nil },
            set: { if !$0 { player.offlineChoice = nil } }), presenting: player.offlineChoice) { choice in
            Button("Downloaded Songs (\(choice.localCount))") { player.resolveOfflineChoice(localOnly: true) }
            Button("Try Everything") { player.resolveOfflineChoice(localOnly: false) }
            Button("Cancel", role: .cancel) { player.offlineChoice = nil }
        } message: { _ in
            Text("The network is responding poorly. Play only the songs on this device, or try to load everything?")
        }
        // Just favorited, and most of the artist's songs are in a playlist: add it there too?
        .alert(suggestionTitle, isPresented: Binding(
            get: { player.showNowPlaying == inNowPlaying && suggestions.offer != nil },
            set: { if !$0 { suggestions.offer = nil } }), presenting: suggestions.offer) { offer in
            ForEach(offer.playlists, id: \.id) { pl in
                Button(offer.playlists.count == 1 ? "Add" : "Add to “\(pl.name)”") { suggestions.accept(pl, of: offer) }
            }
            Button("Not Now", role: .cancel) { suggestions.offer = nil }
        } message: { offer in
            Text(offer.playlists.count == 1
                 ? "Most of \(offer.artist)’s songs are in “\(offer.playlists[0].name)”."
                 : "Most of \(offer.artist)’s songs are in these playlists.")
        }
        // Playback waits for the network instead of skipping songs.
        .alert("No Connection", isPresented: Binding(
            get: { player.showNowPlaying == inNowPlaying && player.networkAlert },
            set: { if !$0 { player.networkAlert = false } })) {
            Button("OK", role: .cancel) { player.networkAlert = false }
        } message: {
            Text("Playback is paused and picks up right where it stopped as soon as the connection is back.")
        }
    }

    private var suggestions: PlaylistSuggestions { .shared }

    private var suggestionTitle: String {
        guard let offer = suggestions.offer else { return "" }
        return offer.playlists.count == 1 ? "Add to “\(offer.playlists[0].name)”?" : "Add to a Playlist?"
    }
}

extension View {
    func addToPlaylistPresenter(inNowPlaying: Bool) -> some View {
        modifier(AddToPlaylistPresenter(inNowPlaying: inNowPlaying))
    }
}

/// Sheet listing playlists to add a song / album / playlist to.
struct AddToPlaylistSheet: View {
    let item: Item

    @Environment(\.dismiss) private var dismiss
    @State private var playlists: [Item] = []
    @State private var loading = true
    @State private var showNew = false
    @State private var newName = ""
    /// Playlists that already have this song: shown with a check, and not added to again.
    @State private var already: Set<String> = []

    var body: some View {
        NavigationStack {
            List {
                Button { showNew = true } label: {
                    HStack(spacing: 14) {
                        Image(systemName: "plus")
                            .font(.title2.weight(.medium))
                            .foregroundStyle(Color.appAccent)
                            .frame(width: 56, height: 56)
                            .background(Color(.secondarySystemFill), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                        Text("New Playlist…").foregroundStyle(Color.appAccent)
                    }
                }
                ForEach(PlaylistStore.shared.sortedByUse(playlists)) { pl in
                    let added = already.contains(pl.id)
                    Button {
                        if added {
                            ToastCenter.shared.show("Already in “\(pl.title)”", systemImage: "checkmark")
                        } else {
                            add(to: pl)
                        }
                    } label: {
                        HStack(spacing: 14) {
                            ArtworkView(item: pl, points: 56, cornerRadius: 6).frame(width: 56, height: 56)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(pl.title).foregroundStyle(.primary)
                                if added {
                                    Text("Already added").font(.subheadline).foregroundStyle(Color.appAccent)
                                } else if let n = pl.childCount {
                                    Text(Format.songCount(n)).font(.subheadline).foregroundStyle(.secondary)
                                }
                            }
                            Spacer(minLength: 0)
                            if added {
                                Image(systemName: "checkmark.circle.fill")
                                    .font(.title3)
                                    .foregroundStyle(Color.appAccent)
                            }
                        }
                        .opacity(added ? 0.75 : 1)
                    }
                }
            }
            .listStyle(.plain)
            .overlay { if loading && playlists.isEmpty { ProgressView() } }
            .navigationTitle("Add to a Playlist")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            }
            .alert("New Playlist", isPresented: $showNew) {
                TextField("Title", text: $newName)
                Button("Cancel", role: .cancel) { newName = "" }
                Button("Create") { create() }
            }
        }
        .presentationDetents([.medium, .large])
        .task {
            // At once from the device (sorted by last use on any device), then refreshed.
            let store = PlaylistStore.shared
            playlists = store.playlists
            loading = !store.loaded
            await store.refresh()
            playlists = store.playlists
            loading = false
        }
        .task {
            // A song from the library: where is it already? (the server also refuses repeats).
            guard item.isSong, !item.isExternal, ServerFeatures.shared.companion else { return }
            already = (try? await SonalexAPI.shared.playlistsContaining(item.id)) ?? []
        }
    }

    private func add(to playlist: Item) {
        if let key = item.externalKey {
            saveOnline(key, into: playlist)
            return
        }
        dismiss()
        withBackgroundWrite("addToPlaylist") {
            do {
                let ids = try await JellyfinClient.shared.tracks(for: item).map(\.id)
                try await JellyfinClient.shared.addToPlaylist(playlist.id, ids: ids)
                ids.forEach(PlaylistSuggestions.shared.forget)
                ToastCenter.shared.show("Added to “\(playlist.title)”", systemImage: "text.badge.checkmark")
            } catch {
                ToastCenter.shared.error(error)
            }
        }
    }

    /// Online song: downloaded into the library and added to the playlist (takes a few seconds).
    private func saveOnline(_ key: String, into playlist: Item) {
        ToastCenter.shared.show("Adding to “\(playlist.title)”…", systemImage: "arrow.down.circle")
        dismiss()
        withBackgroundWrite("saveOnlineToPlaylist") {
            do {
                let saved = try await SonalexAPI.shared.save(key, favorite: false, playlistId: playlist.id)
                PlayerManager.shared.replaceTrack(key: key, with: saved)
                ToastCenter.shared.show("Added to “\(playlist.title)”", systemImage: "text.badge.checkmark")
            } catch {
                ToastCenter.shared.error(error)
            }
        }
    }

    private func create() {
        let name = newName.trimmingCharacters(in: .whitespaces)
        newName = ""
        guard !name.isEmpty else { return }
        Task {
            do {
                if let key = item.externalKey {
                    // New playlist, then the online song is downloaded straight into it.
                    guard let id = try await JellyfinClient.shared.createPlaylist(name: name, ids: []) else { return }
                    saveOnline(key, into: Item(id: id, name: name, type: ItemKind.playlist))
                    return
                }
                let ids = try await JellyfinClient.shared.tracks(for: item).map(\.id)
                try await JellyfinClient.shared.createPlaylist(name: name, ids: ids)
                ToastCenter.shared.show("Playlist Created", systemImage: "music.note.list")
                dismiss()
            } catch {
                ToastCenter.shared.error(error)
            }
        }
    }
}
