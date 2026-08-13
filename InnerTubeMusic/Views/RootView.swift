import SwiftUI

struct RootView: View {
    private enum AppTab: Hashable {
        case home
        case discover
        case library
        case settings
    }

    @EnvironmentObject private var player: PlayerStore
    @Environment(\.scenePhase) private var scenePhase
    @State private var presentationID = UUID()
    @State private var showingPlayer = false
    @State private var showingQueue = false
    @State private var isSearchKeyboardVisible = false
    @State private var selectedTab: AppTab = .home
    @State private var wasBackgrounded = false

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
        .sheet(isPresented: $showingPlayer) {
            PlayerView(presentationID: presentationID)
        }
        .alert("Playback Error", isPresented: Binding(
            get: { player.errorMessage != nil },
            set: { if !$0 { player.errorMessage = nil } }
        )) {
            Button("OK", role: .cancel) { AppHaptics.lightImpact() }
        } message: {
            Text(player.errorMessage ?? "Unable to play this song.")
        }
        .onAppear {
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
                openNowPlaying()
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
    }

    @ViewBuilder
    private var miniPlayer: some View {
        if player.currentTrack != nil, !isSearchKeyboardVisible {
            MiniPlayerView(showingPlayer: $showingPlayer)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
        }
    }

    private func openNowPlaying() {
        guard player.currentTrack != nil else { return }
        showingQueue = false
        isSearchKeyboardVisible = false
        showingPlayer = true
    }
}

extension Color {
    static let innerTubeAccent = Color(red: 0.68, green: 0.44, blue: 1.0)
    static let innerTubeBackground = Color(red: 0.045, green: 0.047, blue: 0.07)
}
