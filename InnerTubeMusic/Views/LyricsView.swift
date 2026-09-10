import SwiftUI

struct LyricsView: View {
    @EnvironmentObject private var lyricsStore: LyricsStore
    let track: Track
    let onShowArtwork: () -> Void
    let onSeek: ((Double) -> Void)?

    init(
        track: Track,
        onShowArtwork: @escaping () -> Void,
        onSeek: ((Double) -> Void)? = nil
    ) {
        self.track = track
        self.onShowArtwork = onShowArtwork
        self.onSeek = onSeek
    }

    var body: some View {
        VStack(spacing: 14) {
            header
            content
        }
        .accessibilityElement(children: .contain)
    }

    private var header: some View {
        HStack(spacing: 0) {
            Button(action: onShowArtwork) {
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
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                }
                .frame(maxWidth: .infinity)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Show song details for \(track.title)")

            if showsChangeLyricsButton {
                Button {
                    AppHaptics.lightImpact()
                    startBroaderSearch()
                } label: {
                    Image(systemName: "text.magnifyingglass")
                        .font(.body.weight(.semibold))
                        .frame(width: 48, height: 48)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Find different lyrics")
                .accessibilityHint("Searches for other synced lyrics versions")
            }
        }
        .padding(10)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(.white.opacity(0.08)))
    }

    private var showsChangeLyricsButton: Bool {
        guard lyricsStore.currentTrackID == track.id else { return false }
        guard case .idle = lyricsStore.candidateSearchPhase else { return false }
        if case .available = lyricsStore.phase { return true }
        return false
    }

    @ViewBuilder
    private var content: some View {
        if lyricsStore.currentTrackID != track.id {
            lyricsMessage(
                icon: "quote.bubble",
                title: "Finding lyrics",
                detail: "Checking for lyrics…",
                showsProgress: true
            )
        } else {
            switch lyricsStore.candidateSearchPhase {
            case .idle:
                standardContent
            case .searching:
                candidateStatus(
                    icon: "text.magnifyingglass",
                    title: "Searching more matches",
                    detail: "Checking alternate titles, artist credits, albums, and broader keywords.",
                    showsProgress: true,
                    secondaryTitle: "Cancel",
                    secondaryAction: lyricsStore.dismissBroaderSearch
                )
            case .results(let candidates):
                LyricsCandidatePicker(
                    candidates: candidates,
                    selectedCandidateID: lyricsStore.rememberedCandidateID(for: track),
                    onSelect: { candidate in
                        AppHaptics.selection()
                        lyricsStore.select(candidate, for: track)
                        AppHaptics.success()
                    },
                    onCancel: lyricsStore.dismissBroaderSearch
                )
            case .empty:
                candidateStatus(
                    icon: "quote.bubble",
                    title: "No other synced lyrics",
                    detail: "No usable alternate versions were found for this song.",
                    primaryTitle: "Search Again",
                    primaryAction: startBroaderSearch,
                    secondaryTitle: "Back",
                    secondaryAction: lyricsStore.dismissBroaderSearch
                )
            case .failed(let message):
                candidateStatus(
                    icon: "wifi.exclamationmark",
                    title: "Couldn’t search lyrics",
                    detail: message,
                    primaryTitle: "Try Again",
                    primaryAction: startBroaderSearch,
                    secondaryTitle: "Back",
                    secondaryAction: lyricsStore.dismissBroaderSearch
                )
            }
        }
    }

    @ViewBuilder
    private var standardContent: some View {
        switch lyricsStore.phase {
        case .idle, .loading:
            lyricsMessage(
                icon: "quote.bubble",
                title: "Finding lyrics",
                detail: "Checking for lyrics…",
                showsProgress: true
            )
        case .available(let lyrics):
            SyncedLyricsScrollView(
                lyrics: lyrics,
                onSeek: onSeek
            )
                .id(track.id)
        case .unavailable:
            lyricsMessage(
                icon: "quote.bubble",
                title: "No lyrics"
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
        detail: String? = nil,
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
            if let detail {
                Text(detail)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 280)
            }
            if !showsProgress {
                Button("Try Broader Search") {
                    AppHaptics.mediumImpact()
                    startBroaderSearch()
                }
                .buttonStyle(.bordered)
                .tint(.white)
                .padding(.top, 2)
                .accessibilityHint("Searches alternate titles, artist credits, album metadata, and broad keywords")
            }
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func candidateStatus(
        icon: String,
        title: String,
        detail: String,
        showsProgress: Bool = false,
        primaryTitle: String? = nil,
        primaryAction: (() -> Void)? = nil,
        secondaryTitle: String? = nil,
        secondaryAction: (() -> Void)? = nil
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
                .frame(maxWidth: 300)
            if primaryTitle != nil || secondaryTitle != nil {
                HStack(spacing: 10) {
                    if let secondaryTitle, let secondaryAction {
                        Button(secondaryTitle, action: secondaryAction)
                            .buttonStyle(.bordered)
                    }
                    if let primaryTitle, let primaryAction {
                        Button(primaryTitle, action: primaryAction)
                            .buttonStyle(.borderedProminent)
                            .tint(.innerTubeAccent)
                    }
                }
                .padding(.top, 2)
            } else if let secondaryTitle, let secondaryAction {
                Button(secondaryTitle, action: secondaryAction)
                    .buttonStyle(.bordered)
                    .padding(.top, 2)
            }
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func startBroaderSearch() {
        Task { await lyricsStore.searchBroader(track) }
    }
}

private struct LyricsCandidatePicker: View {
    let candidates: [LyricsSearchCandidate]
    let selectedCandidateID: Int?
    let onSelect: (LyricsSearchCandidate) -> Void
    let onCancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Choose synced lyrics")
                        .font(.headline)
                    Text("Previews follow the song. Your choice will be remembered.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                Button(action: onCancel) {
                    Image(systemName: "xmark")
                        .font(.caption.bold())
                        .frame(width: 32, height: 32)
                        .background(.white.opacity(0.08), in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Close lyrics choices")
            }
            .padding(.horizontal, 4)

            ScrollView(.vertical, showsIndicators: false) {
                LazyVStack(spacing: 10) {
                    ForEach(candidates.prefix(4)) { candidate in
                        LyricsCandidateRow(
                            candidate: candidate,
                            isSelected: selectedCandidateID == candidate.id,
                            action: { onSelect(candidate) }
                        )
                    }
                }
                .padding(.bottom, 4)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }
}

private struct LyricsCandidateRow: View {
    @EnvironmentObject private var progress: PlaybackProgressState
    let candidate: LyricsSearchCandidate
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        let preview = candidate.lyrics.previewLine(at: progress.elapsed)
        Button(action: action) {
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 5) {
                    Text(candidate.title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Text(candidate.artist)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    HStack(spacing: 6) {
                        Image(systemName: "quote.opening")
                            .font(.caption2)
                            .foregroundStyle(Color.innerTubeAccent)
                        Text(preview?.text ?? "Synced lyrics available")
                            .font(.caption)
                            .foregroundStyle(Color.primary.opacity(0.82))
                            .lineLimit(1)
                    }
                    HStack(spacing: 8) {
                        if let preview {
                            Text(Track.format(time: preview.startTime))
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.tertiary)
                        }
                        Text(candidate.lyrics.precision.label)
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(Color.innerTubeAccent)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(Color.innerTubeAccent.opacity(0.14), in: Capsule())
                    }
                }
                Spacer(minLength: 4)
                Image(systemName: isSelected ? "checkmark.circle.fill" : "chevron.right")
                    .font(isSelected ? .body : .caption.bold())
                    .foregroundStyle(isSelected ? Color.innerTubeAccent : .secondary)
            }
            .padding(13)
            .frame(maxWidth: .infinity, minHeight: 86, alignment: .leading)
            .background(.white.opacity(0.055), in: RoundedRectangle(cornerRadius: 15))
            .overlay {
                RoundedRectangle(cornerRadius: 15)
                    .stroke(
                        isSelected ? Color.innerTubeAccent.opacity(0.8) : .white.opacity(0.08),
                        lineWidth: isSelected ? 1.5 : 1
                    )
            }
            .contentShape(RoundedRectangle(cornerRadius: 15))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(candidate.title), by \(candidate.artist)")
        .accessibilityValue(preview?.text ?? "Synced lyrics available")
        .accessibilityHint("Uses and remembers this lyrics version")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

private struct SyncedLyricsScrollView: View {
    @EnvironmentObject private var progress: PlaybackProgressState
    @EnvironmentObject private var settings: AppSettingsStore
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let lyrics: SyncedLyrics
    let onSeek: ((Double) -> Void)?
    private let containsChineseText: Bool
    private let simplifiedLyrics: SyncedLyrics
    private let traditionalLyrics: SyncedLyrics
    @State private var chineseScript: ChineseLyricsScript

    init(
        lyrics: SyncedLyrics,
        onSeek: ((Double) -> Void)? = nil
    ) {
        self.lyrics = lyrics
        self.onSeek = onSeek
        containsChineseText = lyrics.containsChineseText
        simplifiedLyrics = lyrics.converted(to: .simplified)
        traditionalLyrics = lyrics.converted(to: .traditional)
        _chineseScript = State(initialValue: lyrics.inferredChineseScript)
    }

    var body: some View {
        let elapsed = progress.elapsed
        let activeLine = lyrics.activeLineIndex(at: elapsed)
        let displayedLyrics = chineseScript == .simplified ? simplifiedLyrics : traditionalLyrics
        VStack(spacing: 4) {
            if containsChineseText {
                chineseScriptPicker
            }

            ScrollViewReader { proxy in
                ScrollView(.vertical, showsIndicators: false) {
                    LazyVStack(alignment: .leading, spacing: 20) {
                        Color.clear.frame(height: 80)
                        ForEach(displayedLyrics.lines.indices, id: \.self) { index in
                            Button {
                                AppHaptics.selection()
                                onSeek?(displayedLyrics.lines[index].startTime)
                            } label: {
                                lyricText(
                                    for: index,
                                    in: displayedLyrics,
                                    activeLine: activeLine,
                                    elapsed: elapsed
                                )
                                    .font(index == activeLine ? .title2.bold() : .title3.weight(.semibold))
                                    .multilineTextAlignment(.leading)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .frame(minHeight: 44, alignment: .leading)
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 10)
                                    .background {
                                        if index == activeLine {
                                            RoundedRectangle(cornerRadius: 16)
                                                .fill(Color.innerTubeAccent.opacity(0.18))
                                        }
                                    }
                                    .overlay(alignment: .leading) {
                                        if index == activeLine {
                                            Capsule()
                                                .fill(Color.innerTubeAccent)
                                                .frame(width: 4)
                                                .padding(.vertical, 12)
                                        }
                                    }
                                    .shadow(
                                        color: index == activeLine ? Color.innerTubeAccent.opacity(0.2) : .clear,
                                        radius: 12
                                    )
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .disabled(onSeek == nil)
                            .id(index)
                            .accessibilityLabel(displayedLyrics.lines[index].text)
                            .accessibilityHint(
                                onSeek == nil
                                    ? "Lyrics follow playback on the other device"
                                    : "Seeks to this lyric"
                            )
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
    }

    private var chineseScriptPicker: some View {
        HStack {
            Spacer(minLength: 0)
            Picker("Chinese lyrics script", selection: $chineseScript) {
                ForEach(ChineseLyricsScript.allCases) { script in
                    Text(script.shortLabel)
                        .tag(script)
                        .accessibilityLabel(script.accessibilityLabel)
                }
            }
            .pickerStyle(.segmented)
            .frame(width: 132)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .onAppear {
            if let preferredScript = settings.preferredChineseLyricsScript {
                chineseScript = preferredScript
            } else {
                settings.preferredChineseLyricsScript = chineseScript
            }
        }
        .onChange(of: chineseScript) { _, newValue in
            settings.preferredChineseLyricsScript = newValue
            AppHaptics.selection()
        }
    }

    private func lyricText(
        for index: Int,
        in lyrics: SyncedLyrics,
        activeLine: Int?,
        elapsed: Double
    ) -> Text {
        let line = lyrics.lines[index]
        if index == activeLine, line.words.isEmpty {
            return Text(line.text).foregroundColor(.white)
        }
        guard index == activeLine, !line.words.isEmpty else {
            let opacity: Double
            if let activeLine {
                opacity = index < activeLine ? 0.24 : 0.48
            } else {
                opacity = elapsed >= line.endTime ? 0.24 : 0.48
            }
            return Text(line.text).foregroundColor(.white.opacity(opacity))
        }

        let activeWord = line.activeWordIndex(at: elapsed)
        return line.words.indices.reduce(Text("")) { result, wordIndex in
            let color: Color
            if line.words[wordIndex].endTime <= elapsed {
                color = .white.opacity(0.95)
            } else if wordIndex == activeWord {
                color = Color.innerTubeAccent
            } else {
                color = .white.opacity(0.45)
            }
            return result + Text(line.words[wordIndex].text).foregroundColor(color)
        }
    }
}
