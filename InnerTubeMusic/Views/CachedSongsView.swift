import SwiftUI

struct CachedSongsView: View {
    @ObservedObject var store: CachedSongsStore
    @EnvironmentObject private var player: PlayerStore
    @EnvironmentObject private var library: LibraryStore
    @State private var searchText = ""
    @State private var sortBySize = true
    @State private var showingClearConfirmation = false

    private var knownTracks: [String: Track] {
        Dictionary((player.knownCachedSongTracks + library.favorites).map { ($0.id, $0) },
                   uniquingKeysWith: { first, _ in first })
    }

    private struct DisplaySong: Identifiable {
        let song: PlaybackMediaCache.Song
        let title: String
        let artist: String
        var id: String { song.id }
    }

    private var visibleSongs: [DisplaySong] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        let tracks = knownTracks
        return store.snapshot.songs.map { song in
            DisplaySong(song: song, title: song.title ?? tracks[song.id]?.title ?? "Song \(song.id)",
                        artist: song.artist ?? tracks[song.id]?.artist ?? "Saved before song details were available")
        }.filter {
            query.isEmpty || "\($0.title) \($0.artist) \($0.id)".localizedStandardContains(query)
        }.sorted {
            if sortBySize, $0.song.byteCount != $1.song.byteCount { return $0.song.byteCount > $1.song.byteCount }
            return $0.title.localizedStandardCompare($1.title) == .orderedAscending
        }
    }

    var body: some View {
        let songs = visibleSongs
        List {
            Section {
                VStack(alignment: .leading, spacing: 8) {
                    Text(store.storageText)
                        .font(.system(.largeTitle, design: .rounded).weight(.bold))
                        .contentTransition(.numericText())
                    Text("\(store.snapshot.songs.count) cached \(store.snapshot.songs.count == 1 ? "song" : "songs") on this device")
                        .foregroundStyle(.secondary)
                    if store.snapshot.inUseByteCount > 0 {
                        Text("\(CachedSongsStore.formatBytes(store.snapshot.inUseByteCount)) will be freed after playback releases removed songs.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    if store.snapshot.downloadingByteCount > 0 {
                        Text("\(CachedSongsStore.formatBytes(store.snapshot.downloadingByteCount)) in downloads still in progress")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 8)
                .accessibilityElement(children: .combine)
            } header: {
                Text("Disk space used")
            } footer: {
                Text("Includes all saved audio qualities and song details. Songs are cached automatically when played or preloaded.")
            }

            if !store.hasLoaded {
                ProgressView("Loading cached songs…")
            } else if store.snapshot.songs.isEmpty {
                ContentUnavailableView("No cached songs", systemImage: "music.note",
                                       description: Text("Songs you play or preload will appear here once they finish downloading."))
            } else {
                Section {
                    Picker("Sort by", selection: $sortBySize) {
                        Text("Largest first").tag(true)
                        Text("Song title").tag(false)
                    }
                    if songs.isEmpty {
                        ContentUnavailableView.search(text: searchText)
                    }
                    ForEach(songs) { song in
                        songRow(song)
                    }
                    .onDelete { offsets in
                        let ids = Set(offsets.compactMap { songs.indices.contains($0) ? songs[$0].id : nil })
                        Task { await store.remove(trackIDs: ids, player: player) }
                    }
                    .deleteDisabled(store.isRemoving)
                } header: {
                    Text("Cached songs")
                } footer: {
                    Text("Removing a song deletes every saved quality. It can be cached again the next time you play it.")
                }
            }

            Section {
                Button(role: .destructive) {
                    showingClearConfirmation = true
                } label: {
                    Label("Clear All Cached Songs", systemImage: "trash")
                }
                .disabled(!store.hasLoaded || store.isRemoving)
                if store.isRemoving { ProgressView("Removing cached audio…") }
            }
        }
        .navigationTitle("Cached Songs")
        .searchable(text: $searchText, prompt: "Search cached songs")
        .task { await store.refresh() }
        .confirmationDialog("Clear all cached songs?", isPresented: $showingClearConfirmation, titleVisibility: .visible) {
            Button("Clear All Cached Songs", role: .destructive) {
                Task { await store.remove(player: player) }
            }
        } message: {
            Text("Removes saved audio and cancels pending downloads on this device. Songs in use keep their files until playback ends.")
        }
        .alert("Cache could not be updated", isPresented: Binding(
            get: { store.errorMessage != nil },
            set: { if !$0 { store.errorMessage = nil } }
        )) {
            Button("OK") { store.errorMessage = nil }
        } message: {
            Text(store.errorMessage ?? "")
        }
    }

    private func songRow(_ song: DisplaySong) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "music.note")
                .foregroundStyle(.secondary)
                .frame(width: 32, height: 40)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(song.title)
                    .font(.body.weight(.medium))
                    .lineLimit(2)
                Text(song.artist)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                if song.song.qualityCount > 1 {
                    Text("\(song.song.qualityCount) saved qualities")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 8)
            Text(CachedSongsStore.formatBytes(song.song.byteCount))
                .font(.callout.monospacedDigit())
                .foregroundStyle(.secondary)
                .fixedSize()
#if os(macOS)
            Button(role: .destructive) {
                Task { await store.remove(trackIDs: [song.id], player: player) }
            } label: {
                Image(systemName: "trash")
            }
            .buttonStyle(.borderless)
            .disabled(store.isRemoving)
            .accessibilityLabel("Remove \(song.title) from cache")
#endif
        }
        .padding(.vertical, 5)
        .contextMenu {
            Button("Remove from Cache", role: .destructive) {
                Task { await store.remove(trackIDs: [song.id], player: player) }
            }
            .disabled(store.isRemoving)
        }
    }
}
