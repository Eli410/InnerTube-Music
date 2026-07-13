import SwiftUI

struct LyricsView: View {
    @EnvironmentObject private var player: PlayerStore
    @EnvironmentObject private var lyricsStore: LyricsStore
    let track: Track

    var body: some View {
        VStack(spacing: 14) {
            header
            content
        }
        .accessibilityElement(children: .contain)
    }

    private var header: some View {
        HStack(spacing: 11) {
            ArtworkView(url: track.artwork, cornerRadius: 9)
                .frame(width: 48, height: 48)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(track.title)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                Text(track.artist)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            if case .available(let lyrics) = lyricsStore.phase {
                VStack(alignment: .trailing, spacing: 3) {
                    Text(lyrics.precision.label)
                        .font(.caption2.bold())
                        .tracking(0.7)
                        .foregroundStyle(Color.mbAccent)
                    Text(lyrics.source)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(10)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(.white.opacity(0.08)))
    }

    @ViewBuilder
    private var content: some View {
        switch lyricsStore.phase {
        case .idle, .loading:
            lyricsMessage(
                icon: "quote.bubble",
                title: "Finding synced lyrics",
                detail: "Checking for the best timed version…",
                showsProgress: true
            )
        case .available(let lyrics):
            SyncedLyricsScrollView(lyrics: lyrics)
        case .unavailable:
            lyricsMessage(
                icon: "quote.bubble",
                title: "No synced lyrics",
                detail: "Only timed lyrics are shown. Static lyrics are intentionally left out."
            )
        case .failed(let message):
            lyricsMessage(
                icon: "wifi.exclamationmark",
                title: "Lyrics unavailable",
                detail: message
            )
        }
    }

    private func lyricsMessage(
        icon: String,
        title: String,
        detail: String,
        showsProgress: Bool = false
    ) -> some View {
        VStack(spacing: 12) {
            Spacer()
            if showsProgress {
                ProgressView().tint(.white)
            } else {
                Image(systemName: icon)
                    .font(.title2)
                    .foregroundStyle(.secondary)
            }
            Text(title)
                .font(.headline)
            Text(detail)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 280)
            if !showsProgress {
                Button("Try Again") {
                    Task { await lyricsStore.load(track, force: true) }
                }
                .buttonStyle(.bordered)
                .tint(.white)
                .padding(.top, 2)
            }
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct SyncedLyricsScrollView: View {
    @EnvironmentObject private var player: PlayerStore
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let lyrics: SyncedLyrics

    private var activeLine: Int? {
        lyrics.activeLineIndex(at: player.elapsed)
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical, showsIndicators: false) {
                LazyVStack(alignment: .leading, spacing: 20) {
                    Color.clear.frame(height: 80)
                    ForEach(lyrics.lines.indices, id: \.self) { index in
                        Button {
                            player.seek(to: lyrics.lines[index].startTime)
                        } label: {
                            lyricText(for: index)
                                .font(.title3.weight(index == activeLine ? .bold : .semibold))
                                .multilineTextAlignment(.leading)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .frame(minHeight: 44, alignment: .leading)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .id(index)
                        .accessibilityLabel(lyrics.lines[index].text)
                        .accessibilityHint("Seeks to this lyric")
                        .accessibilityAddTraits(index == activeLine ? .isSelected : [])
                    }
                    Color.clear.frame(height: 100)
                }
                .padding(.horizontal, 4)
            }
            .mask {
                LinearGradient(
                    stops: [
                        .init(color: .clear, location: 0),
                        .init(color: .white, location: 0.09),
                        .init(color: .white, location: 0.88),
                        .init(color: .clear, location: 1)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            }
            .onChange(of: activeLine, initial: true) { _, newValue in
                guard let newValue else { return }
                if reduceMotion {
                    proxy.scrollTo(newValue, anchor: .center)
                } else {
                    withAnimation(.easeInOut(duration: 0.35)) {
                        proxy.scrollTo(newValue, anchor: .center)
                    }
                }
            }
        }
    }

    private func lyricText(for index: Int) -> Text {
        let line = lyrics.lines[index]
        guard index == activeLine, !line.words.isEmpty else {
            let opacity: Double
            if let activeLine {
                opacity = index < activeLine ? 0.34 : 0.58
            } else {
                opacity = player.elapsed >= line.endTime ? 0.34 : 0.58
            }
            return Text(line.text).foregroundColor(.white.opacity(opacity))
        }

        let activeWord = line.activeWordIndex(at: player.elapsed)
        return line.words.indices.reduce(Text("")) { result, wordIndex in
            let color: Color
            if line.words[wordIndex].endTime <= player.elapsed {
                color = Color.mbAccent.opacity(0.9)
            } else if wordIndex == activeWord {
                color = .white
            } else {
                color = .white.opacity(0.38)
            }
            return result + Text(line.words[wordIndex].text).foregroundColor(color)
        }
    }
}
