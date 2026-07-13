import SwiftUI

struct RootView: View {
    @EnvironmentObject private var player: PlayerStore
    @State private var showingPlayer = false

    var body: some View {
        TabView {
            SearchView()
                .tabItem { Label("Discover", systemImage: "magnifyingglass") }
            LibraryView()
                .tabItem { Label("Library", systemImage: "heart.fill") }
        }
        .tint(.mbAccent)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if player.currentTrack != nil {
                MiniPlayerView(showingPlayer: $showingPlayer)
                    .padding(.horizontal, 10)
                    .padding(.bottom, 2)
            }
        }
        .sheet(isPresented: $showingPlayer) { PlayerView() }
        .alert("Playback Error", isPresented: Binding(
            get: { player.errorMessage != nil },
            set: { if !$0 { player.errorMessage = nil } }
        )) { Button("OK", role: .cancel) {} } message: {
            Text(player.errorMessage ?? "Unable to play this song.")
        }
    }
}

extension Color {
    static let mbAccent = Color(red: 0.68, green: 0.44, blue: 1.0)
    static let mbBackground = Color(red: 0.045, green: 0.047, blue: 0.07)
}
