import SwiftUI

struct MacNowPlayingView: View {
    @EnvironmentObject private var player: PlayerStore
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var progress: PlaybackProgressState
    @EnvironmentObject private var playbackHandoff: PlaybackHandoffCoordinator
    var remoteSummary: RemotePlaybackSummary?
    @State private var isScrubbing = false
    @State private var scrubValue = 0.0

    var body: some View {
        Group {
            if let remoteTrack = remoteSummary?.track {
                nowPlayingContent(
                    track: remoteTrack.lyricsLookupTrack,
                    elapsed: progress.elapsed,
                    duration: progress.duration,
                    isPlaying: remoteTrack.isPlaying,
                    isLoading: false,
                    isRemote: true
                )
            } else if let track = player.currentTrack {
                nowPlayingContent(
                    track: track,
                    elapsed: progress.elapsed,
                    duration: progress.duration,
                    isPlaying: player.isPlaying,
                    isLoading: player.isLoading,
                    isRemote: false
                )
            } else {
                ContentUnavailableView(
                    "Nothing playing",
                    systemImage: "music.note",
                    description: Text("Choose a song from Home, Discover, or your Library.")
                )
            }
        }
        .background(nowPlayingBackground)
        .onAppear { scrubValue = progress.elapsed }
        .onChange(of: progress.elapsed) { _, elapsed in
            if remoteSummary == nil, !isScrubbing { scrubValue = elapsed }
        }
    }

    private func nowPlayingContent(
        track: Track,
        elapsed: Double,
        duration: Double,
        isPlaying: Bool,
        isLoading: Bool,
        isRemote: Bool
    ) -> some View {
        GeometryReader { proxy in
            if proxy.size.width >= 820 {
                HStack(alignment: .center, spacing: 38) {
                    nowPlayingColumn(
                        track,
                        elapsed: elapsed,
                        duration: duration,
                        isPlaying: isPlaying,
                        isLoading: isLoading,
                        isRemote: isRemote
                    )
                    .frame(minWidth: 300, maxWidth: 390)
                    MacPanel(padding: 0) {
                        MacLyricsView(
                            trackOverride: isRemote ? track : nil,
                            allowsSeeking: !isRemote
                        )
                    }
                    .frame(maxWidth: .infinity, maxHeight: 610)
                }
                .padding(38)
            } else {
                ScrollView {
                    VStack(spacing: 32) {
                        nowPlayingColumn(
                            track,
                            elapsed: elapsed,
                            duration: duration,
                            isPlaying: isPlaying,
                            isLoading: isLoading,
                            isRemote: isRemote
                        )
                        .frame(maxWidth: 430)
                        MacPanel(padding: 0) {
                            MacLyricsView(
                                trackOverride: isRemote ? track : nil,
                                allowsSeeking: !isRemote
                            )
                            .frame(minHeight: 430)
                        }
                    }
                    .padding(28)
                    .frame(maxWidth: .infinity)
                }
            }
        }
    }

    private func nowPlayingColumn(
        _ track: Track,
        elapsed: Double,
        duration: Double,
        isPlaying: Bool,
        isLoading: Bool,
        isRemote: Bool
    ) -> some View {
        VStack(alignment: .leading, spacing: 22) {
            ArtworkView(url: track.largeArtwork, cornerRadius: 22)
                .aspectRatio(1, contentMode: .fit)
                .shadow(color: .black.opacity(0.42), radius: 28, y: 16)

            HStack(alignment: .top, spacing: 14) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(track.title)
                        .font(.largeTitle.bold())
                        .fixedSize(horizontal: false, vertical: true)
                    Text(track.artist)
                        .font(.title3.weight(.medium))
                        .foregroundStyle(.secondary)
                    if let album = track.albumName, !album.isEmpty {
                        Text(album)
                            .font(.subheadline)
                            .foregroundStyle(.tertiary)
                    }
                    if isRemote {
                        Text(remotePlaybackLocation)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Color.innerTubeAccent)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

                Spacer(minLength: 8)

                Button {
                    library.toggle(track)
                } label: {
                    Image(systemName: library.contains(track) ? "heart.fill" : "heart")
                        .font(.title2)
                        .foregroundStyle(library.contains(track) ? Color.innerTubeAccent : .secondary)
                }
                .buttonStyle(.borderless)
                .help(library.contains(track) ? "Remove from Library" : "Add to Library")
            }

            VStack(spacing: 12) {
                Slider(
                    value: Binding(
                        get: { isRemote ? elapsed : scrubValue },
                        set: { if !isRemote { scrubValue = $0 } }
                    ),
                    in: 0...max(duration, 1),
                    onEditingChanged: { editing in
                        guard !isRemote else { return }
                        isScrubbing = editing
                        if !editing { player.seek(to: scrubValue) }
                    }
                )
                .tint(.innerTubeAccent)
                .disabled(isRemote)

                HStack {
                    Text(Track.format(time: isRemote ? elapsed : scrubValue))
                    Spacer()
                    if !isRemote, let quality = player.audioQualityLabel {
                        Text(quality)
                            .foregroundStyle(.tertiary)
                    }
                    Spacer()
                    Text(duration > 0 ? Track.format(time: duration) : "0:00")
                }
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
            }

            HStack(spacing: 28) {
                Button { player.previous() } label: {
                    Image(systemName: "backward.fill")
                        .font(.title2)
                }
                .buttonStyle(.borderless)
                .disabled(isRemote)

                if isRemote {
                    Button {
                        Task { await playbackHandoff.takeOver() }
                    } label: {
                        ZStack {
                            Circle()
                                .fill(.white)
                                .frame(width: 54, height: 54)
                            if playbackHandoff.transferPhase.isInProgress {
                                ProgressView()
                                    .tint(Color.innerTubeBackground)
                            } else {
                                Image(systemName: "arrow.triangle.2.circlepath")
                                    .font(.title3.bold())
                                    .foregroundStyle(Color.innerTubeBackground)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                    .disabled(
                        playbackHandoff.transferPhase.isInProgress
                            || !playbackHandoff.canTakeOver
                    )
                    .keyboardShortcut(.return, modifiers: [.command, .shift])
                    .help(takeoverHelp)
                    .accessibilityLabel("Take Over")
                } else {
                    Button { player.togglePlayback() } label: {
                        ZStack {
                            Circle()
                                .fill(.white)
                                .frame(width: 54, height: 54)
                            if isLoading {
                                ProgressView()
                                    .tint(Color.innerTubeBackground)
                            } else {
                                Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                                    .font(.title3.bold())
                                    .foregroundStyle(Color.innerTubeBackground)
                                    .offset(x: isPlaying ? 0 : 2)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                    .help(isPlaying ? "Pause" : "Play")
                }

                Button { player.next() } label: {
                    Image(systemName: "forward.fill")
                        .font(.title2)
                }
                .buttonStyle(.borderless)
                .disabled(isRemote)
            }
            .frame(maxWidth: .infinity)
        }
    }

    private var nowPlayingBackground: some View {
        ZStack {
            Color.innerTubeBackground
            RadialGradient(
                colors: [Color.innerTubeAccent.opacity(0.24), .clear],
                center: .topLeading,
                startRadius: 20,
                endRadius: 760
            )
            LinearGradient(
                colors: [.clear, Color.innerTubeBackground.opacity(0.92)],
                startPoint: .top,
                endPoint: .bottom
            )
        }
        .ignoresSafeArea()
    }

    private var takeoverHelp: String {
        guard let ownerName = remoteOwnerDisplayName else {
            return "Continue playback on this Mac"
        }
        return "Stop playback on \(ownerName) and continue it on this Mac"
    }

    private var remotePlaybackLocation: String {
        "Playing on \(remoteOwnerDisplayName ?? "another device")"
    }

    private var remoteOwnerDisplayName: String? {
        guard let owner = remoteSummary?.owner else { return nil }
        let name = owner.name.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? owner.platform.displayName : name
    }
}
