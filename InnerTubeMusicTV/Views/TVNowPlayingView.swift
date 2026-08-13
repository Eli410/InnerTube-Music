import SwiftUI

struct TVNowPlayingView: View {
    private enum FocusedControl: Hashable {
        case previous
        case playPause
        case next
        case queue
    }

    @EnvironmentObject private var companion: TVCompanionStore
    @Binding var showingQueue: Bool
    @FocusState private var focusedControl: FocusedControl?

    var body: some View {
        GeometryReader { geometry in
            HStack(spacing: 76) {
                nowPlayingColumn
                    .frame(width: geometry.size.width * 0.36)

                TVLyricsView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .padding(.horizontal, 86)
            .padding(.vertical, 66)
        }
        .onAppear {
            focusedControl = .playPause
        }
    }

    private var nowPlayingColumn: some View {
        VStack(alignment: .leading, spacing: 28) {
            artwork

            if let track = companion.track {
                VStack(alignment: .leading, spacing: 9) {
                    Text(track.title)
                        .font(.system(size: 42, weight: .bold, design: .rounded))
                        .lineLimit(2)
                        .minimumScaleFactor(0.72)

                    Text(track.artist)
                        .font(.title2.weight(.medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)

                    if let album = track.album, !album.isEmpty {
                        Text(album)
                            .font(.headline)
                            .foregroundStyle(.tertiary)
                            .lineLimit(1)
                    }
                }
            }

            playbackTimeline
            transportControls

            if let error = companion.state?.errorMessage {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(.orange)
                    .lineLimit(2)
            }
        }
        .frame(maxHeight: .infinity, alignment: .center)
    }

    private var artwork: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 26, style: .continuous)
                .fill(.white.opacity(0.07))

            if let image = companion.artwork {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                Image(systemName: "music.note")
                    .font(.system(size: 110, weight: .medium))
                    .foregroundStyle(.white.opacity(0.28))
            }
        }
        .aspectRatio(1, contentMode: .fit)
        .frame(maxWidth: 535)
        .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 26, style: .continuous)
                .stroke(.white.opacity(0.12), lineWidth: 1)
        }
        .shadow(color: .black.opacity(0.45), radius: 32, y: 18)
    }

    private var playbackTimeline: some View {
        VStack(spacing: 9) {
            ProgressView(value: companion.elapsed, total: max(companion.duration, 1))
                .tint(.white)

            HStack {
                Text(Self.formatTime(companion.elapsed))
                Spacer()
                if companion.playbackStatus == .loading {
                    Label("Loading", systemImage: "arrow.triangle.2.circlepath")
                }
                Text("−\(Self.formatTime(max(companion.duration - companion.elapsed, 0)))")
            }
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)
        }
    }

    private var transportControls: some View {
        HStack(spacing: 15) {
            transportButton("gobackward.10", accessibilityLabel: "Back 10 seconds") {
                companion.seekBy(-10)
            }

            transportButton("backward.fill", accessibilityLabel: "Previous") {
                companion.previous()
            }
            .focused($focusedControl, equals: .previous)

            transportButton(
                companion.isPlaybackActive ? "pause.fill" : "play.fill",
                accessibilityLabel: companion.isPlaybackActive ? "Pause" : "Play",
                prominent: true
            ) {
                companion.togglePlayback()
            }
            .focused($focusedControl, equals: .playPause)

            transportButton("forward.fill", accessibilityLabel: "Next") {
                companion.next()
            }
            .focused($focusedControl, equals: .next)

            transportButton("goforward.10", accessibilityLabel: "Forward 10 seconds") {
                companion.seekBy(10)
            }

            transportButton("list.bullet", accessibilityLabel: "Queue") {
                showingQueue = true
            }
            .focused($focusedControl, equals: .queue)
        }
        .controlSize(.large)
    }

    @ViewBuilder
    private func transportButton(
        _ systemName: String,
        accessibilityLabel: String,
        prominent: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        if prominent {
            Button(action: action) {
                transportButtonLabel(systemName, prominent: true)
            }
            .buttonStyle(.borderedProminent)
            .accessibilityLabel(accessibilityLabel)
        } else {
            Button(action: action) {
                transportButtonLabel(systemName, prominent: false)
            }
            .buttonStyle(.bordered)
            .accessibilityLabel(accessibilityLabel)
        }
    }

    private func transportButtonLabel(_ systemName: String, prominent: Bool) -> some View {
        Image(systemName: systemName)
            .font(.title2.weight(.semibold))
            .frame(width: prominent ? 58 : 45, height: 48)
    }

    private static func formatTime(_ value: Double) -> String {
        guard value.isFinite, value >= 0 else { return "0:00" }
        let seconds = Int(value.rounded(.down))
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }
}
