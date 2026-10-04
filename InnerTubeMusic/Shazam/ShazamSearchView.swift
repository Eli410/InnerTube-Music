import SwiftUI

struct ShazamSearchView: View {
    let request: ShazamRequest
    @EnvironmentObject private var youtube: YouTubeService
    @EnvironmentObject private var player: PlayerStore
    @EnvironmentObject private var searchHistory: SearchHistoryStore
    @Environment(\.dismiss) private var dismiss
    @State private var query: String
    @State private var searchID = UUID()
    @State private var tracks: [Track] = []
    @State private var isSearching = true
    @State private var errorMessage: String?

    init(request: ShazamRequest) {
        self.request = request
        _query = State(initialValue: request.input)
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    TextField("Song title, artist, or Shazam link", text: $query, axis: .vertical)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .submitLabel(.search)
                        .onSubmit { searchID = UUID() }
                    Button("Search InnerTube Music", systemImage: "magnifyingglass") {
                        searchID = UUID()
                    }
                    .disabled(query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                } header: {
                    Label("Identified with Shazam", systemImage: "waveform")
                }

                if isSearching {
                    HStack(spacing: 12) {
                        ProgressView()
                        Text("Finding your song…").foregroundStyle(.secondary)
                    }
                } else if let errorMessage {
                    Section {
                        Text(errorMessage).foregroundStyle(.secondary)
                        Button("Try Again") { searchID = UUID() }
                    }
                } else {
                    Section {
                        ForEach(tracks) { track in
                            Button {
                                guard player.canAcceptCompanionPlaybackCommands else {
                                    errorMessage = ShazamImportError.playbackUnavailable.localizedDescription
                                    return
                                }
                                AppHaptics.mediumImpact()
                                player.play(track)
                                dismiss()
                            } label: {
                                HStack(spacing: 12) {
                                    ArtworkView(url: track.artwork, cornerRadius: 8)
                                        .frame(width: 54, height: 54)
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(track.title).font(.headline).foregroundStyle(.primary)
                                        Text(track.artist).font(.subheadline).foregroundStyle(.secondary)
                                        Text("Play in InnerTube Music")
                                            .font(.caption.weight(.semibold))
                                            .foregroundStyle(Color.innerTubeAccent)
                                    }
                                    Spacer(minLength: 0)
                                    Image(systemName: "play.fill").foregroundStyle(Color.innerTubeAccent)
                                }
                                .padding(.vertical, 4)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Play \(track.title) by \(track.artist) in InnerTube Music")
                        }
                    } header: {
                        Text("Songs on YouTube Music")
                    } footer: {
                        Text("Choose the version you want to hear.")
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(Color.innerTubeBackground)
            .navigationTitle("Shazam Song")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .task(id: searchID) { await search() }
        }
        .tint(.innerTubeAccent)
    }

    private func search() async {
        let input = query
        isSearching = true
        errorMessage = nil
        tracks = []
        do {
            let lookup = try ShazamRequest(input: input, artist: input == request.input ? request.artist : nil)
            let song = try await ShazamSongResolver.resolve(lookup)
            try Task.checkCancellation()
            if query == input { query = song.query }
            let results = try await ShazamSongResolver.search(song, youtube: youtube)
            try Task.checkCancellation()
            searchHistory.record(song.query)
            tracks = results.tracks
            if tracks.isEmpty { errorMessage = ShazamImportError.noResults.localizedDescription }
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled else { return }
            errorMessage = error.localizedDescription
        }
        isSearching = false
    }
}

struct ShazamSetupView: View {
    var body: some View {
        List {
            Section("From Shazam or Music Recognition") {
                Text("Open the identified song, tap Share, and choose InnerTube Music. Tap Find Song, then open InnerTube Music and choose a result to play.")
                Text("If InnerTube Music isn't visible, swipe to More in the share sheet and enable it.")
            }
            Section("From Siri or a widget") {
                Text("In Shortcuts, create a shortcut with Recognize Music followed by InnerTube Music's Play Shazam Song action. Set Song or Shazam Link to the recognized song's Title and Artist to its Artist.")
                Text("Run that shortcut by its name using Siri, or add it to a Shortcuts widget. An exact title and artist match starts playback; otherwise InnerTube opens so you can choose a version.")
            }
            Section("Open directly from the share sheet") {
                Text("Create a shortcut with Play Shazam Song, set Song or Shazam Link to Shortcut Input, and enable Show in Share Sheet for URLs and Text. Choose that shortcut when sharing a Shazam song.")
            }
            Section {
                Text("Siri's built-in “What song is this?” and Shazam's own widget show Apple's recognition result. Open that result and share it, or use your shortcut for direct playback.")
                Link("Open Shortcuts", destination: URL(string: "shortcuts://")!)
            }
        }
        .navigationTitle("Shazam")
        .navigationBarTitleDisplayMode(.inline)
    }
}
