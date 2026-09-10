import SwiftUI

struct PlayerView: View {
    private struct ArtistChoice: Identifiable, Hashable {
        let name: String
        let artistID: String?
        let artworkURL: String?
        var resolvedArtist: ArtistSummary?
        var isLoadingArtwork: Bool

        init(
            name: String,
            artistID: String?,
            artworkURL: String? = nil,
            resolvedArtist: ArtistSummary? = nil,
            isLoadingArtwork: Bool? = nil
        ) {
            self.name = name
            self.artistID = artistID
            self.artworkURL = artworkURL
            self.resolvedArtist = resolvedArtist
            self.isLoadingArtwork = isLoadingArtwork ?? (artworkURL?.isEmpty != false)
        }

        var id: String {
            artistID ?? name.folding(
                options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
                locale: .current
            )
        }

        var artwork: URL? {
            resolvedArtist?.largeArtwork ?? artworkURL.flatMap(URL.init(string:))
        }

        var subtitle: String {
            resolvedArtist?.subtitle ?? ""
        }
    }

    @EnvironmentObject private var youtube: YouTubeService
    @EnvironmentObject private var player: PlayerStore
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var lyricsStore: LyricsStore
    @EnvironmentObject private var playbackHandoff: PlaybackHandoffCoordinator
    @ObservedObject private var playbackProgress: PlaybackProgressState
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let presentationID: UUID
    var remoteSummary: RemotePlaybackSummary?
    @State private var showingLyrics = false
    @State private var artistNavigationPath: [ArtistSummary] = []
    @State private var artistLookupTask: Task<Void, Never>?
    @State private var artistLookupRequestID = UUID()
    @State private var resolvingArtistTrackID: String?
    @State private var artistNavigationError: String?
    @State private var showingArtistPicker = false
    @State private var artistPickerChoices: [ArtistChoice] = []
    @State private var artistPickerTrackID: String?
    @State private var artistPickerHydrationTask: Task<Void, Never>?
    @State private var artistPickerRequestID = UUID()
    @State private var showingArtistQueue = false
    @AccessibilityFocusState private var artistPickerTitleFocused: Bool

    init(
        presentationID: UUID,
        progress: PlaybackProgressState,
        remoteSummary: RemotePlaybackSummary? = nil
    ) {
        self.presentationID = presentationID
        _playbackProgress = ObservedObject(wrappedValue: progress)
        self.remoteSummary = remoteSummary
    }

    var body: some View {
        NavigationStack(path: $artistNavigationPath) {
            playerContent
                .simultaneousGesture(upwardLyricsSwipe)
                .accessibilityAction(.escape) {
                    if showingArtistPicker {
                        setArtistPickerPresented(false)
                    } else {
                        dismiss()
                    }
                }
                .navigationDestination(for: ArtistSummary.self) { artist in
                    ArtistView(artist: artist)
                }
        }
            // Keep the presentation subscribed to the selected progress source.
            // An already-open sheet changes from remote to local progress when
            // this device completes a takeover.
            .environmentObject(playbackProgress)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if !artistNavigationPath.isEmpty, displayedTrack != nil {
                    MiniPlayerView(
                        showingPlayer: artistPlayerPresentation,
                        remoteSummary: remoteSummary
                    )
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                }
            }
            .overlay {
                if !artistNavigationPath.isEmpty {
                    QueueDrawer(isPresented: $showingArtistQueue)
                }
            }
            .presentationDragIndicator(.visible)
            .alert("Artist unavailable", isPresented: Binding(
                get: { artistNavigationError != nil },
                set: { if !$0 { artistNavigationError = nil } }
            )) {
                Button("OK", role: .cancel) { AppHaptics.lightImpact() }
            } message: {
                Text(artistNavigationError ?? "Unable to open this artist.")
            }
            .onAppear {
                player.setProgressPresentationVisible(
                    artistNavigationPath.isEmpty,
                    for: presentationID
                )
            }
            .onDisappear {
                player.setProgressPresentationVisible(false, for: presentationID)
                artistLookupTask?.cancel()
                artistPickerHydrationTask?.cancel()
            }
            .onChange(of: displayedTrack?.id) { _, trackID in
                artistLookupTask?.cancel()
                artistLookupTask = nil
                artistLookupRequestID = UUID()
                resolvingArtistTrackID = nil

                if showingArtistPicker, trackID != artistPickerTrackID {
                    setArtistPickerPresented(false)
                }
            }
            .onChange(of: artistNavigationPath.isEmpty) { _, isEmpty in
                player.setProgressPresentationVisible(
                    isEmpty,
                    for: presentationID
                )
                if isEmpty {
                    showingArtistQueue = false
                }
            }
    }

    private var artistPlayerPresentation: Binding<Bool> {
        Binding(
            get: { artistNavigationPath.isEmpty },
            set: { isShowing in
                guard isShowing else { return }
                showingArtistQueue = false
                artistNavigationPath.removeAll()
            }
        )
    }

    private var playerContent: some View {
        ZStack {
            LinearGradient(colors: [.innerTubeAccent.opacity(0.32), .innerTubeBackground, .black], startPoint: .top, endPoint: .bottom).ignoresSafeArea()
            VStack(spacing: 0) {
                HStack {
                    Color.clear
                        .frame(width: 44, height: 44)
                        .accessibilityHidden(true)
                    Spacer()
                    Text(remotePlaybackStatus ?? "NOW PLAYING")
                        .font(.caption.bold())
                        .tracking(remoteSummary == nil ? 1.3 : 0.2)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                    Spacer()
                    Button {
                        setLyricsVisible(!showingLyrics)
                    } label: {
                        Image(systemName: showingLyrics ? "quote.bubble.fill" : "quote.bubble")
                            .font(.headline)
                            .foregroundStyle(showingLyrics ? Color.innerTubeAccent : .white)
                            .frame(width: 44, height: 44)
                    }
                    .accessibilityLabel(showingLyrics ? "Show artwork" : "Show lyrics")
                }
                if let track = displayedTrack {
                    Group {
                        if showingLyrics {
                            LyricsView(
                                track: track,
                                onShowArtwork: { setLyricsVisible(false) },
                                onSeek: remoteSummary == nil ? { player.seek(to: $0) } : nil
                            )
                                .transition(.opacity.combined(with: .scale(scale: 0.98)))
                        } else {
                            artworkAndMetadata(track)
                                .transition(.opacity.combined(with: .scale(scale: 0.98)))
                        }
                    }
                    .frame(maxHeight: .infinity)
                    progress
                    controls
                }
                Spacer(minLength: 22)
            }
            .padding(.horizontal, 28)
            .allowsHitTesting(!showingArtistPicker)
            .accessibilityHidden(showingArtistPicker)

            if showingArtistPicker {
                artistPickerOverlay
                    .transition(.opacity.combined(with: .scale(scale: 0.97)))
                    .zIndex(1)
            }
        }
    }

    private func artworkAndMetadata(_ track: Track) -> some View {
        GeometryReader { geometry in
            if geometry.size.height < 300 || dynamicTypeSize.isAccessibilitySize {
                let topMargin: CGFloat = 12
                let qualityHeight: CGFloat = displayedAudioQualityLabel == nil ? 0 : 20
                let artworkSide = min(
                    max(geometry.size.height - qualityHeight - topMargin, 0),
                    geometry.size.width * 0.42
                )
                HStack(alignment: .top, spacing: 20) {
                    coverArtwork(
                        track,
                        side: artworkSide,
                        cornerRadius: 18,
                        shadowRadius: 20,
                        shadowY: 12
                    )
                    artworkDetails(track)
                }
                .padding(.top, topMargin)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            } else {
                let topMargin: CGFloat = 12
                let qualityHeight: CGFloat = displayedAudioQualityLabel == nil ? 0 : 20
                let fallbackArtworkSide = min(
                    geometry.size.width,
                    max(geometry.size.height - 170 - qualityHeight - topMargin, 100)
                )

                portraitArtworkAndDetails(track, artworkSide: fallbackArtworkSide)
                .padding(.top, topMargin)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            }
        }
    }

    private func portraitArtworkAndDetails(
        _ track: Track,
        artworkSide: CGFloat
    ) -> some View {
        VStack(spacing: 0) {
            coverArtwork(
                track,
                side: artworkSide,
                cornerRadius: 24,
                shadowRadius: 28,
                shadowY: 18
            )
            artworkDetails(track)
                .padding(.top, 2)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private func coverArtwork(
        _ track: Track,
        side: CGFloat,
        cornerRadius: CGFloat,
        shadowRadius: CGFloat,
        shadowY: CGFloat
    ) -> some View {
        VStack(spacing: 6) {
            ArtworkView(url: track.largeArtwork, cornerRadius: cornerRadius)
                .frame(width: side, height: side)
                .shadow(color: .black.opacity(0.45), radius: shadowRadius, y: shadowY)

            if let quality = displayedAudioQualityLabel {
                Text(quality)
                    .font(.caption2)
                    .foregroundStyle(Color.gray)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .accessibilityLabel("Audio quality \(quality)")
            }
        }
        .frame(width: side)
    }

    private func artworkDetails(_ track: Track) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            if showsLyricPreview {
                LyricPreviewButton(
                    phase: displayedLyricsPhase,
                    onShowLyrics: { setLyricsVisible(true) }
                )
            }
            Spacer(minLength: 18)
            metadata(track)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }

    private var showsLyricPreview: Bool {
        switch displayedLyricsPhase {
        case .idle, .loading, .available:
            return true
        case .unavailable, .failed:
            return false
        }
    }

    private func metadata(_ track: Track) -> some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 7) {
                Text(track.title).font(.title2.bold()).lineLimit(2)
                artistButton(for: track)
            }
            Spacer()
            Button {
                AppHaptics.selection()
                library.toggle(track)
            } label: {
                Image(systemName: library.contains(track) ? "heart.fill" : "heart")
                    .font(.title2).foregroundStyle(library.contains(track) ? Color.innerTubeAccent : .white)
                    .frame(width: 48, height: 48)
            }
            .accessibilityLabel(library.contains(track) ? "Remove from library" : "Add to library")
        }
    }

    private func artistButton(for track: Track) -> some View {
        Button {
            showArtistDestination(for: track)
        } label: {
            HStack(spacing: 5) {
                Text(track.artist)
                    .lineLimit(1)

                if resolvingArtistTrackID == track.id {
                    ProgressView()
                        .controlSize(.mini)
                } else {
                    Image(systemName: "chevron.right")
                        .font(.caption2.weight(.bold))
                }
            }
            .font(.body)
            .foregroundStyle(.secondary)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(resolvingArtistTrackID == track.id)
        .accessibilityLabel(
            artistChoices(for: track).count > 1
                ? "Choose an artist from \(track.artist)"
                : "Open artist page for \(track.artist)"
        )
    }

    private var artistPickerOverlay: some View {
        GeometryReader { geometry in
            ZStack {
                Color.black.opacity(0.58)
                    .ignoresSafeArea()
                    .contentShape(Rectangle())
                    .onTapGesture { setArtistPickerPresented(false) }
                    .accessibilityHidden(true)

                VStack(spacing: 0) {
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("Artists")
                                .font(.title3.bold())
                                .accessibilityFocused($artistPickerTitleFocused)
                            Text("Choose an artist to view")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }

                        Spacer(minLength: 12)

                        Button {
                            AppHaptics.lightImpact()
                            setArtistPickerPresented(false)
                        } label: {
                            Image(systemName: "xmark")
                                .font(.caption.bold())
                                .foregroundStyle(.secondary)
                                .frame(width: 44, height: 44)
                                .background(.white.opacity(0.08), in: Circle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Close artist picker")
                    }
                    .padding(.leading, 20)
                    .padding(.trailing, 14)
                    .padding(.vertical, 16)

                    Divider().opacity(0.55)

                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(artistPickerChoices) { choice in
                                artistPickerRow(choice)

                                if choice.id != artistPickerChoices.last?.id {
                                    Divider()
                                        .padding(.leading, 86)
                                        .opacity(0.45)
                                }
                            }
                        }
                    }
                    .scrollBounceBehavior(.basedOnSize)
                    .frame(
                        maxHeight: min(
                            CGFloat(artistPickerChoices.count) * 76,
                            max(150, geometry.size.height * 0.55)
                        )
                    )
                }
                .frame(maxWidth: 380)
                .background(.ultraThinMaterial)
                .background(Color.innerTubeBackground.opacity(0.76))
                .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 26, style: .continuous)
                        .stroke(.white.opacity(0.14), lineWidth: 1)
                }
                .shadow(color: .black.opacity(0.5), radius: 34, y: 18)
                .padding(.horizontal, 24)
                .accessibilityElement(children: .contain)
                .accessibilityAddTraits(.isModal)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func artistPickerRow(_ choice: ArtistChoice) -> some View {
        Button {
            guard let trackID = artistPickerTrackID else { return }
            setArtistPickerPresented(false)
            openArtist(choice, forTrackID: trackID)
        } label: {
            HStack(spacing: 14) {
                ZStack {
                    ArtworkView(url: choice.artwork, cornerRadius: 27)
                        .frame(width: 54, height: 54)
                        .clipShape(Circle())

                    if choice.isLoadingArtwork {
                        Circle().fill(.black.opacity(0.24))
                        ProgressView()
                            .controlSize(.small)
                            .tint(.white)
                    }
                }
                .frame(width: 54, height: 54)
                .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 3) {
                    Text(choice.name)
                        .font(.body.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)

                    if !choice.subtitle.isEmpty {
                        Text(choice.subtitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }

                Spacer(minLength: 10)

                Image(systemName: "chevron.right")
                    .font(.caption.bold())
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
            .frame(minHeight: 76)
            .padding(.horizontal, 16)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Open artist page for \(choice.name)")
        .accessibilityValue(choice.subtitle)
    }

    private func showArtistDestination(for track: Track) {
        let fallbackChoices = artistChoices(for: track)
        guard !fallbackChoices.isEmpty else {
            AppErrorReporter.record(
                message: "Track has no usable artist metadata",
                source: "PlayerView.trackArtists",
                details: "Track ID: \(track.id)"
            )
            return
        }

        artistLookupTask?.cancel()
        let requestID = UUID()
        artistLookupRequestID = requestID
        artistNavigationError = nil
        resolvingArtistTrackID = track.id

        artistLookupTask = Task { @MainActor in
            do {
                let artists = try await youtube.trackArtists(
                    for: track,
                    fallbackNames: fallbackChoices.map(\.name)
                )
                try Task.checkCancellation()
                guard artistLookupRequestID == requestID,
                      displayedTrack?.id == track.id else { return }

                var choices = artists.map { artist in
                    ArtistChoice(
                        name: artist.name,
                        artistID: artist.id,
                        artworkURL: artist.artworkURL,
                        resolvedArtist: artist,
                        isLoadingArtwork: false
                    )
                }
                var resolvedIDs = Set(artists.map(\.id))
                var resolvedNames = Set(artists.map { Self.normalizedArtistName($0.name) })
                for fallback in fallbackChoices {
                    let normalizedName = Self.normalizedArtistName(fallback.name)
                    if let artistID = fallback.artistID, resolvedIDs.contains(artistID) { continue }
                    if resolvedNames.contains(normalizedName) { continue }
                    choices.append(fallback)
                    if let artistID = fallback.artistID { resolvedIDs.insert(artistID) }
                    resolvedNames.insert(normalizedName)
                }

                resolvingArtistTrackID = nil
                artistLookupTask = nil
                presentArtistChoices(choices, forTrackID: track.id)
            } catch is CancellationError {
                guard artistLookupRequestID == requestID else { return }
                resolvingArtistTrackID = nil
                artistLookupTask = nil
            } catch {
                guard artistLookupRequestID == requestID,
                      displayedTrack?.id == track.id else { return }
                AppErrorReporter.record(
                    error,
                    source: "PlayerView.trackArtists",
                    message: "Unable to resolve track artists",
                    details: "Track ID: \(track.id); fallback count: \(fallbackChoices.count)"
                )
                resolvingArtistTrackID = nil
                artistLookupTask = nil
                // The API resolver has several independent metadata sources,
                // but preserve the previous local behavior if all are
                // temporarily unavailable.
                presentArtistChoices(fallbackChoices, forTrackID: track.id)
            }
        }
    }

    private func presentArtistChoices(_ choices: [ArtistChoice], forTrackID trackID: String) {
        guard let firstChoice = choices.first else {
            AppErrorReporter.record(
                message: "Artist resolution returned no choices",
                source: "PlayerView.trackArtists",
                details: "Track ID: \(trackID)"
            )
            return
        }

        if choices.count == 1 {
            if let resolvedArtist = firstChoice.resolvedArtist {
                AppHaptics.selection()
                artistNavigationPath.append(resolvedArtist)
            } else {
                openArtist(firstChoice, forTrackID: trackID)
            }
            return
        }

        AppHaptics.selection()
        artistPickerChoices = choices
        artistPickerTrackID = trackID
        setArtistPickerPresented(true)
        if choices.contains(where: { $0.resolvedArtist == nil }) {
            hydrateArtistPickerChoices()
        }
    }

    private func artistChoices(for track: Track) -> [ArtistChoice] {
        let combinedName = track.artist.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !combinedName.isEmpty else { return [] }

        if let pairedCredits = track.artistCredits, !pairedCredits.isEmpty {
            var seen = Set<String>()
            return pairedCredits.compactMap { credit in
                let name = credit.name.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !name.isEmpty else { return nil }
                let artistID = credit.id?.trimmingCharacters(in: .whitespacesAndNewlines)
                let identity = artistID.flatMap { $0.isEmpty ? nil : $0 }
                    ?? "name:\(Self.normalizedArtistName(name))"
                guard seen.insert(identity).inserted else { return nil }
                return ArtistChoice(
                    name: name,
                    artistID: artistID.flatMap { $0.isEmpty ? nil : $0 },
                    artworkURL: credit.artworkURL
                )
            }
        }

        var seenArtistIDs = Set<String>()
        let legacyArtistIDs = (track.artistIDs ?? []).compactMap { rawID -> String? in
            let artistID = rawID.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !artistID.isEmpty, seenArtistIDs.insert(artistID).inserted else { return nil }
            return artistID
        }

        if legacyArtistIDs.count == 1 {
            return [ArtistChoice(name: combinedName, artistID: legacyArtistIDs[0])]
        }

        let visibleCommaCount = combinedName
            .split(separator: ",", omittingEmptySubsequences: true)
            .count
        let trustworthyLegacyCount = legacyArtistIDs.count > 1
            && visibleCommaCount == legacyArtistIDs.count
            ? legacyArtistIDs.count
            : nil
        let parsedNames = Self.creditedArtistNames(
            from: combinedName,
            expectedCount: trustworthyLegacyCount
        )
        return parsedNames.map { ArtistChoice(name: $0, artistID: nil) }
    }

    static func creditedArtistNames(from combinedName: String, expectedCount: Int?) -> [String] {
        if expectedCount == 1 {
            return [cleanedArtistName(combinedName)].filter { !$0.isEmpty }
        }

        var commaNames = combinedName
            .split(separator: ",", omittingEmptySubsequences: true)
            .map { cleanedArtistName(String($0)) }
            .filter { !$0.isEmpty }

        if let expectedCount, commaNames.count == expectedCount {
            return commaNames
        }

        let sentinel = "\u{001F}"
        let connectorPattern = #"\s*,\s*|\s+[\(\[]?\s*(?:&|feat\.?|ft\.?|featuring|with|x|×)\s*"#
        let connectorSeparated = combinedName.replacingOccurrences(
            of: connectorPattern,
            with: sentinel,
            options: [.regularExpression, .caseInsensitive]
        )
        let connectorNames = connectorSeparated
            .components(separatedBy: sentinel)
            .map(cleanedArtistName)
            .filter { !$0.isEmpty }

        if let expectedCount, connectorNames.count == expectedCount {
            return connectorNames
        }
        if expectedCount == nil, connectorNames.count > 1 {
            return connectorNames
        }
        if let expectedCount, commaNames.count > expectedCount {
            let mergedPrefixCount = commaNames.count - expectedCount + 1
            let mergedFirstName = commaNames.prefix(mergedPrefixCount).joined(separator: ", ")
            commaNames = [mergedFirstName] + Array(commaNames.dropFirst(mergedPrefixCount))
            return commaNames
        }

        let fallback = commaNames.count > 1 ? commaNames : [cleanedArtistName(combinedName)]
        return fallback.filter { !$0.isEmpty }
    }

    static func cleanedArtistName(_ value: String) -> String {
        value
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(
                of: #"^(?:(?:,|&|\+)\s*|(?:and|feat\.?|ft\.?|featuring|with)\s+)+"#,
                with: "",
                options: [.regularExpression, .caseInsensitive]
            )
            .replacingOccurrences(
                of: #"^[\(\[\{]+|[\)\]\}]+$"#,
                with: "",
                options: .regularExpression
            )
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func normalizedArtistName(_ value: String) -> String {
        value
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(
                options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
                locale: .current
            )
            .lowercased()
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
    }

    static func bestExactArtistMatch(
        in artists: [ArtistSummary],
        named requestedName: String
    ) -> ArtistSummary? {
        let normalizedRequest = normalizedArtistName(requestedName)
        let exactMatches = artists.filter {
            normalizedArtistName($0.name) == normalizedRequest
        }
        guard exactMatches.count > 1 else { return exactMatches.first }

        let rankedMatches = exactMatches.enumerated().map { index, artist in
            (artist: artist, audience: artistAudienceSize(artist.subtitle), index: index)
        }.sorted { left, right in
            left.audience != right.audience
                ? left.audience > right.audience
                : left.index < right.index
        }

        guard rankedMatches[0].audience > rankedMatches[1].audience else {
            return nil
        }
        return rankedMatches[0].artist
    }

    private static func artistAudienceSize(_ value: String) -> Double {
        guard let range = value.range(
            of: #"\d[\d,.]*\s*[KMB]?"#,
            options: [.regularExpression, .caseInsensitive]
        ) else { return 0 }

        let token = String(value[range]).trimmingCharacters(in: .whitespacesAndNewlines)
        let uppercasedToken = token.uppercased()
        let suffix = uppercasedToken.last.flatMap { "KMB".contains($0) ? $0 : nil }
        let numberText = token
            .filter { $0.isNumber || $0 == "." || $0 == "," }
            .replacingOccurrences(of: ",", with: "")
        guard let amount = Double(numberText) else { return 0 }

        switch suffix {
        case "B": return amount * 1_000_000_000
        case "M": return amount * 1_000_000
        case "K": return amount * 1_000
        default: return amount
        }
    }

    private func setArtistPickerPresented(_ isPresented: Bool) {
        guard showingArtistPicker != isPresented else { return }

        if !isPresented {
            artistPickerHydrationTask?.cancel()
            artistPickerHydrationTask = nil
            artistPickerRequestID = UUID()
            artistPickerTitleFocused = false
        }

        if reduceMotion {
            showingArtistPicker = isPresented
        } else {
            withAnimation(.easeInOut(duration: 0.22)) {
                showingArtistPicker = isPresented
            }
        }

        if isPresented {
            Task { @MainActor in
                artistPickerTitleFocused = true
            }
        }
    }

    private func hydrateArtistPickerChoices() {
        artistPickerHydrationTask?.cancel()
        let requestID = UUID()
        artistPickerRequestID = requestID
        let choices = artistPickerChoices

        artistPickerHydrationTask = Task { @MainActor in
            for choice in choices {
                guard !Task.isCancelled,
                      showingArtistPicker,
                      artistPickerRequestID == requestID else { return }
                if choice.resolvedArtist != nil { continue }

                let resolvedArtist: ArtistSummary?
                do {
                    if let artistID = choice.artistID {
                        resolvedArtist = try await youtube.artistPreview(
                            for: artistID,
                            fallbackName: choice.name,
                            fallbackArtworkURL: choice.artworkURL ?? ""
                        )
                    } else {
                        let results = try await youtube.search(choice.name)
                        resolvedArtist = Self.bestExactArtistMatch(
                            in: results.artists,
                            named: choice.name
                        )
                        if resolvedArtist == nil {
                            AppErrorReporter.record(
                                message: "Artist picker lookup found no exact match",
                                source: "PlayerView.artistPickerHydration",
                                details: "Result count: \(results.artists.count)"
                            )
                        }
                    }
                } catch is CancellationError {
                    return
                } catch {
                    AppErrorReporter.record(
                        error,
                        source: "PlayerView.artistPickerHydration",
                        message: "Unable to hydrate artist choice",
                        details: "Has artist ID: \(choice.artistID != nil)"
                    )
                    resolvedArtist = nil
                }

                guard !Task.isCancelled,
                      showingArtistPicker,
                      artistPickerRequestID == requestID,
                      let index = artistPickerChoices.firstIndex(where: { $0.id == choice.id }) else {
                    return
                }
                artistPickerChoices[index].resolvedArtist = resolvedArtist
                artistPickerChoices[index].isLoadingArtwork = false
            }

            guard artistPickerRequestID == requestID else { return }
            artistPickerHydrationTask = nil
        }
    }

    private func openArtist(_ choice: ArtistChoice, forTrackID trackID: String) {
        let artistName = choice.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !artistName.isEmpty else {
            AppErrorReporter.record(
                message: "Artist choice has an empty name",
                source: "PlayerView.openArtist",
                details: "Track ID: \(trackID); has artist ID: \(choice.artistID != nil)"
            )
            return
        }

        artistLookupTask?.cancel()
        let requestID = UUID()
        artistLookupRequestID = requestID
        artistNavigationError = nil
        AppHaptics.selection()

        if let resolvedArtist = choice.resolvedArtist,
           choice.artistID == nil || resolvedArtist.id == choice.artistID {
            resolvingArtistTrackID = nil
            artistNavigationPath.append(resolvedArtist)
            return
        }

        if let artistID = choice.artistID {
            resolvingArtistTrackID = nil
            artistNavigationPath.append(ArtistSummary(
                id: artistID,
                name: artistName,
                artworkURL: choice.artworkURL ?? "",
                subtitle: choice.subtitle
            ))
            return
        }

        resolvingArtistTrackID = trackID

        artistLookupTask = Task { @MainActor in
            do {
                let results = try await youtube.search(artistName)
                try Task.checkCancellation()
                guard artistLookupRequestID == requestID,
                      displayedTrack?.id == trackID else { return }

                resolvingArtistTrackID = nil
                artistLookupTask = nil
                guard let artist = Self.bestExactArtistMatch(
                    in: results.artists,
                    named: artistName
                ) else {
                    AppErrorReporter.record(
                        message: "No exact artist page match found",
                        source: "PlayerView.openArtist",
                        details: "Track ID: \(trackID); result count: \(results.artists.count)"
                    )
                    artistNavigationError = "No artist page was found for \(artistName)."
                    AppHaptics.warning()
                    return
                }

                artistNavigationPath.append(artist)
            } catch is CancellationError {
                guard artistLookupRequestID == requestID else { return }
                resolvingArtistTrackID = nil
                artistLookupTask = nil
            } catch {
                guard artistLookupRequestID == requestID else { return }
                AppErrorReporter.record(
                    error,
                    source: "PlayerView.openArtist",
                    message: "Unable to open artist",
                    details: "Track ID: \(trackID)"
                )
                resolvingArtistTrackID = nil
                artistLookupTask = nil
                artistNavigationError = error.localizedDescription
                AppHaptics.error()
            }
        }
    }

    private var displayedTrack: Track? {
        remoteSummary?.track?.lyricsLookupTrack ?? player.currentTrack
    }

    private var remotePlaybackStatus: String? {
        remoteOwnerDisplayName.map { "Playing on \($0)" }
    }

    private var remoteOwnerDisplayName: String? {
        guard let owner = remoteSummary?.owner else { return nil }
        let name = owner.name.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? owner.platform.displayName : name
    }

    private var displayedAudioQualityLabel: String? {
        remoteSummary == nil ? player.audioQualityLabel : nil
    }

    private var displayedLyricsPhase: LyricsPhase {
        guard lyricsStore.currentTrackID == displayedTrack?.id else {
            return .loading
        }
        return lyricsStore.phase
    }

    private var progress: some View {
        PlaybackTimelineView(
            onSeek: remoteSummary == nil ? { player.seek(to: $0) } : nil
        )
    }

    private var controls: some View {
        HStack(spacing: 45) {
            Button {
                AppHaptics.mediumImpact()
                player.previous()
            } label: {
                Image(systemName: "backward.fill").font(.title)
            }
                .accessibilityLabel("Previous track or restart song")
                .disabled(remoteSummary != nil)
                .opacity(remoteSummary == nil ? 1 : 0.58)
            Button {
                AppHaptics.mediumImpact()
                if remoteSummary != nil {
                    Task { await playbackHandoff.takeOver() }
                } else {
                    player.togglePlayback()
                }
            } label: {
                ZStack {
                    Circle().fill(.white).frame(width: 72, height: 72)
                    if isTakingOver || (player.isLoading && remoteSummary == nil) {
                        ProgressView().tint(.black)
                    } else {
                        Image(
                            systemName: remoteSummary == nil
                                ? (player.isPlaying ? "pause.fill" : "play.fill")
                                : "arrow.triangle.2.circlepath"
                        )
                            .font(.title)
                            .foregroundStyle(.black)
                            .offset(x: remoteSummary == nil && !player.isPlaying ? 2 : 0)
                    }
                }
            }
            .disabled(
                remoteSummary != nil
                    && (isTakingOver || !playbackHandoff.canTakeOver)
            )
            .accessibilityLabel(
                remoteSummary == nil
                    ? (player.isLoading ? "Stop loading" : (player.isPlaying ? "Pause" : "Play"))
                    : (isTakingOver ? "Moving playback" : "Take Over")
            )
            .accessibilityHint(
                remoteOwnerDisplayName.map {
                    "Stops playback on \($0) and continues it here"
                } ?? ""
            )
            Button {
                AppHaptics.mediumImpact()
                player.next()
            } label: {
                Image(systemName: "forward.fill").font(.title)
            }
                .accessibilityLabel("Next track")
                .disabled(remoteSummary != nil)
                .opacity(remoteSummary == nil ? 1 : 0.58)
        }
        .buttonStyle(.plain)
        .padding(.top, 22)
    }

    private var isTakingOver: Bool {
        remoteSummary != nil && playbackHandoff.transferPhase.isInProgress
    }

    private var upwardLyricsSwipe: some Gesture {
        DragGesture(minimumDistance: 20)
            .onEnded { value in
                guard !showingArtistPicker,
                      !showingLyrics,
                      Self.isUpwardLyricsSwipe(value.translation) else { return }
                setLyricsVisible(true)
            }
    }

    static func isUpwardLyricsSwipe(_ translation: CGSize) -> Bool {
        translation.height <= -60 && abs(translation.height) > abs(translation.width)
    }

    private func setLyricsVisible(_ isVisible: Bool) {
        guard showingLyrics != isVisible else { return }
        AppHaptics.selection()
        if reduceMotion {
            showingLyrics = isVisible
        } else {
            withAnimation(.easeInOut(duration: 0.25)) {
                showingLyrics = isVisible
            }
        }
    }
}

private struct PlaybackTimelineView: View {
    @EnvironmentObject private var progress: PlaybackProgressState
    let onSeek: ((Double) -> Void)?

    var body: some View {
        VStack(spacing: 5) {
            Slider(
                value: Binding(
                    get: { progress.elapsed },
                    set: { onSeek?($0) }
                ),
                in: 0...max(progress.duration, 1),
                onEditingChanged: { isEditing in
                    if isEditing {
                        AppHaptics.selection()
                    } else {
                        AppHaptics.lightImpact()
                    }
                }
            )
            .tint(.white)
            .disabled(onSeek == nil)
            HStack {
                Text(Track.format(time: progress.elapsed))
                Spacer()
                Text("-" + Track.format(time: max(progress.duration - progress.elapsed, 0)))
            }
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)
        }
        .padding(.top, 26)
    }
}

private struct LyricPreviewButton: View {
    @EnvironmentObject private var progress: PlaybackProgressState
    let phase: LyricsPhase
    let onShowLyrics: () -> Void

    var body: some View {
        let text = previewText
        Button(action: onShowLyrics) {
            HStack(spacing: 8) {
                Spacer(minLength: 0)
                Image(systemName: "quote.bubble.fill")
                    .font(.caption)
                    .foregroundStyle(Color.innerTubeAccent)
                Text(text)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.78))
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .center)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Show lyrics")
        .accessibilityValue(text)
        .accessibilityHint("Opens the lyrics page")
    }

    private var previewText: String {
        switch phase {
        case .idle, .loading:
            return "Finding lyrics…"
        case .available(let lyrics):
            return lyrics.previewLine(at: progress.elapsed)?.text
                ?? "Tap to view lyrics"
        case .unavailable, .failed:
            return "Lyrics unavailable"
        }
    }
}
