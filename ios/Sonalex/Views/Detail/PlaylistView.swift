import PhotosUI
import SwiftUI
import UIKit

struct PlaylistView: View {
    let playlist: Item

    @Environment(PlayerManager.self) private var player
    @Environment(\.dismiss) private var dismiss
    @State private var tracks: [Item] = []
    @State private var loading = true
    @State private var showTitle = false
    @State private var confirmDelete = false
    @State private var addingSongs = false
    @State private var renaming = false
    @State private var newName = ""
    @State private var search = ""
    @State private var managingAccess = false
    @State private var pickingCover = false
    @State private var coverItem: PhotosPickerItem?

    private var title: String { playlist.displayTitle }

    /// Mine to manage, or shared with me by someone else (and may I edit it)?
    private var isMine: Bool { PlaylistSharing.shared.isMine(playlist.id) }
    private var canEdit: Bool { PlaylistSharing.shared.canEdit(playlist.id) }
    private var sharedBy: SharedPlaylistInfo? { PlaylistSharing.shared.sharedBy(playlist.id) }

    /// Offline, only the songs on this device are listed (the others can't play).
    private var available: [Item] {
        guard Connectivity.shared.isOffline else { return tracks }
        return tracks.filter { player.isPlayableOffline($0) }
    }

    /// The rows to show: everything, or what matches the in-playlist search (title, any artist,
    /// album; accents and case ignored).
    private var shown: [Item] {
        guard !search.isEmpty else { return available }
        return available.filter { $0.matches(search) }
    }

    var body: some View {
        List {
            header
                .listRowSeparator(.hidden)
                .listRowInsets(EdgeInsets())

            if canEdit {
                Button { addingSongs = true } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "plus")
                            .font(.title3.weight(.medium))
                            .foregroundStyle(Color.appAccent)
                            .frame(width: 48, height: 48)
                            .background(Color(.secondarySystemFill), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                        Text("Add Songs").foregroundStyle(Color.appAccent)
                        Spacer()
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .listRowInsets(EdgeInsets(top: 6, leading: 20, bottom: 6, trailing: 12))
            }

            if loading {
                ProgressView().frame(maxWidth: .infinity).padding(.vertical, 40).listRowSeparator(.hidden)
            } else if Connectivity.shared.isOffline && available.isEmpty && !tracks.isEmpty {
                Text("No connection, and none of these songs is on this device.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 30)
                    .listRowSeparator(.hidden)
            } else if tracks.isEmpty {
                Text("This playlist is empty.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 30)
                    .listRowSeparator(.hidden)
            }

            ForEach(Array(shown.enumerated()), id: \.offset) { i, track in
                TrackRow(track: track,
                         playlist: track.playlistItemId.map { PlaylistContext(playlistId: playlist.id, entryId: $0) },
                         onRemoved: { Task { await load() } }) {
                    player.play(shown, startAt: i, source: title, sourceId: playlist.playbackSourceId)
                }
                .listRowInsets(EdgeInsets(top: 6, leading: 20, bottom: 6, trailing: 12))
            }

            if shown.isEmpty && !search.isEmpty {
                Text("No songs match “\(search)”.")
                    .font(.subheadline).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity).padding(.vertical, 24)
                    .listRowSeparator(.hidden)
            }

            if !available.isEmpty {
                Text((available.count < tracks.count ? "Offline · " : "")
                     + "\(Format.songCount(available.count)), \(Format.totalDuration(available.reduce(0) { $0 + $1.duration }))")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .listRowSeparator(.hidden)
                    .listRowInsets(EdgeInsets(top: 16, leading: 20, bottom: 20, trailing: 20))
            }

            if !loading && search.isEmpty {
                ExtensionSections(place: "playlist", item: playlist)
                    .listRowSeparator(.hidden)
                    .listRowInsets(EdgeInsets())
            }
        }
        .listStyle(.plain)
        .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .automatic), prompt: "Find in playlist")
        .navigationTitle(showTitle ? title : "")
        .navigationBarTitleDisplayMode(.inline)
        .onScrollGeometryChange(for: Bool.self) { geo in
            geo.contentOffset.y + geo.contentInsets.top > 360
        } action: { _, past in
            withAnimation(.easeInOut(duration: 0.2)) { showTitle = past }
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                // Keep the whole playlist on this device (follows its changes).
                let offline = OfflineStore.shared.isOffline(playlist: playlist)
                Button { OfflineStore.shared.setOffline(playlist: playlist, !offline) } label: {
                    Image(systemName: offline ? "arrow.down.circle.fill" : "arrow.down.circle")
                }
                .help(offline ? "Remove from This Device" : "Download to This Device")
            }
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    if canEdit {
                        Button { addingSongs = true } label: { Label("Add Songs", systemImage: "plus") }
                        Button { pickingCover = true } label: { Label("Change Cover…", systemImage: "photo") }
                    }
                    Button { newName = title; renaming = true } label: { Label("Rename…", systemImage: "pencil") }
                    if isMine {
                        Button { managingAccess = true } label: { Label("Share…", systemImage: "person.2") }
                    }
                    ItemMenu(item: playlist)
                    if isMine {
                        Section {
                            Button(role: .destructive) { confirmDelete = true } label: {
                                Label("Delete Playlist", systemImage: "trash")
                            }
                        }
                    }
                } label: { Image(systemName: "ellipsis") }
            }
        }
        .sheet(isPresented: $addingSongs) {
            AddSongsSheet(playlist: playlist, alreadyIn: Set(tracks.map(\.id))) { Task { await load() } }
                .appEnvironment()
        }
        .sheet(isPresented: $managingAccess) {
            ManageAccessSheet(playlist: playlist).appEnvironment()
        }
        .photosPicker(isPresented: $pickingCover, selection: $coverItem, matching: .images)
        .onChange(of: coverItem) { _, item in
            guard let item else { return }
            Task { await uploadCover(item) }
        }
        .confirmationDialog("Delete “\(title)”?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete Playlist", role: .destructive) {
                Task {
                    do {
                        try await JellyfinClient.shared.deleteItem(playlist.id)
                        dismiss()
                    } catch { ToastCenter.shared.error(error) }
                }
            }
        }
        .alert("Rename Playlist", isPresented: $renaming) {
            TextField("Name", text: $newName)
            Button("Cancel", role: .cancel) {}
            Button("Save") { Task { await PlaylistNames.shared.rename(playlist.id, to: newName) } }
        } message: {
            Text("Your own name for this playlist. Its real name on the server (and on Spotify/Deezer) stays the same.")
        }
        .libraryTask { await load() }
    }

    private var header: some View {
        DetailHeader {
            ArtworkView(item: playlist, points: 270, cornerRadius: 10)
        } info: {
            Text(title)
                .font(.title2.bold())
            if let shared = sharedBy {
                Label(shared.ownerName.map { "Shared by \($0)" } ?? "Shared with you",
                      systemImage: shared.canEdit ? "pencil" : "eye")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else {
                Text("Playlist")
                    .font(.title3)
                    .foregroundStyle(.secondary)
            }
            PlayShuffleButtons(onPlay: { player.play(available, shuffle: false, source: title, sourceId: playlist.playbackSourceId) },
                               onShuffle: { player.play(available, shuffle: true, source: title, sourceId: playlist.playbackSourceId) },
                               ready: !available.isEmpty)
                .padding(.top, 16)
                .disabled(!loading && available.isEmpty)
        }
    }

    private func load() async {
        // At once from the last answer (works offline), then fresh from the server.
        if tracks.isEmpty, let cached = JellyfinClient.shared.cachedPlaylistTracks(playlist.id) {
            tracks = Array(cached.reversed())
            loading = false
        }
        if let t = try? await JellyfinClient.shared.playlistTracks(playlist.id) {
            // Newest additions on top (Jellyfin returns playlist items oldest-first), so the songs
            // just added are reachable straight away without scrolling to the bottom.
            withAnimation { tracks = Array(t.reversed()) }
        }
        loading = false
    }

    private func uploadCover(_ item: PhotosPickerItem) async {
        defer { coverItem = nil }
        guard let raw = try? await item.loadTransferable(type: Data.self),
              let image = UIImage(data: raw),
              let jpeg = PlaylistView.squareJPEG(image, side: 640) else {
            ToastCenter.shared.show("Couldn’t read that image", systemImage: "exclamationmark.triangle.fill")
            return
        }
        do {
            try await PlaylistSharing.shared.setCover(playlist.id, jpeg: jpeg)
            ToastCenter.shared.show("Cover updated", systemImage: "photo")
            await load()  // (header artwork refreshes next time the playlist is opened)
        } catch {
            ToastCenter.shared.error(error)
        }
    }

    /// Centre-crop to a square and scale to `side`×`side`, as JPEG — matching the auto covers.
    static func squareJPEG(_ image: UIImage, side: CGFloat) -> Data? {
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        format.opaque = true
        let square = CGSize(width: side, height: side)
        let rendered = UIGraphicsImageRenderer(size: square, format: format).image { _ in
            let s = min(image.size.width, image.size.height)
            let scale = side / s
            let drawn = CGSize(width: image.size.width * scale, height: image.size.height * scale)
            image.draw(in: CGRect(x: (side - drawn.width) / 2, y: (side - drawn.height) / 2,
                                  width: drawn.width, height: drawn.height))
        }
        return rendered.jpegData(compressionQuality: 0.9)
    }
}

// MARK: - Manage access (owner only)

/// Share a playlist with other people on the server, each view-only or allowed to edit. The owner
/// stays the owner; a person it's shared with sees it in their own Sonalex library. (It is not
/// pushed back to their real Spotify/Deezer account — those APIs no longer grant write access.)
private struct ManageAccessSheet: View {
    let playlist: Item

    @Environment(\.dismiss) private var dismiss
    private var community: Community { .shared }

    private enum Access: Hashable { case none, view, edit }
    /// userId → canEdit (absent = no access).
    @State private var members: [String: Bool] = [:]
    @State private var loading = true
    @State private var busy: Set<String> = []

    var body: some View {
        NavigationStack {
            List {
                Section {
                    if community.friends.isEmpty {
                        Text("No one else has joined this server yet.")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(community.friends) { user in
                        row(user)
                    }
                } footer: {
                    Text("You stay the owner. People you share with see this playlist in their own library. Give edit access to let them add or remove songs.")
                }
            }
            .navigationTitle("Share “\(playlist.displayTitle)”")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .overlay { if loading { ProgressView() } }
            .task {
                await community.refreshUsers()
                members = Dictionary(uniqueKeysWithValues:
                    await PlaylistSharing.shared.members(of: playlist.id).map { ($0.id, $0.canEdit) })
                loading = false
            }
        }
    }

    private func access(_ user: SocialUser) -> Access {
        guard let canEdit = members[user.id] else { return .none }
        return canEdit ? .edit : .view
    }

    private func row(_ user: SocialUser) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(user.name)
                if let canEdit = members[user.id] {
                    Text(canEdit ? "Can edit" : "Can view")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer()
            if busy.contains(user.id) {
                ProgressView()
            } else {
                Picker("", selection: Binding(get: { access(user) }, set: { apply($0, to: user) })) {
                    Text("No access").tag(Access.none)
                    Text("Can view").tag(Access.view)
                    Text("Can edit").tag(Access.edit)
                }
                .labelsHidden()
                .pickerStyle(.menu)
            }
        }
    }

    private func apply(_ level: Access, to user: SocialUser) {
        guard access(user) != level else { return }
        busy.insert(user.id)
        Task {
            do {
                switch level {
                case .none:
                    try await PlaylistSharing.shared.removeShare(playlist.id, userId: user.id)
                    members[user.id] = nil
                case .view, .edit:
                    try await PlaylistSharing.shared.setShare(playlist.id, userId: user.id, canEdit: level == .edit)
                    members[user.id] = (level == .edit)
                }
                UINotificationFeedbackGenerator().notificationOccurred(.success)
            } catch {
                ToastCenter.shared.error(error)
            }
            busy.remove(user.id)
        }
    }
}
