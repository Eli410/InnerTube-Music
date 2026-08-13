import SwiftUI

struct TVLyricsView: View {
    @EnvironmentObject private var companion: TVCompanionStore

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            HStack {
                Text("Lyrics")
                    .font(.title2.weight(.bold))

                Spacer()

                if companion.lyrics?.status == .available,
                   let precision = companion.lyrics?.lyrics?.precision {
                    Text(precision.capitalized)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(.white.opacity(0.08), in: Capsule())
                }
            }

            Group {
                switch companion.lyrics?.status {
                case .available:
                    if let lyrics = companion.lyrics?.lyrics {
                        TVSyncedLyricsView(lyrics: lyrics)
                    }
                case .loading, .none:
                    lyricsStatus(
                        title: "Loading lyrics…",
                        symbol: "ellipsis",
                        spinning: true
                    )
                case .unavailable:
                    lyricsStatus(
                        title: "Lyrics aren’t available for this song.",
                        symbol: "text.quote"
                    )
                case .failed:
                    lyricsStatus(
                        title: companion.lyrics?.message ?? "Lyrics could not be loaded.",
                        symbol: "exclamationmark.triangle"
                    )
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .padding(36)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 30, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 30, style: .continuous)
                .stroke(.white.opacity(0.1), lineWidth: 1)
        }
    }

    private func lyricsStatus(
        title: String,
        symbol: String,
        spinning: Bool = false
    ) -> some View {
        VStack(spacing: 20) {
            if spinning {
                ProgressView()
                    .controlSize(.large)
            } else {
                Image(systemName: symbol)
                    .font(.system(size: 58, weight: .medium))
                    .foregroundStyle(.secondary)
            }
            Text(title)
                .font(.title3.weight(.medium))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct TVSyncedLyricsView: View {
    @EnvironmentObject private var companion: TVCompanionStore
    let lyrics: TVCompanionLyrics

    private var activeLineIndex: Int? {
        if let exact = lyrics.activeLineIndex(at: companion.elapsed) {
            return exact
        }
        return lyrics.lines.lastIndex(where: { $0.startTime <= companion.elapsed })
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical) {
                LazyVStack(alignment: .leading, spacing: 25) {
                    ForEach(lyrics.lines) { line in
                        lyricText(line)
                            .font(.system(
                                size: line.index == activeLineIndex ? 34 : 29,
                                weight: line.index == activeLineIndex ? .bold : .semibold,
                                design: .rounded
                            ))
                            .opacity(line.index == activeLineIndex ? 1 : 0.38)
                            .scaleEffect(
                                line.index == activeLineIndex ? 1 : 0.985,
                                anchor: .leading
                            )
                            .id(line.index)
                            .animation(.easeOut(duration: 0.25), value: activeLineIndex)
                    }
                }
                .padding(.vertical, 280)
                .padding(.horizontal, 8)
            }
            .scrollIndicators(.hidden)
            .allowsHitTesting(false)
            .onAppear {
                scroll(to: activeLineIndex, using: proxy, animated: false)
            }
            .onChange(of: activeLineIndex) { _, index in
                scroll(to: index, using: proxy, animated: true)
            }
        }
        .mask {
            LinearGradient(
                stops: [
                    .init(color: .clear, location: 0),
                    .init(color: .white, location: 0.12),
                    .init(color: .white, location: 0.88),
                    .init(color: .clear, location: 1)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
        }
    }

    private func lyricText(_ line: TVCompanionLyricLine) -> Text {
        guard line.index == activeLineIndex, !line.words.isEmpty else {
            return Text(line.text)
        }

        let activeWord = line.activeWordIndex(at: companion.elapsed)
        return line.words.enumerated().reduce(Text("")) { result, element in
            let (index, word) = element
            let color: Color = index == activeWord ? .indigo : .white
            return result + Text(word.text).foregroundColor(color)
        }
    }

    private func scroll(
        to index: Int?,
        using proxy: ScrollViewProxy,
        animated: Bool
    ) {
        guard let index else { return }
        let action = { proxy.scrollTo(index, anchor: .center) }
        if animated {
            withAnimation(.easeInOut(duration: 0.45), action)
        } else {
            action()
        }
    }
}
