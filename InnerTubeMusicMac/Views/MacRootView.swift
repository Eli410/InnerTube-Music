import SwiftUI

enum MacDestination: String, CaseIterable, Identifiable {
    case home
    case discover
    case library
    case nowPlaying
    case settings

    var id: Self { self }

    var title: String {
        switch self {
        case .home: "Home"
        case .discover: "Discover"
        case .library: "Library"
        case .nowPlaying: "Now Playing"
        case .settings: "Settings"
        }
    }

    var systemImage: String {
        switch self {
        case .home: "house.fill"
        case .discover: "magnifyingglass"
        case .library: "heart.fill"
        case .nowPlaying: "waveform"
        case .settings: "gearshape.fill"
        }
    }
}

struct MacRootView: View {
    @EnvironmentObject private var player: PlayerStore
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var lyrics: LyricsStore
    @EnvironmentObject private var progress: PlaybackProgressState
    @Environment(\.scenePhase) private var scenePhase
    @State private var selection: MacDestination = .home
    @State private var columnVisibility: NavigationSplitViewVisibility = .all
    @State private var isInspectorPresented = false
    @State private var presentationID = UUID()

    var body: some View {
        NavigationSplitView(columnVisibility: $columnVisibility) {
            sidebar
                .navigationSplitViewColumnWidth(min: 184, ideal: 214, max: 260)
        } detail: {
            NavigationStack {
                destinationView
            }
            .frame(minWidth: 400, maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.innerTubeBackground)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if player.currentTrack != nil {
                    MacPlayerBar(
                        selection: $selection,
                        isInspectorPresented: $isInspectorPresented
                    )
                    // Safe-area and inspector content are hosted outside the
                    // immediate view subtree on macOS. Pass the dependencies
                    // into those presentation boundaries explicitly.
                    .environmentObject(player)
                    .environmentObject(library)
                    .environmentObject(progress)
                }
            }

            .toolbar {
                ToolbarItemGroup(placement: .primaryAction) {
                    if player.currentTrack != nil {
                        Button {
                            selection = .nowPlaying
                        } label: {
                            Label("Now Playing", systemImage: "waveform")
                        }

                        Button {
                            isInspectorPresented.toggle()
                        } label: {
                            Label(
                                isInspectorPresented ? "Hide Queue and Lyrics" : "Show Queue and Lyrics",
                                systemImage: "sidebar.trailing"
                            )
                        }
                    }
                }
            }
        }
        .navigationSplitViewStyle(.balanced)
        .inspector(isPresented: $isInspectorPresented) {
            MacPlaybackInspector()
                .environmentObject(player)
                .environmentObject(lyrics)
                .environmentObject(progress)
                .inspectorColumnWidth(min: 280, ideal: 330, max: 420)
        }
        .tint(.innerTubeAccent)
        .alert("Playback Error", isPresented: Binding(
            get: { player.errorMessage != nil },
            set: { if !$0 { player.errorMessage = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(player.errorMessage ?? "Unable to play this song.")
        }
        .onAppear {
            updatePresentationState(for: scenePhase)
        }
        .onDisappear {
            player.setProgressPresentationVisible(false, for: presentationID)
            player.setPresentationActive(false, for: presentationID)
        }
        .onChange(of: scenePhase) { _, newPhase in
            updatePresentationState(for: newPhase)
        }
        .onChange(of: selection) { _, _ in
            updateProgressVisibility()
        }
        .onChange(of: isInspectorPresented) { _, _ in
            updateProgressVisibility()
        }
        .onChange(of: player.currentTrack?.id) { _, _ in
            updateProgressVisibility()
        }
    }

    private var sidebar: some View {
        List(selection: $selection) {
            Section("Browse") {
                sidebarRow(.home)
                sidebarRow(.discover)
            }

            Section("Your Music") {
                sidebarRow(.library)
                if player.currentTrack != nil {
                    sidebarRow(.nowPlaying)
                }
            }

            Section {
                sidebarRow(.settings)
            }
        }
        .listStyle(.sidebar)
        .scrollContentBackground(.hidden)
        .background(Color.innerTubeSidebar)
        .navigationTitle("InnerTube Music")
    }

    private func sidebarRow(_ destination: MacDestination) -> some View {
        Label(destination.title, systemImage: destination.systemImage)
            .tag(destination)
    }

    @ViewBuilder
    private var destinationView: some View {
        switch selection {
        case .home:
            MacHomeView {
                selection = .discover
            }
        case .discover:
            MacSearchView()
        case .library:
            MacLibraryView()
        case .nowPlaying:
            MacNowPlayingView()
        case .settings:
            MacSettingsView()
        }
    }

    private func updatePresentationState(for phase: ScenePhase) {
        player.setPresentationActive(phase == .active, for: presentationID)
        updateProgressVisibility()
    }

    private func updateProgressVisibility() {
        player.setProgressPresentationVisible(
            player.currentTrack != nil,
            for: presentationID
        )
    }
}
