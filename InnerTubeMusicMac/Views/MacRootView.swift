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
        case .library: "Liked Songs"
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
    @EnvironmentObject private var progress: PlaybackProgressState
    @EnvironmentObject private var playbackHandoff: PlaybackHandoffCoordinator
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @StateObject private var remoteLyrics = LyricsStore(
        choiceStorageKey: "com.eli.innertubemusic.remoteLyricsChoices.v1"
    )
    @State private var selection: MacDestination = .home
    @State private var isInspectorPresented = false
    @State private var presentationID = UUID()

    var body: some View {
        NavigationSplitView(columnVisibility: .constant(.all)) {
            sidebar
                .navigationSplitViewColumnWidth(min: 184, ideal: 214, max: 260)
        } detail: {
            VStack(spacing: 0) {
                NavigationStack {
                    destinationView
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color.innerTubeBackground)
                .toolbar {
                    ToolbarItemGroup(placement: .primaryAction) {
                        if presentedTrack != nil {
                            Button {
                                selection = .nowPlaying
                            } label: {
                                Label("Now Playing", systemImage: "waveform")
                            }
                        }
                    }
                }
                .toolbar(removing: .sidebarToggle)

                if presentedTrack != nil, selection != .nowPlaying {
                    MacPlayerBar(
                        selection: $selection,
                        isInspectorPresented: $isInspectorPresented,
                        remoteSummary: presentedRemoteSummary
                    )
                        .environmentObject(player)
                        .environmentObject(library)
                        .environmentObject(
                            presentedRemoteSummary == nil
                                ? progress
                                : playbackHandoff.remoteProgress
                        )
                        .environmentObject(playbackHandoff)
                }
            }
            .frame(minWidth: 400, maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.innerTubeBackground)
            .overlay(alignment: .trailing) {
                if presentedRemoteSummary == nil,
                   !isInspectorPresented,
                   player.nonAutomixQueueTrackCount > 0 {
                    MacQueueEdgeButton(
                        count: player.nonAutomixQueueTrackCount,
                        action: { setInspectorPresented(true) }
                    )
                    .transition(.move(edge: .trailing).combined(with: .opacity))
                    .zIndex(2)
                }
            }
            .inspector(isPresented: $isInspectorPresented) {
                MacPlaybackInspector(onClose: { setInspectorPresented(false) })
                    .environmentObject(player)
                    .environmentObject(progress)
                    .inspectorColumnWidth(min: 280, ideal: 330, max: 420)
            }
        }
        .navigationSplitViewStyle(.balanced)
        .toolbar(removing: .sidebarToggle)
        .toolbarBackground(.hidden, for: .windowToolbar)
        .tint(.innerTubeAccent)
        .alert("Playback Error", isPresented: Binding(
            get: { player.errorMessage != nil },
            set: { if !$0 { player.errorMessage = nil } }
        )) {
            Button("OK", role: .cancel) {}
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
        .onChange(of: player.currentTrack?.id) { _, _ in
            updateProgressVisibility()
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

    private var sidebar: some View {
        List(selection: $selection) {
            Section("Browse") {
                sidebarRow(.home)
                sidebarRow(.discover)
            }

            Section("Your Music") {
                sidebarRow(.library)
            }

            Section {
                sidebarRow(.settings)
            }
        }
        .listStyle(.sidebar)
        .scrollContentBackground(.hidden)
        .background(Color.innerTubeSidebar)
    }

    private var remoteLyricsLookupTrack: Track? {
        presentedRemoteSummary?.track?.lyricsLookupTrack
    }

    private var presentedRemoteSummary: RemotePlaybackSummary? {
        guard playbackHandoff.shouldPresentRemotePlayback else { return nil }
        return playbackHandoff.remoteSummary
    }

    private var presentedTrack: Track? {
        presentedRemoteSummary?.track?.lyricsLookupTrack ?? player.currentTrack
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
            if let presentedRemoteSummary {
                MacNowPlayingView(remoteSummary: presentedRemoteSummary)
                    .environmentObject(remoteLyrics)
                    .environmentObject(playbackHandoff.remoteProgress)
            } else {
                MacNowPlayingView(remoteSummary: nil)
            }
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

    private func setInspectorPresented(_ isPresented: Bool) {
        guard isInspectorPresented != isPresented else { return }
        withAnimation(reduceMotion ? nil : .snappy(duration: 0.28)) {
            isInspectorPresented = isPresented
        }
    }
}

private struct MacQueueEdgeButton: View {
    let count: Int
    let action: () -> Void

    private var edgeShape: UnevenRoundedRectangle {
        UnevenRoundedRectangle(
            topLeadingRadius: 18,
            bottomLeadingRadius: 18,
            style: .continuous
        )
    }

    var body: some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: "text.line.first.and.arrowtriangle.forward")
                    .font(.body.weight(.semibold))
                Text("\(count)")
                    .font(.caption2.bold().monospacedDigit())
            }
            .foregroundStyle(.white)
            .frame(width: 46, height: 68)
            .background(.ultraThinMaterial, ignoresSafeAreaEdges: [])
            .background(Color.innerTubeAccent.opacity(0.24), in: edgeShape)
            .clipShape(edgeShape)
            .overlay {
                edgeShape.stroke(.white.opacity(0.12), lineWidth: 1)
            }
            .shadow(color: .black.opacity(0.3), radius: 12, x: -4, y: 4)
        }
        .buttonStyle(.plain)
        .help("Show Queue")
        .accessibilityLabel("Open queue")
        .accessibilityValue("\(count) \(count == 1 ? "song" : "songs")")
    }
}
