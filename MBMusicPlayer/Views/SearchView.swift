import SwiftUI

struct SearchView: View {
    @EnvironmentObject private var youtube: YouTubeService
    @EnvironmentObject private var player: PlayerStore
    @EnvironmentObject private var library: LibraryStore
    @State private var query = ""
    @State private var results: [Track] = []
    @State private var isSearching = false
    @State private var errorMessage: String?

    private let suggestions = ["Chill mix", "Late night jazz", "Indie pop", "Focus music"]

    var body: some View {
        NavigationStack {
            ZStack {
                Color.mbBackground.ignoresSafeArea()
                content
            }
            .navigationTitle("Discover")
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Songs, artists, and more")
            .onSubmit(of: .search, search)
        }
    }

    @ViewBuilder private var content: some View {
        if isSearching {
            VStack(spacing: 14) {
                ProgressView().tint(.mbAccent).scaleEffect(1.15)
                Text("Searching YouTube Music…").foregroundStyle(.secondary)
            }
        } else if let errorMessage {
            ContentUnavailableView("Search unavailable", systemImage: "wifi.exclamationmark", description: Text(errorMessage))
        } else if results.isEmpty {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    hero
                    Text("Try something").font(.title3.bold())
                    LazyVGrid(columns: [.init(.flexible()), .init(.flexible())], spacing: 12) {
                        ForEach(suggestions, id: \.self) { suggestion in
                            Button {
                                query = suggestion
                                search()
                            } label: {
                                HStack {
                                    Image(systemName: "waveform")
                                    Text(suggestion).lineLimit(1)
                                    Spacer(minLength: 0)
                                }
                                .font(.subheadline.weight(.semibold))
                                .padding(14)
                                .background(.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 16))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .padding()
            }
        } else {
            List(results) { track in
                TrackRow(track: track, isFavorite: library.contains(track)) {
                    player.play(track, in: results)
                } favoriteAction: {
                    library.toggle(track)
                }
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
        }
    }

    private var hero: some View {
        ZStack(alignment: .bottomLeading) {
            LinearGradient(colors: [.mbAccent, .blue.opacity(0.7)], startPoint: .topLeading, endPoint: .bottomTrailing)
            Circle().fill(.white.opacity(0.12)).frame(width: 170).offset(x: 210, y: -55)
            VStack(alignment: .leading, spacing: 8) {
                Image(systemName: "music.note.list").font(.largeTitle)
                Text("Every song.\nOne simple player.").font(.title.bold())
                Text("Search and listen without leaving the app.").font(.subheadline).foregroundStyle(.white.opacity(0.8))
            }.padding(22)
        }
        .frame(height: 205)
        .clipShape(RoundedRectangle(cornerRadius: 28))
    }

    private func search() {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return }
        isSearching = true
        errorMessage = nil
        Task {
            do { results = try await youtube.search(term) }
            catch { errorMessage = error.localizedDescription; results = [] }
            isSearching = false
        }
    }
}
