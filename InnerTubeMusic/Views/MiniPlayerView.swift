import SwiftUI

struct MiniPlayerView: View {
    @EnvironmentObject private var player: PlayerStore
    @EnvironmentObject private var playbackHandoff: PlaybackHandoffCoordinator
    @Binding var showingPlayer: Bool
    var remoteSummary: RemotePlaybackSummary?

    init(
        showingPlayer: Binding<Bool>,
        remoteSummary: RemotePlaybackSummary? = nil
    ) {
        _showingPlayer = showingPlayer
        self.remoteSummary = remoteSummary
    }

    var body: some View {
        Button {
            AppHaptics.mediumImpact()
            showingPlayer = true
        } label: {
            HStack(spacing: 11) {
                if let track = displayedTrack {
                    ArtworkView(url: track.artwork, cornerRadius: 9)
                        .frame(width: 46, height: 46)
                        .clipShape(RoundedRectangle(cornerRadius: 9))
                    VStack(alignment: .leading, spacing: remoteSummary == nil ? 3 : 1) {
                        Text(track.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                        Text(track.artist).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        if let remotePlaybackStatus {
                            Text(remotePlaybackStatus)
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(Color.innerTubeAccent)
                                .lineLimit(1)
                        }
                    }
                }
                Spacer()
                if player.isLoading && remoteSummary == nil {
                    ProgressView().tint(.white).frame(width: 42, height: 42)
                } else {
                    Button {
                        AppHaptics.mediumImpact()
                        if remoteSummary != nil {
                            Task { await playbackHandoff.takeOver() }
                        } else {
                            player.togglePlayback()
                        }
                    } label: {
                        ZStack {
                            if isTakingOver {
                                ProgressView().tint(.white)
                            } else {
                                Image(
                                    systemName: remoteSummary == nil
                                        ? (player.isPlaying ? "pause.fill" : "play.fill")
                                        : "arrow.triangle.2.circlepath"
                                )
                                .font(.title3)
                            }
                        }
                        .frame(width: 42, height: 42)
                    }
                    .buttonStyle(.plain)
                    .disabled(
                        remoteSummary != nil
                            && (isTakingOver || !playbackHandoff.canTakeOver)
                    )
                    .accessibilityLabel(
                        remoteSummary == nil
                            ? (player.isPlaying ? "Pause" : "Play")
                            : (isTakingOver ? "Moving playback" : "Take Over")
                    )
                    .accessibilityHint(
                        remoteSummary == nil
                            ? ""
                            : "Continues this song on this device"
                    )
                }
                Button {
                    AppHaptics.mediumImpact()
                    player.next()
                } label: {
                    Image(systemName: "forward.fill").frame(width: 36, height: 42)
                }.buttonStyle(.plain)
                    .disabled(remoteSummary != nil)
                    .opacity(remoteSummary == nil ? 1 : 0.35)
            }
            .padding(7)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 17))
            .overlay(RoundedRectangle(cornerRadius: 17).stroke(.white.opacity(0.08)))
        }
        .buttonStyle(.plain)
    }

    private var displayedTrack: Track? {
        remoteSummary?.track?.lyricsLookupTrack ?? player.currentTrack
    }

    private var isTakingOver: Bool {
        remoteSummary != nil && playbackHandoff.transferPhase.isInProgress
    }

    private var remotePlaybackStatus: String? {
        guard let owner = remoteSummary?.owner else { return nil }
        let name = owner.name.trimmingCharacters(in: .whitespacesAndNewlines)
        return "Playing on \(name.isEmpty ? owner.platform.displayName : name)"
    }

}
