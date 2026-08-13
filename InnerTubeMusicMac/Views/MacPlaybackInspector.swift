import SwiftUI

struct MacPlaybackInspector: View {
    private enum InspectorTab: String, CaseIterable, Identifiable {
        case queue = "Queue"
        case lyrics = "Lyrics"
        var id: Self { self }
    }

    @EnvironmentObject private var player: PlayerStore
    @State private var selectedTab: InspectorTab = .queue

    var body: some View {
        VStack(spacing: 0) {
            Picker("Playback details", selection: $selectedTab) {
                ForEach(InspectorTab.allCases) { tab in
                    Text(tab.rawValue).tag(tab)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(14)

            Divider().opacity(0.5)

            switch selectedTab {
            case .queue:
                MacQueueView()
            case .lyrics:
                MacLyricsView(compact: true)
            }
        }
        .background(Color.innerTubeRaisedBackground)
    }
}

struct MacQueueView: View {
    private struct QueueRowItem: Identifiable {
        let index: Int
        let track: Track
        var id: String { track.id }
    }

    @EnvironmentObject private var player: PlayerStore

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Up Next")
                        .font(.headline)
                    Text(queueSubtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if player.canShuffleUpcomingQueueTracks {
                    Button {
                        player.shuffleUpcomingQueueTracks()
                    } label: {
                        Image(systemName: "shuffle")
                    }
                    .buttonStyle(.borderless)
                    .help("Shuffle upcoming songs (excludes Automix)")
                }
            }
            .padding(14)

            if player.displayedQueueTracks.isEmpty {
                ContentUnavailableView(
                    "Queue is empty",
                    systemImage: "text.line.first.and.arrowtriangle.forward",
                    description: Text("Play a song to start a queue.")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(standardQueueRows) { row in
                            queueRow(row.track, at: row.index)
                        }

                        if !automixQueueRows.isEmpty {
                            automixDivider
                                .padding(.top, 6)
                                .padding(.bottom, 2)

                            ForEach(automixQueueRows) { row in
                                queueRow(row.track, at: row.index)
                            }
                        }

                        if player.isLoadingAutomix {
                            HStack(spacing: 9) {
                                ProgressView().controlSize(.small)
                                Text("Extending Automix…")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                Spacer()
                            }
                            .padding(12)
                        }
                    }
                    .padding(8)
                }
            }
        }
    }

    // MARK: - Queue Row Partitioning

    private var queueRows: [QueueRowItem] {
        player.displayedQueueTracks.enumerated().map {
            QueueRowItem(index: $0.offset, track: $0.element)
        }
    }

    private var automixStartIndex: Int {
        guard let currentTrackID = player.currentTrack?.id,
              let currentIndex = player.displayedQueueTracks.firstIndex(where: {
                  $0.id == currentTrackID
              }) else {
            return player.displayedQueueTracks.endIndex
        }

        return player.displayedQueueTracks.indices.first(where: { index in
            index > currentIndex && player.automixTrackIDs.contains(player.displayedQueueTracks[index].id)
        }) ?? player.displayedQueueTracks.endIndex
    }

    private var standardQueueRows: [QueueRowItem] {
        queueRows.filter { $0.index < automixStartIndex }
    }

    private var automixQueueRows: [QueueRowItem] {
        queueRows.filter { $0.index >= automixStartIndex }
    }

    // MARK: - Automix Divider

    private var automixDivider: some View {
        HStack(spacing: 8) {
            Rectangle()
                .fill(.primary.opacity(0.12))
                .frame(height: 1)

            Label("Automix", systemImage: "wand.and.stars")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)

            Rectangle()
                .fill(.primary.opacity(0.12))
                .frame(height: 1)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
    }

    // MARK: - Subtitle

    private var queueSubtitle: String {
        let count = player.nonAutomixQueueTrackCount
        return count == 1 ? "1 song" : "\(count) songs"
    }

    // MARK: - Queue Row

    private func queueRow(_ track: Track, at index: Int) -> some View {
        let isCurrent = track.id == player.currentTrack?.id
        let isAutomix = player.automixTrackIDs.contains(track.id)
        return HStack(spacing: 10) {
            ZStack {
                ArtworkView(url: track.artwork, cornerRadius: 6)
                    .frame(width: 40, height: 40)
                if isCurrent {
                    RoundedRectangle(cornerRadius: 6)
                        .fill(.black.opacity(0.38))
                    Image(systemName: player.isPlaying ? "waveform" : "pause.fill")
                        .font(.caption.weight(.bold))
                }
            }

            VStack(alignment: .leading, spacing: 3) {
                Text(track.title)
                    .font(.subheadline.weight(isCurrent ? .semibold : .regular))
                    .foregroundStyle(isCurrent ? Color.innerTubeAccent : .primary)
                    .lineLimit(1)
                Text(track.artist)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 7)
        .background(isCurrent ? Color.innerTubeAccent.opacity(0.11) : .clear, in: RoundedRectangle(cornerRadius: 10))
        .contentShape(Rectangle())
        .onTapGesture(count: 2) {
            player.playDisplayedQueueTrack(at: index)
        }
        .contextMenu {
            Button(isCurrent ? "Play or Pause" : "Play Now") {
                player.playDisplayedQueueTrack(at: index)
            }
            if !isCurrent {
                Button("Remove from Queue", role: .destructive) {
                    player.removeDisplayedQueueTracks(at: IndexSet(integer: index))
                }
            }
        }
    }
}

struct MacLyricsView: View {
    @EnvironmentObject private var player: PlayerStore
    @EnvironmentObject private var lyricsStore: LyricsStore
    @EnvironmentObject private var progress: PlaybackProgressState
    var compact = false

    var body: some View {
        Group {
            switch lyricsStore.candidateSearchPhase {
            case .idle:
                standardContent
            case .searching:
                MacLyricsSearchStatus(
                    icon: "text.magnifyingglass",
                    title: "Searching more matches",
                    detail: "Checking alternate titles, artist credits, albums, and broader keywords.",
                    showsProgress: true,
                    secondaryTitle: "Cancel",
                    secondaryAction: lyricsStore.dismissBroaderSearch
                )
            case .results(let candidates):
                MacLyricsCandidatePicker(
                    candidates: candidates,
                    selectedCandidateID: player.currentTrack.flatMap {
                        lyricsStore.rememberedCandidateID(for: $0)
                    },
                    compact: compact,
                    onSelect: { candidate in
                        guard let track = player.currentTrack else { return }
                        lyricsStore.select(candidate, for: track)
                    },
                    onCancel: lyricsStore.dismissBroaderSearch
                )
            case .empty:
                MacLyricsSearchStatus(
                    icon: "quote.bubble",
                    title: "No other synced lyrics",
                    detail: "No usable alternate versions were found for this song.",
                    primaryTitle: "Search Again",
                    primaryAction: startBroaderSearch,
                    secondaryTitle: "Back",
                    secondaryAction: lyricsStore.dismissBroaderSearch
                )
            case .failed(let message):
                MacLyricsSearchStatus(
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
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder
    private var standardContent: some View {
        switch lyricsStore.phase {
        case .idle, .loading:
            VStack(spacing: 12) {
                ProgressView()
                Text("Finding synced lyrics…")
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .unavailable:
            ContentUnavailableView {
                Label("No synced lyrics", systemImage: "quote.bubble")
            } description: {
                Text("Synced lyrics are not available for this song.")
            } actions: {
                Button("Try Broader Search", action: startBroaderSearch)
                    .buttonStyle(.borderedProminent)
                    .tint(.innerTubeAccent)
            }
        case .failed(let message):
            ContentUnavailableView {
                Label("Lyrics unavailable", systemImage: "wifi.exclamationmark")
            } description: {
                Text(message)
            } actions: {
                Button("Try Broader Search", action: startBroaderSearch)
                    .buttonStyle(.borderedProminent)
                    .tint(.innerTubeAccent)
            }
        case .available(let lyrics):
            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    Text(lyrics.precision.label)
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(Color.innerTubeAccent)
                    Spacer(minLength: 8)
                    Button("Change Lyrics", systemImage: "text.magnifyingglass") {
                        startBroaderSearch()
                    }
                    .buttonStyle(.borderless)
                    .help("Find and remember a different synced lyrics version")
                }
                .padding(.horizontal, compact ? 14 : 20)
                .padding(.vertical, compact ? 8 : 10)

                Divider().opacity(0.5)

                MacSyncedLyricsContent(lyrics: lyrics, compact: compact)
                    .id(player.currentTrack?.id)
            }
        }
    }

    private func startBroaderSearch() {
        guard let track = player.currentTrack else { return }
        Task { await lyricsStore.searchBroader(track) }
    }
}

private struct MacLyricsSearchStatus: View {
    let icon: String
    let title: String
    let detail: String
    var showsProgress = false
    var primaryTitle: String?
    var primaryAction: (() -> Void)?
    var secondaryTitle: String?
    var secondaryAction: (() -> Void)?

    var body: some View {
        VStack(spacing: 12) {
            Spacer()
            if showsProgress {
                ProgressView()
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
                .frame(maxWidth: 360)
            HStack(spacing: 10) {
                if let secondaryTitle, let secondaryAction {
                    Button(secondaryTitle, action: secondaryAction)
                }
                if let primaryTitle, let primaryAction {
                    Button(primaryTitle, action: primaryAction)
                        .buttonStyle(.borderedProminent)
                        .tint(.innerTubeAccent)
                }
            }
            Spacer()
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct MacLyricsCandidatePicker: View {
    let candidates: [LyricsSearchCandidate]
    let selectedCandidateID: Int?
    let compact: Bool
    let onSelect: (LyricsSearchCandidate) -> Void
    let onCancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 10 : 14) {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Choose synced lyrics")
                        .font(compact ? .headline : .title3.bold())
                    Text("Previews follow the song. Your choice will be remembered.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                Button(action: onCancel) {
                    Image(systemName: "xmark")
                        .frame(width: 26, height: 26)
                }
                .buttonStyle(.borderless)
                .help("Close lyrics choices")
            }

            ScrollView {
                LazyVStack(spacing: compact ? 8 : 10) {
                    ForEach(candidates.prefix(4)) { candidate in
                        MacLyricsCandidateRow(
                            candidate: candidate,
                            isSelected: selectedCandidateID == candidate.id,
                            compact: compact,
                            action: { onSelect(candidate) }
                        )
                    }
                }
            }
        }
        .padding(compact ? 14 : 20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }
}

private struct MacLyricsCandidateRow: View {
    @EnvironmentObject private var progress: PlaybackProgressState
    let candidate: LyricsSearchCandidate
    let isSelected: Bool
    let compact: Bool
    let action: () -> Void

    var body: some View {
        let preview = candidate.lyrics.previewLine(at: progress.elapsed)
        Button(action: action) {
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(candidate.title)
                        .font(.subheadline.weight(.semibold))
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
                    }
                }
                Spacer(minLength: 4)
                Image(systemName: isSelected ? "checkmark.circle.fill" : "chevron.right")
                    .foregroundStyle(isSelected ? Color.innerTubeAccent : .secondary)
            }
            .padding(compact ? 11 : 14)
            .frame(maxWidth: .infinity, minHeight: compact ? 76 : 86, alignment: .leading)
            .background(Color.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 12))
            .overlay {
                RoundedRectangle(cornerRadius: 12)
                    .stroke(
                        isSelected ? Color.innerTubeAccent.opacity(0.85) : Color.primary.opacity(0.1),
                        lineWidth: isSelected ? 1.5 : 1
                    )
            }
            .contentShape(RoundedRectangle(cornerRadius: 12))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(candidate.title), by \(candidate.artist)")
        .accessibilityValue(preview?.text ?? "Synced lyrics available")
        .accessibilityHint("Uses and remembers this lyrics version")
    }
}

private struct MacSyncedLyricsContent: View {
    @EnvironmentObject private var player: PlayerStore
    @EnvironmentObject private var progress: PlaybackProgressState
    @EnvironmentObject private var settings: AppSettingsStore
    let lyrics: SyncedLyrics
    let compact: Bool
    private let containsChineseText: Bool
    private let simplifiedLyrics: SyncedLyrics
    private let traditionalLyrics: SyncedLyrics
    @State private var chineseScript: ChineseLyricsScript

    init(lyrics: SyncedLyrics, compact: Bool) {
        self.lyrics = lyrics
        self.compact = compact
        containsChineseText = lyrics.containsChineseText
        simplifiedLyrics = lyrics.converted(to: .simplified)
        traditionalLyrics = lyrics.converted(to: .traditional)
        _chineseScript = State(initialValue: lyrics.inferredChineseScript)
    }

    var body: some View {
        let activeLine = lyrics.activeLineIndex(at: progress.elapsed)
        let displayedLyrics = chineseScript == .simplified ? simplifiedLyrics : traditionalLyrics
        return VStack(spacing: 0) {
            if containsChineseText {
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
                .padding(.horizontal, compact ? 14 : 22)
                .padding(.vertical, 10)
                .onAppear {
                    if let preferredScript = settings.preferredChineseLyricsScript {
                        chineseScript = preferredScript
                    } else {
                        settings.preferredChineseLyricsScript = chineseScript
                    }
                }
                .onChange(of: chineseScript) { _, newValue in
                    settings.preferredChineseLyricsScript = newValue
                }

                Divider().opacity(0.5)
            }

            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: compact ? 16 : 22) {
                        ForEach(Array(displayedLyrics.lines.enumerated()), id: \.offset) { index, line in
                            Text(line.text)
                                .font(compact ? .body.weight(.semibold) : .title2.bold())
                                .foregroundStyle(index == activeLine ? Color.primary : Color.secondary.opacity(0.58))
                                .fixedSize(horizontal: false, vertical: true)
                                .id(index)
                                .contentShape(Rectangle())
                                .onTapGesture {
                                    player.seek(to: line.startTime)
                                }
                        }
                    }
                    .padding(compact ? 18 : 32)
                }
                .onChange(of: activeLine, initial: true) { _, newValue in
                    guard let newValue else { return }
                    withAnimation(.easeOut(duration: 0.35)) {
                        proxy.scrollTo(newValue, anchor: .center)
                    }
                }
            }
        }
    }
}
