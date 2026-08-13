import SwiftUI

struct LibraryView: View {
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var player: PlayerStore

    var body: some View {
        NavigationStack {
            Group {
                if library.favorites.isEmpty {
                    ContentUnavailableView("Your library is waiting", systemImage: "heart", description: Text("Tap the heart beside a song to keep it here."))
                } else {
                    List(library.favorites) { track in
                        TrackRow(track: track, isFavorite: true) {
                            player.play(track, in: library.favorites)
                        } favoriteAction: {
                            library.toggle(track)
                        } queueAction: {
                            player.addToQueue(track)
                        }
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                    }
                    .listStyle(.plain)
                    .scrollContentBackground(.hidden)
                }
            }
            .background(Color.innerTubeBackground)
            .navigationTitle("Library")
        }
    }
}
