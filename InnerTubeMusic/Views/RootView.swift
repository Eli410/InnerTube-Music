import SwiftUI

struct RootView: View {
    private enum AppTab: Hashable {
        case home
        case discover
        case library
        case settings
    }

    @EnvironmentObject private var player: PlayerStore
    @EnvironmentObject private var playbackHandoff: PlaybackHandoffCoordinator
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var remoteLyrics = LyricsStore(
        choiceStorageKey: "com.eli.innertubemusic.remoteLyricsChoices.v1"
    )
    @State private var presentationID = UUID()
    @State private var showingPlayer = false
    @State private var showingQueue = false
    @State private var isSearchKeyboardVisible = false
    @State private var selectedTab: AppTab = .home
    @State private var wasBackgrounded = false
    @StateObject private var shazam = ShazamRouter.shared

    var body: some View {
        TabView(selection: $selectedTab) {
            HomeView {
                selectedTab = .discover
            }
                .safeAreaInset(edge: .bottom, spacing: 0) { miniPlayer }
                .tabItem { Label("Home", systemImage: "house.fill") }
                .tag(AppTab.home)

            SearchView(isSearchKeyboardVisible: $isSearchKeyboardVisible)
                .safeAreaInset(edge: .bottom, spacing: 0) { miniPlayer }
                .tabItem { Label("Discover", systemImage: "magnifyingglass") }
                .tag(AppTab.discover)

            LibraryView()
                .safeAreaInset(edge: .bottom, spacing: 0) { miniPlayer }
                .tabItem { Label("Library", systemImage: "heart.fill") }
                .tag(AppTab.library)

            SettingsView()
                .safeAreaInset(edge: .bottom, spacing: 0) { miniPlayer }
                .tabItem { Label("Settings", systemImage: "gearshape.fill") }
                .tag(AppTab.settings)
        }
        .tint(.innerTubeAccent)
        .overlay {
            QueueDrawer(isPresented: $showingQueue)
            .opacity(isSearchKeyboardVisible ? 0 : 1)
            .allowsHitTesting(!isSearchKeyboardVisible)
            .accessibilityHidden(isSearchKeyboardVisible)
        }
        .sheet(isPresented: Binding(
            get: { showingPlayer || shazam.request != nil },
            set: { isPresented in
                if !isPresented {
                    showingPlayer = false
                    shazam.request = nil
                }
            }
        ), onDismiss: shazam.didDismiss) {
            if let request = shazam.request {
                ShazamSearchView(request: request)
                    .id(request.id)
            } else if let remoteSummary = displayedRemoteSummary {
                PlayerView(
                    presentationID: presentationID,
                    progress: playbackHandoff.remoteProgress,
                    remoteSummary: remoteSummary
                )
                .environmentObject(remoteLyrics)
            } else {
                PlayerView(
                    presentationID: presentationID,
                    progress: player.progress
                )
            }
        }
        .onChange(of: shazam.request?.id) { _, id in
            if id != nil {
                showingPlayer = false
                showingQueue = false
                isSearchKeyboardVisible = false
            }
        }
        .alert("Playback Error", isPresented: Binding(
            get: { player.errorMessage != nil },
            set: { if !$0 { player.errorMessage = nil } }
        )) {
            Button("OK", role: .cancel) { AppHaptics.lightImpact() }
        } message: {
            Text(player.errorMessage ?? "Unable to play this song.")
        }
        .alert("Playback Handoff", isPresented: Binding(
            get: { playbackHandoff.transferError != nil },
            set: { if !$0 { playbackHandoff.clearTransferError() } }
        )) {
            Button("OK", role: .cancel) { playbackHandoff.clearTransferError() }
        } message: {
            Text(playbackHandoff.transferError ?? "Unable to move playback.")
        }
        .onAppear {
            shazam.receiveSharedSong()
            player.setPresentationActive(
                scenePhase == .active,
                for: presentationID
            )
            player.setProgressPresentationVisible(
                showingPlayer,
                for: presentationID
            )
        }
        .onDisappear {
            player.setProgressPresentationVisible(false, for: presentationID)
            player.setPresentationActive(false, for: presentationID)
        }
        .onChange(of: scenePhase) { _, newPhase in
            player.setPresentationActive(
                newPhase == .active,
                for: presentationID
            )
            if newPhase == .background {
                wasBackgrounded = true
            } else if newPhase == .active, wasBackgrounded {
                wasBackgrounded = false
                // System Now Playing surfaces don't identify themselves when
                // they foreground the app, so use the scene transition.
                shazam.receiveSharedSong()
                if shazam.request == nil { openNowPlaying() }
            }
        }
        .onChange(of: showingPlayer) { _, isVisible in
            player.setProgressPresentationVisible(
                isVisible,
                for: presentationID
            )
        }
        .onChange(of: isSearchKeyboardVisible) { _, isVisible in
            if isVisible {
                showingQueue = false
            }
        }
        .onChange(of: selectedTab) { _, _ in
            AppHaptics.selection()
        }
        .onOpenURL { url in
            guard NowPlayingDeepLink.matches(url) else { return }
            openNowPlaying()
        }
        .userActivity(
            PlaybackHandoffActivityKeys.activityType,
            isActive: playbackHandoff.shouldAdvertise
        ) { activity in
            playbackHandoff.configure(activity)
        }
        .onContinueUserActivity(
            PlaybackHandoffActivityKeys.activityType
        ) { activity in
            playbackHandoff.continueUserActivity(activity)
        }
        .task {
            await playbackHandoff.refresh()
        }
        .task(id: remoteLyricsLookupTrack) {
            guard let remoteLyricsLookupTrack else { return }
            await loadRemoteLyrics(remoteLyricsLookupTrack)
        }
    }

    @ViewBuilder
    private var miniPlayer: some View {
        if !isSearchKeyboardVisible {
            if let remoteSummary = displayedRemoteSummary {
                MiniPlayerView(
                    showingPlayer: $showingPlayer,
                    remoteSummary: remoteSummary
                )
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
            } else if player.currentTrack != nil {
                MiniPlayerView(showingPlayer: $showingPlayer)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
            }
        }
    }

    private func openNowPlaying() {
        guard player.currentTrack != nil || displayedRemoteSummary?.track != nil else { return }
        showingQueue = false
        isSearchKeyboardVisible = false
        showingPlayer = true
    }

    private var remoteLyricsLookupTrack: Track? {
        displayedRemoteSummary?.track?.lyricsLookupTrack
    }

    private var displayedRemoteSummary: RemotePlaybackSummary? {
        guard playbackHandoff.shouldPresentRemotePlayback,
              playbackHandoff.remoteSummary?.track != nil else { return nil }
        return playbackHandoff.remoteSummary
    }

    private func loadRemoteLyrics(_ track: Track) async {
        await remoteLyrics.load(track)
        guard case .failed = remoteLyrics.phase else { return }

        do {
            try await Task.sleep(nanoseconds: 2_000_000_000)
        } catch {
            return
        }
        guard remoteLyricsLookupTrack == track else { return }
        await remoteLyrics.load(track, force: true)
    }
}

extension Color {
    static let innerTubeAccent = Color(red: 0.68, green: 0.44, blue: 1.0)
    static let innerTubeBackground = Color(red: 0.045, green: 0.047, blue: 0.07)
}
